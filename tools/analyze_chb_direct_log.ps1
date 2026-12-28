<#
analyze_chb_direct_log.ps1 - READ-ONLY bridge stdout log analyzer for the
CH-B LAN direct-connect re-verification.

Safety / scope:
  - Reads only a bridge .out.log file (JSON lines, allowlist fields).
  - Prints only fixed event/result counts, candidate categories
    (host_ipv4/host_ipv6/srflx COUNT ONLY, no IP), fixed reason enums,
    timestamps and the log file basename.
  - Defaults to redacted output: no full local path and no IP addresses.
    Pass -ShowDebugPaths only for explicit local debugging (adds file path).
  - Warns when -Since is missing/earlier than the last self-test end
    (2026-12-25 15:04:07 local) so loopback/private self-tests are not
    silently counted as window traffic.
  - Never prints tokens, certificates, private keys, device IDs, session
    bodies, connection IDs or arbitrary raw log lines.
  - Does not write/modify logs, services, config or device state.

Usage (local times are accepted; ISO-8601 with offset/Z also accepted):
  powershell -NoProfile -File tools\analyze_chb_direct_log.ps1
  powershell -NoProfile -File tools\analyze_chb_direct_log.ps1 -LastMinutes 15
  pwsh -NoProfile -File tools\analyze_chb_direct_log.ps1 -Since '2026-12-25 15:05:00' -Until '2026-12-25 15:20:00'
  pwsh -NoProfile -File tools\analyze_chb_direct_log.ps1 -Since '2026-12-25 15:05:00' -Until '2026-12-25 15:20:00' -Json
  pwsh -NoProfile -File tools\analyze_chb_direct_log.ps1 -ShowDebugPaths

Exit codes:
  0 = metrics produced (even if verdict is not OK; see Verdict)
  2 = usage / log file not readable
#>
param(
  [string]$LogPath = '',
  [string]$Since = '',
  [string]$Until = '',
  [int]$LastMinutes = 0,
  [switch]$Json,
  [switch]$ShowDebugPaths
)

$ErrorActionPreference = 'Stop'
$culture = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $LogPath) {
  $logDir = Join-Path $env:LOCALAPPDATA 'dsh-mobile-bridge\logs'
  $latest = Get-ChildItem -LiteralPath $logDir -Filter '*.out.log' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($null -eq $latest) {
    Write-Output 'ERROR: no bridge *.out.log found under localappdata dsh-mobile-bridge\logs'
    exit 2
  }
  $LogPath = $latest.FullName
}
if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
  Write-Output ('ERROR: log file not found: ' + [System.IO.Path]::GetFileName($LogPath))
  exit 2
}

$nowDto = [DateTimeOffset]::Now
$selfTestEndDto = [DateTimeOffset]::Parse('2026-12-25 15:04:07', $culture)
$warnings = @()
$sinceDto = [DateTimeOffset]::MinValue
$untilDto = [DateTimeOffset]::MaxValue
if ($Since) {
  try { $sinceDto = [DateTimeOffset]::Parse($Since, $culture) }
  catch { Write-Output ('ERROR: invalid -Since value: ' + $Since); exit 2 }
}
if ($Until) {
  try { $untilDto = [DateTimeOffset]::Parse($Until, $culture) }
  catch { Write-Output ('ERROR: invalid -Until value: ' + $Until); exit 2 }
}
if ($LastMinutes -gt 0) {
  if (-not $Since) { $sinceDto = $nowDto.AddMinutes(-1 * $LastMinutes) }
  if (-not $Until) { $untilDto = $nowDto }
}
if ($sinceDto -lt $selfTestEndDto) {
  $warnings += 'window starts before 2026-12-25 15:04:07 (last self-test end); output may include loopback/private self-tests. Pass -Since after 15:04:07 to exclude them.'
}

$c = [ordered]@{
  LogFile = [System.IO.Path]::GetFileName($LogPath)
  LogFileName = [System.IO.Path]::GetFileName($LogPath)
  WindowSince = $sinceDto.ToString('o')
  WindowUntil = $untilDto.ToString('o')
  TotalLinesSeen = 0
  ParsedLines = 0
  WindowLines = 0
  WindowFirstTs = ''
  WindowLastTs = ''
  LanAdvertised = 0
  SrflxAdvertised = 0
  RegistryEmpty = 0
  RegistryHydrated = 0
  LanCertFpInvalid = 0
  ListenerStarted = 0
  ListenerListening = 0
  NoCandidates = 0
  LanAuthOk = 0
  LanAuthUnauthenticated = 0
  LanAuthHandshakeTimeout = 0
  LanForwardOk = 0
  LanForwardPartial = 0
  LanForwardOther = 0
  LanFrameTypeRejected = 0
  LanTcpAccept = 0
  LanTcpLoopback = 0
  LanTcpPrivate = 0
  LanTcpOther = 0
  LanTlsHandshakeOk = 0
  LanTlsHandshakeFailed = 0
  LanWsUpgraded = 0
  LanWsUpgradeFailed = 0
  LanRouteHostFrames = 0
  LanRouteSrflxFrames = 0
  LanRouteTotalFrames = 0
  LastAdvertisedTs = ''
  LastAdvertisedRouteId = ''
  LastSrflxAdvertisedTs = ''
  LastLanAuthOkTs = ''
  LastLanForwardOkTs = ''
  LastRegistryEmptyTs = ''
  LanCertFpInvalidTs = ''
  HostCandidates = @()
  LanAuthReasons = @()
  TcpPeers = @()
  TlsFailureReasons = @()
  Warnings = @()
  Verdict = ''
  NextChecks = ''
}

if ($ShowDebugPaths) { $c.LogFilePath = $LogPath }
$c.Warnings = @($warnings)
$hostClassCounts = @{ host_ipv4 = 0; host_ipv6 = 0 }
$authReasonCounts = @{}
$tcpPeerCounts = @{}
$tlsFailReasonCounts = @{}
$peerAllow = @('loopback', 'private', 'ipv6', 'other', 'unknown')
$tlsReasonAllow = @('alert_unknown_ca', 'alert_bad_certificate', 'alert_certificate_unknown', 'alert_handshake_failure', 'alert_decrypt_error', 'alert_protocol_version', 'alert_internal_error', 'wrong_version_number', 'no_shared_cipher', 'plaintext_http_or_non_tls', 'unknown_protocol', 'econnreset', 'etimedout', 'epipe', 'other')
$firstWindowTs = $null
$lastWindowTs = $null
$lastAdvTs = $null
$lastSrflxTs = $null
$lastAuthOkTs = $null
$lastForwardOkTs = $null
$lastEmptyTs = $null
$lastFpInvalidTs = $null

$lines = Get-Content -LiteralPath $LogPath -ErrorAction Stop
foreach ($line in $lines) {
  $c.TotalLinesSeen++
  if ([string]::IsNullOrWhiteSpace($line)) { continue }
  $o = $null
  try { $o = $line | ConvertFrom-Json } catch { continue }
  if ($null -eq $o -or $null -eq $o.ts -or $null -eq $o.event) { continue }
  $c.ParsedLines++
  $ts = $null
  try { $ts = [DateTimeOffset]::Parse([string]$o.ts, $culture) } catch { continue }
  if ($ts -lt $sinceDto -or $ts -gt $untilDto) { continue }
  $c.WindowLines++
  if ($null -eq $firstWindowTs -or $ts -lt $firstWindowTs) { $firstWindowTs = $ts }
  if ($null -eq $lastWindowTs -or $ts -gt $lastWindowTs) { $lastWindowTs = $ts }

  $ev = [string]$o.event
  $res = [string]$o.result
  $rid = if ($null -ne $o.routeId) { [string]$o.routeId } else { '' }
  $reason = if ($null -ne $o.reason) { [string]$o.reason } else { '' }

  if ($ev -eq 'lan') {
    if ($res -eq 'advertised') {
      $c.LanAdvertised++
      $lastAdvTs = $ts
      $c.LastAdvertisedTs = [string]$o.ts
      $c.LastAdvertisedRouteId = $rid
    } elseif ($res -eq 'registry_empty') {
      $c.RegistryEmpty++
      $lastEmptyTs = $ts
      $c.LastRegistryEmptyTs = [string]$o.ts
    } elseif ($res -eq 'lan_cert_fp_invalid') {
      $c.LanCertFpInvalid++
      $lastFpInvalidTs = $ts
      $c.LanCertFpInvalidTs = [string]$o.ts
    } elseif ($res -eq 'listener_started') {
      $c.ListenerStarted++
    } elseif ($res -eq 'no_candidates') {
      $c.NoCandidates++
    }
  } elseif ($ev -eq 'srflx') {
    if ($res -eq 'srflx_advertised') {
      $c.SrflxAdvertised++
      $lastSrflxTs = $ts
      $c.LastSrflxAdvertisedTs = [string]$o.ts
    }
  } elseif ($ev -eq 'lan_listener') {
    if ($res -eq 'listening') { $c.ListenerListening++ }
    if ($res -eq 'registry_hydrated') { $c.RegistryHydrated++ }
  } elseif ($ev -eq 'control') {
    if ($res -eq 'registry_hydrated') { $c.RegistryHydrated++ }
  } elseif ($ev -eq 'lan_auth') {
    if ($res -eq 'ok') {
      $c.LanAuthOk++
      $lastAuthOkTs = $ts
      $c.LastLanAuthOkTs = [string]$o.ts
    } elseif ($res -eq 'unauthenticated') {
      $c.LanAuthUnauthenticated++
      $safeReason = 'other'
      if ($reason -eq 'unknown_device' -or $reason -eq 'token_mismatch' -or $reason -eq 'invalid_hello') {
        $safeReason = $reason
      }
      if ($authReasonCounts.ContainsKey($safeReason)) { $authReasonCounts[$safeReason]++ }
      else { $authReasonCounts[$safeReason] = 1 }
    } elseif ($res -eq 'handshake_timeout') {
      $c.LanAuthHandshakeTimeout++
    }
  } elseif ($ev -eq 'lan_forward') {
    if ($res -eq 'ok') {
      $c.LanForwardOk++
      $lastForwardOkTs = $ts
      $c.LastLanForwardOkTs = [string]$o.ts
    } elseif ($res -eq 'partial') { $c.LanForwardPartial++ }
    else { $c.LanForwardOther++ }
  } elseif ($ev -eq 'lan_frame') {
    if ($res -eq 'type_rejected') { $c.LanFrameTypeRejected++ }
  } elseif ($ev -eq 'lan_tcp') {
    if ($res -eq 'accept') {
      $c.LanTcpAccept++
      $peer = 'unknown'
      if ($rid.StartsWith('peer:', [System.StringComparison]::Ordinal)) { $peer = $rid.Substring(5) }
      $hashPos = $peer.IndexOf('#')
      if ($hashPos -ge 0) { $peer = $peer.Substring(0, $hashPos) }
      if ($peer.Length -eq 0 -or $peer.Length -gt 64 -or -not ($peerAllow -contains $peer)) { $peer = 'other' }
      if ($peer -eq 'loopback') { $c.LanTcpLoopback++ }
      elseif ($peer -eq 'private') { $c.LanTcpPrivate++ }
      else { $c.LanTcpOther++ }
      if ($tcpPeerCounts.ContainsKey($peer)) { $tcpPeerCounts[$peer]++ }
      else { $tcpPeerCounts[$peer] = 1 }
    }
  } elseif ($ev -eq 'lan_tls') {
    if ($res -eq 'handshake_ok') { $c.LanTlsHandshakeOk++ }
    elseif ($res -eq 'handshake_failed') {
      $c.LanTlsHandshakeFailed++
      $safeReason = 'other'
      if ($tlsReasonAllow -contains $reason) { $safeReason = $reason }
      if ($tlsFailReasonCounts.ContainsKey($safeReason)) { $tlsFailReasonCounts[$safeReason]++ }
      else { $tlsFailReasonCounts[$safeReason] = 1 }
    }
  } elseif ($ev -eq 'lan_ws') {
    if ($res -eq 'upgraded') { $c.LanWsUpgraded++ }
    elseif ($res -eq 'upgrade_failed') { $c.LanWsUpgradeFailed++ }
  } elseif ($ev -eq 'forward') {
    if ($res -eq 'ok' -and $rid.StartsWith('lan:', [System.StringComparison]::Ordinal)) {
      $c.LanRouteTotalFrames++
      if ($rid.StartsWith('lan:srflx:', [System.StringComparison]::Ordinal)) {
        $c.LanRouteSrflxFrames++
      } else {
        $c.LanRouteHostFrames++
        $addrPart = if ($rid.Length -gt 4) { $rid.Substring(4) } else { '' }
        if ($addrPart.Contains(':')) { $hostClassCounts['host_ipv6']++ }
        else { $hostClassCounts['host_ipv4']++ }
      }
    }
  }
}

if ($null -ne $firstWindowTs) { $c.WindowFirstTs = $firstWindowTs.ToString('o') }
if ($null -ne $lastWindowTs) { $c.WindowLastTs = $lastWindowTs.ToString('o') }
$c.HostCandidates = @(
  $hostClassCounts.GetEnumerator() | Sort-Object Name | Where-Object { $_.Value -gt 0 } | ForEach-Object {
    [ordered]@{ category = [string]$_.Key; frames = [int]$_.Value }
  }
)
$c.LanAuthReasons = @(
  $authReasonCounts.GetEnumerator() | Sort-Object Name | ForEach-Object {
    [ordered]@{ reason = [string]$_.Key; count = [int]$_.Value }
  }
)
$c.TcpPeers = @(
  $tcpPeerCounts.GetEnumerator() | Sort-Object Name | ForEach-Object {
    [ordered]@{ peer = [string]$_.Key; accepts = [int]$_.Value }
  }
)
$c.TlsFailureReasons = @(
  $tlsFailReasonCounts.GetEnumerator() | Sort-Object Name | ForEach-Object {
    [ordered]@{ reason = [string]$_.Key; count = [int]$_.Value }
  }
)

# Bridge-side evidence chain for the CH-B LAN direct test (new observability events,
# bridge pid 18456+): focus on peer:private TCP increment; peer:loopback is known host
# background probe (every ~10s) and must not be counted as phone TCP.
#   lan/advertised > 0 -> lan_tcp peer:private > 0 -> lan_tls/handshake_ok > 0
#   -> lan_ws/upgraded > 0 -> lan_auth/ok > 0 -> lan_forward/ok > 0 -> phone badge
if ($c.LanAuthOk -gt 0) {
  if ($c.LanForwardOk -eq 0) {
    $c.Verdict = 'LAN_AUTH_OK_NO_FORWARD'
    $c.NextChecks = 'LAN auth succeeded but no application frame forwarded. Check phone direct state, hello/welcome timing, gateway online, and lan_frame/type_rejected.'
  } else {
    $c.Verdict = 'BRIDGE_DIRECT_EVIDENCE_OK'
    $c.NextChecks = 'Bridge side has lan_auth/ok and lan_forward/ok. Verify UI badge = LAN direct and transport is LAN (not all d: relay frames); L2 business only with approved fixture.'
  }
} elseif ($c.LanAdvertised -eq 0) {
  $c.Verdict = 'NO_LAN_OFFER'
  $c.NextChecks = 'Bridge readiness: listener/registry/session/cert; check registry_empty, lan_cert_fp_invalid, listener_started, and that the log is from the current bridge pid.'
} elseif ($c.LanTcpPrivate -eq 0) {
  $c.Verdict = 'ADVERTISED_NO_PRIVATE_TCP'
  $c.NextChecks = 'No TCP accept from a private peer (peer:private) in window. Only loopback background present or none. Phone likely did not open TCP: check phone safe diagnostics (lan_collect selected LAN addr(s)/host match/reject reason), hilog -x, TLSSocket bind/API, route/AP isolation, firewall. Do not count peer:loopback background as phone TCP.'
} elseif ($c.LanTlsHandshakeOk -eq 0) {
  $c.Verdict = 'PRIVATE_TCP_NO_TLS_OK'
  $c.NextChecks = 'Private TCP accepted but no TLS handshake_ok. Inspect lan_tls/handshake_failed reasons (alert_*/econnreset/etc.), phone pin/cert/TLS API, and whether the client closed before TLS completed.'
} elseif ($c.LanWsUpgraded -eq 0) {
  $c.Verdict = 'TLS_OK_NO_WS_UPGRADE'
  $c.NextChecks = 'TLS handshake succeeded but no WebSocket upgrade. Inspect lan_ws/upgrade_failed; otherwise client closed or did not send a valid WS Upgrade.'
} elseif ($c.LanAuthUnauthenticated -gt 0 -and $c.LanAuthOk -eq 0) {
  $c.Verdict = 'WS_UPGRADED_AUTH_REJECTED'
  $c.NextChecks = 'WebSocket upgraded but auth rejected. Check LanAuthReasons: unknown_device (not in registry/snapshot), token_mismatch (relay token rotated), invalid_hello (frame/deviceId format).'
} else {
  $c.Verdict = 'WS_UPGRADED_NO_LAN_AUTH'
  $c.NextChecks = 'WebSocket upgraded but no lan_auth/ok. Check whether device.hello was sent within 10s (lan_auth/handshake_timeout), phone side hello/auth state, and protocol logs.'
}

if ($Json) {
  $c | ConvertTo-Json -Depth 5
  exit 0
}

Write-Output ('LogFile=' + $c.LogFile)
if ($ShowDebugPaths -and $c.LogFilePath) { Write-Output ('LogFileDebug=' + $c.LogFilePath) }
if ($c.Warnings.Count -gt 0) {
  foreach ($w in $c.Warnings) { Write-Output ('WARNING=' + $w) }
}
Write-Output ('WindowSince=' + $c.WindowSince)
Write-Output ('WindowUntil=' + $c.WindowUntil)
Write-Output ('WindowLines=' + $c.WindowLines + ' TotalLinesSeen=' + $c.TotalLinesSeen + ' ParsedLines=' + $c.ParsedLines)
Write-Output ('WindowFirstTs=' + $c.WindowFirstTs)
Write-Output ('WindowLastTs=' + $c.WindowLastTs)
Write-Output ('lan/advertised=' + $c.LanAdvertised)
Write-Output ('srflx/srflx_advertised=' + $c.SrflxAdvertised)
Write-Output ('forward/ok_routeId_lan_total=' + $c.LanRouteTotalFrames + ' host=' + $c.LanRouteHostFrames + ' srflx=' + $c.LanRouteSrflxFrames)
Write-Output ('lan_auth/ok=' + $c.LanAuthOk + ' unauthenticated=' + $c.LanAuthUnauthenticated + ' handshake_timeout=' + $c.LanAuthHandshakeTimeout)
Write-Output ('lan_forward/ok=' + $c.LanForwardOk + ' partial=' + $c.LanForwardPartial + ' other=' + $c.LanForwardOther)
Write-Output ('lan_frame/type_rejected=' + $c.LanFrameTypeRejected)
Write-Output ('lan_tcp/accept=' + $c.LanTcpAccept + ' loopback=' + $c.LanTcpLoopback + ' private=' + $c.LanTcpPrivate + ' other=' + $c.LanTcpOther)
Write-Output ('lan_tls/handshake_ok=' + $c.LanTlsHandshakeOk + ' lan_tls/handshake_failed=' + $c.LanTlsHandshakeFailed + ' lan_ws/upgraded=' + $c.LanWsUpgraded + ' lan_ws/upgrade_failed=' + $c.LanWsUpgradeFailed)
Write-Output ('lan_cert_fp_invalid=' + $c.LanCertFpInvalid + ' registry_empty=' + $c.RegistryEmpty + ' registry_hydrated=' + $c.RegistryHydrated)
Write-Output ('listener_started=' + $c.ListenerStarted + ' listener_listening=' + $c.ListenerListening + ' no_candidates=' + $c.NoCandidates)
Write-Output ('last_advertised=' + $c.LastAdvertisedTs + ' ' + $c.LastAdvertisedRouteId)
Write-Output ('last_srflx_advertised=' + $c.LastSrflxAdvertisedTs)
Write-Output ('last_lan_auth_ok=' + $c.LastLanAuthOkTs)
Write-Output ('last_lan_forward_ok=' + $c.LastLanForwardOkTs)
Write-Output ('last_registry_empty=' + $c.LastRegistryEmptyTs)
Write-Output ('last_lan_cert_fp_invalid=' + $c.LanCertFpInvalidTs)
if ($c.HostCandidates.Count -gt 0) {
  Write-Output 'host_candidates (category x frames; no IP):'
  foreach ($h in $c.HostCandidates) { Write-Output ('  ' + $h.category + ' x' + $h.frames) }
} else {
  Write-Output 'host_candidates: none'
}
if ($c.LanAuthReasons.Count -gt 0) {
  Write-Output 'lan_auth_unauthenticated_reasons:'
  foreach ($r in $c.LanAuthReasons) { Write-Output ('  ' + $r.reason + ' x' + $r.count) }
}
if ($c.TcpPeers.Count -gt 0) {
  Write-Output 'lan_tcp_accept_peers:'
  foreach ($p in $c.TcpPeers) { Write-Output ('  ' + $p.peer + ' x' + $p.accepts) }
}
if ($c.TlsFailureReasons.Count -gt 0) {
  Write-Output 'lan_tls_handshake_failed_reasons:'
  foreach ($r in $c.TlsFailureReasons) { Write-Output ('  ' + $r.reason + ' x' + $r.count) }
}
Write-Output ('Verdict=' + $c.Verdict)
Write-Output ('NextChecks=' + $c.NextChecks)
exit 0
