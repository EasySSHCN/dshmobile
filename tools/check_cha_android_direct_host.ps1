<#
check_cha_android_direct_host.ps1 - READ-ONLY host readiness check for the
CH-A Android LAN direct-connect re-verification window (2026-12-25).

Scope / safety:
  - Host-only read-only checks: bridge process/port, gateway health, LAN
    registry snapshot, LAN certificate fingerprint, firewall rule, network
    profile, host IP/neighbour cache, bridge stdout log statistics, and
    adb.exe presence.
  - Never starts/stops/restarts any process or service.
  - Never modifies firewall, network, bridge config, app data or devices.
  - Never runs adb commands against a device.
  - Never prints tokens, device IDs, token hashes, private keys or raw log
    lines. Gateway token is read into memory only for a loopback health GET.
  - Bridge log statistics are produced only by the existing read-only
    analyzer (analyze_chb_direct_log.ps1); its whitelist output is reused.

Usage:
  powershell -NoProfile -ExecutionPolicy Bypass -File DshMobile\tools\check_cha_android_direct_host.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File DshMobile\tools\check_cha_android_direct_host.ps1 -LastMinutes 10
  powershell -NoProfile -ExecutionPolicy Bypass -File DshMobile\tools\check_cha_android_direct_host.ps1 -LogPath <file> -Since '<local/ISO time>' -Until '<local/ISO time>'

Exit code: 0 when checks ran (see HOST_READY), 2 when the host check could
not run (e.g. missing analyzer script).
#>
param(
  [string]$PcLanIp = $env:DSHMOBILE_PC_LAN_IP,
  [string]$DeviceLanIp = $env:DSHMOBILE_DEVICE_LAN_IP,
  [string]$LogPath = '',
  [string]$Since = '',
  [string]$Until = '',
  [int]$LastMinutes = 0,
  [int]$MaxAdvertisedAgeSeconds = 120
)
# LAN endpoints come from environment (no hardcoded intranet addresses).
if (-not $PcLanIp) { throw 'Set DSHMOBILE_PC_LAN_IP (PC LAN adapter IPv4) before running.' }
if (-not $DeviceLanIp) { throw 'Set DSHMOBILE_DEVICE_LAN_IP (device IPv4) before running.' }


$ErrorActionPreference = 'Continue'
$analyzer = Join-Path $PSScriptRoot 'analyze_chb_direct_log.ps1'
if (-not (Test-Path -LiteralPath $analyzer -PathType Leaf)) {
  Write-Output 'ERROR: analyze_chb_direct_log.ps1 not found next to this script'
  exit 2
}

$gates = [ordered]@{}
function Set-Gate([string]$name, [bool]$ok, [string]$detail) {
  $gates[$name] = $ok
  $state = if ($ok) { 'PASS' } else { 'FAIL' }
  Write-Output ("{0}={1} ({2})" -f $name, $state, $detail)
}

# 1) bridge process (unique) and LAN listener port 62308
$procs = @()
try {
  $procs = @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction Stop |
      Where-Object { $_.CommandLine -match 'dshmobile-gateway-0\.2\.4\\bridge\\server\.js' -and $_.CommandLine -match 'desktop\.json' })
} catch { }
Write-Output ("bridge_pids=" + (($procs | ForEach-Object { $_.ProcessId }) -join ','))
$bridgePid = if ($procs.Count -eq 1) { [int]$procs[0].ProcessId } else { 0 }
Set-Gate 'bridge_process_unique' ($procs.Count -eq 1) ("count=" + $procs.Count)

$listen = @()
try {
  $listen = @(Get-NetTCPConnection -LocalPort 62308 -State Listen -ErrorAction Stop)
} catch { }
$listenOwner = if ($listen.Count -eq 1) { [int]$listen[0].OwningProcess } else { 0 }
Write-Output ("lan_listen=" + (($listen | ForEach-Object { $_.LocalAddress + ':' + $_.LocalPort }) -join ',') + " owner=" + $listenOwner)
Set-Gate 'lan_listener_62308' ($listen.Count -eq 1 -and $listenOwner -gt 0 -and ($bridgePid -eq 0 -or $listenOwner -eq $bridgePid)) ("owner=" + $listenOwner)

# 2) gateway health (token only in memory; never printed)
$ij = $null
$healthOk = $false
$instanceId = ''
try {
  $instanceFile = Join-Path $env:LOCALAPPDATA 'dsh-mobile-gateway\instances\desktop.json'
  $ij = Get-Content -LiteralPath $instanceFile -Raw | ConvertFrom-Json
  $instanceId = [string]$ij.instanceId
  if ($ij.port -and $ij.bridgeToken) {
    $h = Invoke-WebRequest -UseBasicParsing -Uri ("http://127.0.0.1:" + $ij.port + "/dsh-mobile/v1/health") `
      -Headers @{ Authorization = ("Bearer " + $ij.bridgeToken) } -TimeoutSec 5
    $body = $h.Content | ConvertFrom-Json
    Write-Output ("gateway_health_status=" + [int]$h.StatusCode + " version=" + $body.version + " pid=" + $body.pid + " instanceId=" + $body.instanceId)
    $healthOk = ([int]$h.StatusCode -eq 200)
  }
} catch {
  Write-Output ("gateway_health_error=" + $_.Exception.Message)
}
Set-Gate 'gateway_health_200' $healthOk ("host pid=" + $procs[0].ParentProcessId)

# 3) LAN registry snapshot (counts only)
$regOk = $false
$regCount = 0
try {
  $regPath = Join-Path $env:LOCALAPPDATA 'dsh-mobile-bridge\lan-cert\desktop\device-registry.json'
  $rg = Get-Content -LiteralPath $regPath -Raw | ConvertFrom-Json
  $regCount = @($rg.devices).Count
  $match = ([string]$rg.instanceId -eq $instanceId -and $instanceId -ne '')
  Write-Output ("lan_registry_instanceMatch=" + $match + " devices=" + $regCount)
  $regOk = ($match -and $regCount -gt 0)
} catch {
  Write-Output ("lan_registry_error=" + $_.Exception.Message)
}
Set-Gate 'lan_registry_hydrated' $regOk ("devices=" + $regCount)

# 4) LAN certificate fingerprint (leaf DER SHA-256; cert.pem only, never key.pem)
$fp = ''
$fpOk = $false
try {
  $certPath = Join-Path $env:LOCALAPPDATA 'dsh-mobile-bridge\lan-cert\desktop\cert.pem'
  $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($certPath)
  $fp = $cert.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256).ToLower()
  $fpOk = ($fp -match '^[0-9a-f]{64}$')
  Write-Output ("lan_cert_fp=" + $fp)
} catch {
  Write-Output ("lan_cert_fp_error=" + $_.Exception.Message)
}
Set-Gate 'lan_cert_fp_valid' $fpOk '64 hex lowercase'

# 5) firewall rule (netsh read-only; Get-NetFirewallRule may be denied in this session)
$fwText = ''
try { $fwText = (& netsh advfirewall firewall show rule name="DSH Mobile LAN 62308" 2>&1 | Out-String) } catch { }
$fwVerified = ($fwText -match 'Enabled:\s+Yes') -and ($fwText -match 'Direction:\s+In') -and ($fwText -match 'Profiles:\s+Private') -and ($fwText -match 'Protocol:\s+TCP') -and ($fwText -match 'LocalPort:\s+62308') -and ($fwText -match 'Action:\s+Allow')
Write-Output ("firewall_rule_ok=" + $fwVerified + " verified=" + ([bool]($fwText -match 'Rule Name')))
Set-Gate 'firewall_allow_private_tcp62308' $fwVerified 'netsh output parsed'

# 6) active network profile(s) and host IP / neighbour cache (no probes sent)
$profiles = @()
try { $profiles = @(Get-NetConnectionProfile -ErrorAction Stop) } catch { }
$hasPublic = @($profiles | Where-Object { [string]$_.NetworkCategory -eq 'Public' }).Count -gt 0
$hasPrivate = @($profiles | Where-Object { [string]$_.NetworkCategory -eq 'Private' }).Count -gt 0
Write-Output ("network_profiles=" + (($profiles | ForEach-Object { $_.InterfaceAlias + '/' + $_.NetworkCategory }) -join ';'))
Set-Gate 'network_private_no_public' ($hasPrivate -and -not $hasPublic) ("private=" + $hasPrivate + " public=" + $hasPublic)

$ipOk = $false
try {
  $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -eq $PcLanIp -and [int]$_.PrefixLength -eq 24 })
  $ipOk = ($ips.Count -ge 1)
  Write-Output ("pc_ip_192_168_200_25_24=" + $ipOk + " alias=" + (($ips | ForEach-Object { $_.InterfaceAlias }) -join ','))
} catch { }
Set-Gate 'pc_ip_same_subnet' $ipOk "$PcLanIp/24"

$nbOk = $false
try {
  $nb = @(Get-NetNeighbor -AddressFamily IPv4 -IPAddress $DeviceLanIp -ErrorAction Stop)
  $nbOk = (@($nb | Where-Object { [string]$_.State -eq 'Reachable' }).Count -gt 0)
  Write-Output ("neighbor_192_168_200_161=" + (($nb | ForEach-Object { $_.State + '/' + $_.InterfaceAlias }) -join ',') + " reachable=" + $nbOk)
} catch { }
Set-Gate 'cha_neighbor_reachable' $nbOk 'neighbour cache only; no probe'

# 7) bridge log statistics via the existing read-only analyzer
$advertisedOk = $false
$lastAdvAge = ''
try {
  $ap = @{ LogPath = $LogPath; Since = $Since; Until = $Until; LastMinutes = $LastMinutes }
  $jsonText = (& $analyzer @ap -Json | Out-String)
  $st = $jsonText | ConvertFrom-Json
  Write-Output ("log_file=" + $st.LogFileName + " windowLines=" + $st.WindowLines + " first=" + $st.WindowFirstTs + " last=" + $st.WindowLastTs)
  Write-Output ("lan_advertised=" + $st.LanAdvertised + " srflx_advertised=" + $st.SrflxAdvertised + " forward_lan_total=" + $st.LanRouteTotalFrames + " host=" + $st.LanRouteHostFrames + " srflx=" + $st.LanRouteSrflxFrames)
  Write-Output ("lan_auth_ok=" + $st.LanAuthOk + " lan_auth_unauthenticated=" + $st.LanAuthUnauthenticated + " lan_forward_ok=" + $st.LanForwardOk + " lan_frame_rejected=" + $st.LanFrameTypeRejected)
  Write-Output ("lan_cert_fp_invalid=" + $st.LanCertFpInvalid + " registry_empty=" + $st.RegistryEmpty + " no_candidates=" + $st.NoCandidates + " registry_hydrated=" + $st.RegistryHydrated)
  Write-Output ("last_advertised=" + $st.LastAdvertisedTs + " routeId=" + $st.LastAdvertisedRouteId)
  Write-Output ("host_candidates=" + (($st.HostCandidates | ForEach-Object { $label = if ($_.category) { $_.category } elseif ($_.routeId) { $_.routeId } else { 'unknown' }; $label + 'x' + $_.frames }) -join ','))
  Write-Output ("log_verdict=" + $st.Verdict)
  if ($st.LanAdvertised -gt 0 -and $st.RegistryEmpty -eq 0 -and $st.LanCertFpInvalid -eq 0 -and $st.NoCandidates -eq 0) {
    $advertisedOk = $true
  }
  if ($st.LastAdvertisedTs) {
    try {
      $age = ([DateTimeOffset]::Now - [DateTimeOffset]::Parse($st.LastAdvertisedTs)).TotalSeconds
      $lastAdvAge = [string][int]$age
      if ($age -gt $MaxAdvertisedAgeSeconds) { $advertisedOk = $false }
    } catch { }
  } else { $advertisedOk = $false }
} catch {
  Write-Output ("log_analyzer_error=" + $_.Exception.Message)
}
Set-Gate 'lan_advertised_fresh' $advertisedOk ("last_advertised_age_s=" + $lastAdvAge + " max=" + $MaxAdvertisedAgeSeconds)

# 8) adb.exe presence (no device commands)
$adbFound = ''
$adbCandidates = @()
if ($env:ANDROID_HOME) { $adbCandidates += (Join-Path $env:ANDROID_HOME 'platform-tools\adb.exe') }
if ($env:ANDROID_SDK_ROOT) { $adbCandidates += (Join-Path $env:ANDROID_SDK_ROOT 'platform-tools\adb.exe') }
$adbCandidates += (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe')
foreach ($c in $adbCandidates) {
  if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { $adbFound = $c; break }
}
Write-Output ("adb_path=" + $adbFound)
Set-Gate 'adb_present' ([bool]$adbFound) 'host path only; no adb command run'

$allOk = $true
foreach ($k in $gates.Keys) { if (-not $gates[$k]) { $allOk = $false } }
Write-Output ("HOST_READY=" + $(if ($allOk) { 'YES' } else { 'NO' }))
Write-Output 'NOTE=This script does not check the new QA APK, independent re-review, channel approval or bridge log lan_auth/lan_forward expectations; those are pre-window GO gates in the CHA Android direct host readiness and criteria document.'
exit 0
