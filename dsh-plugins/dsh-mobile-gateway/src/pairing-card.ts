/**
 * Local SAS card page (static HTML, no external resources).
 *
 * Security:
 * - The SAS is fetched once with a one-time ticket and only written to the DOM;
 *   it is never put in a URL, localStorage, sessionStorage or cookie.
 * - The ticket is removed from the address bar immediately after load.
 * - Progress polling uses a separate read/control token and never returns SAS.
 * - CSP allows only inline script/style and same-origin connect.
 */
export const PAIRING_CARD_HTML: string = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>DSH Mobile 配对核对</title>
<style>
  :root { color-scheme: light; }
  body { margin: 0; padding: 20px; font-family: -apple-system, "Segoe UI", "Microsoft YaHei", sans-serif; background: #f5f6f8; color: #111827; }
  .card { max-width: 420px; margin: 0 auto; background: #fff; border-radius: 14px; padding: 20px; box-shadow: 0 4px 18px rgba(0,0,0,.08); }
  h1 { font-size: 18px; margin: 0 0 12px; }
  .state { font-size: 13px; color: #2563eb; margin-bottom: 10px; min-height: 18px; }
  .sas { font-size: 38px; font-weight: 700; letter-spacing: 8px; text-align: center; margin: 12px 0; color: #111827; }
  .row { font-size: 12px; color: #4b5563; word-break: break-all; margin: 4px 0; }
  .warn { font-size: 12px; color: #b45309; margin: 12px 0 0; line-height: 1.5; }
  .hint { font-size: 12px; color: #4b5563; margin: 8px 0 0; line-height: 1.5; }
  button { width: 100%; margin-top: 12px; padding: 12px; font-size: 15px; border: 0; border-radius: 10px; background: #2563eb; color: #fff; }
  button.secondary { background: #e5e7eb; color: #111827; }
  button:disabled { background: #9ca3af; color: #fff; }
  .msg { font-size: 13px; margin-top: 12px; line-height: 1.5; color: #065f46; min-height: 18px; }
  .msg.err { color: #b91c1c; }
</style>
</head>
<body>
<div class="card">
  <h1>DSH Mobile 配对核对</h1>
  <div id="state" class="state">正在加载…</div>
  <div id="sas" class="sas">— — —</div>
  <div id="fp" class="row">PC 指纹：—</div>
  <div id="offer" class="row">配对 ID：—</div>
  <div id="exp" class="row"></div>
  <div id="deadline" class="row"></div>
  <p class="warn" id="warn">请核对两边 SAS 与 PC 指纹；两边都点“一致，确认配对”，先后不限。SAS 一致才成功。不一致请立即取消。</p>
  <p class="hint">若手机端为旧版，请按手机端页面提示操作或升级手机端。</p>
  <button id="confirm" type="button" disabled>一致，确认配对</button>
  <button id="cancel" type="button" class="secondary" disabled>取消本次配对</button>
  <div id="msg" class="msg"></div>
</div>
<script>
(function () {
  var ticket = '';
  try { ticket = new URLSearchParams(location.search).get('ticket') || ''; } catch (e) { ticket = ''; }
  try { history.replaceState(null, '', location.pathname); } catch (e) {}
  var sessionToken = '';
  var cardToken = '';
  var sas = '';
  var ticketTimer = null;
  var statusTimer = null;
  var stopped = false;
  function el(id) { return document.getElementById(id); }
  function setMsg(text, isErr) { el('msg').textContent = text || ''; el('msg').className = isErr ? 'msg err' : 'msg'; }
  function terminal(s) { return s === 'completed' || s === 'canceled' || s === 'expired' || s === 'burned' || s === 'superseded'; }
  function fmtState(data) {
    if (data.state === 'completed') return '配对已完成，请回手机查看。';
    if (data.state === 'canceled') {
      return data.cancelReason === 'sas_mismatch'
        ? 'SAS 不一致，本次邀请已失效，请重新生成。'
        : '本次配对已取消，请重新生成邀请。';
    }
    if (data.state === 'expired') return '配对已过期，请在电脑端重新生成邀请。';
    if (data.phoneConfirmed && !data.localSasConfirmed) return '手机已确认，等待电脑端确认…';
    if (data.localSasConfirmed && !data.phoneConfirmed) return '电脑端已确认，等待手机确认…';
    if (data.phoneConfirmed && data.localSasConfirmed) return '双方已确认，正在完成配对…';
    return '等待双方确认（可先点下方确认）';
  }
  function applyFastPairingChrome(data) {
    if (data.fastPairing !== true) return;
    el('confirm').style.display = 'none';
    el('warn').textContent = '快速配对：手机自动确认 SAS 后配对自动完成，电脑端无需任何点击。本卡片仅用于核对 SAS 与 PC 指纹。';
  }
  function applyStatus(data) {
    applyFastPairingChrome(data);
    el('state').textContent = fmtState(data);
    if (data.fastPairing === true) {
      if (!terminal(data.state)) {
        el('state').textContent = data.phoneConfirmed
          ? '手机已确认，正在自动完成配对…'
          : '快速配对：等待手机自动确认…';
        setMsg('快速配对已开启：无需点击，配对将自动完成。', false);
      }
      if (typeof data.expiresAtMs === 'number') {
        el('exp').textContent = '有效期至：' + new Date(data.expiresAtMs).toLocaleTimeString();
      }
      var autoDone = terminal(data.state);
      el('cancel').disabled = autoDone;
      if (autoDone) {
        stopped = true;
        if (statusTimer) { clearTimeout(statusTimer); statusTimer = null; }
      }
      return;
    }
    if (typeof data.expiresAtMs === 'number') {
      el('exp').textContent = '有效期至：' + new Date(data.expiresAtMs).toLocaleTimeString();
    }
    if (typeof data.confirmDeadlineAtMs === 'number') {
      el('deadline').textContent = '手机确认截止：' + new Date(data.confirmDeadlineAtMs).toLocaleTimeString();
    } else {
      el('deadline').textContent = '';
    }
    var done = terminal(data.state);
    el('confirm').disabled = done || data.localSasConfirmed === true;
    el('cancel').disabled = done;
    if (done) {
      stopped = true;
      if (statusTimer) { clearTimeout(statusTimer); statusTimer = null; }
    }
  }
  function fail(text) {
    stopped = true;
    el('state').textContent = '卡片已失效';
    el('sas').textContent = '— — —';
    el('confirm').disabled = true;
    el('cancel').disabled = true;
    setMsg(text, true);
  }
  function startStatusPolling() {
    if (!cardToken || stopped) return;
    if (statusTimer) { clearTimeout(statusTimer); statusTimer = null; }
    fetch('card/status', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ cardToken: cardToken }),
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'error'
    }).then(function (res) {
      return res.json().then(function (json) { return { res: res, json: json }; });
    }).then(function (out) {
      if (out.res.ok && out.json) {
        applyStatus(out.json);
        if (!stopped) statusTimer = setTimeout(startStatusPolling, 1000);
        return;
      }
      if (out.res.status === 410) { fail('卡片已失效或已过期，请回到助手重新打开本机核对卡片。'); return; }
      statusTimer = setTimeout(startStatusPolling, 1500);
    }).catch(function () {
      if (!stopped) statusTimer = setTimeout(startStatusPolling, 1500);
    });
  }
  function apply(data) {
    sas = data.sas;
    sessionToken = data.sessionToken;
    cardToken = data.cardToken;
    el('sas').textContent = sas.slice(0, 3) + ' ' + sas.slice(3);
    el('fp').textContent = 'PC 指纹：' + data.hostFp;
    el('offer').textContent = '配对 ID：' + data.offerId;
    el('exp').textContent = '有效期至：' + new Date(data.expiresAt * 1000).toLocaleTimeString();
    el('cancel').disabled = false;
    if (data.fastPairing === true) {
      applyStatus({ fastPairing: true, state: data.state, phoneConfirmed: false, expiresAtMs: data.expiresAt * 1000 });
      startStatusPolling();
      return;
    }
    el('state').textContent = '等待双方确认（可先点下方确认）';
    el('confirm').disabled = false;
    setMsg('核对一致后点击“一致，确认配对”；顺序不限。', false);
    startStatusPolling();
  }
  function pollTicket() {
    if (stopped) return;
    if (!ticket) { fail('卡片链接无效，请回到助手重新打开本机核对卡片。'); return; }
    fetch('card/read', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ ticket: ticket }),
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'error'
    }).then(function (res) {
      return res.json().then(function (json) { return { res: res, json: json }; });
    }).then(function (out) {
      if (out.res.ok && out.json && out.json.ready === true) { apply(out.json); return; }
      if (out.res.ok && out.json && out.json.ready === false) {
        el('state').textContent = '等待手机扫码并完成握手…';
        ticketTimer = setTimeout(pollTicket, 1000);
        return;
      }
      fail('卡片链接已失效或已过期，请回到助手重新打开本机核对卡片。');
    }).catch(function () {
      el('state').textContent = '等待网关响应…';
      ticketTimer = setTimeout(pollTicket, 1500);
    });
  }
  el('confirm').addEventListener('click', function () {
    if (!sessionToken || !sas || stopped) return;
    el('confirm').disabled = true;
    setMsg('正在确认…', false);
    fetch('card/confirm', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ sessionToken: sessionToken, sas: sas }),
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'error'
    }).then(function (res) {
      return res.json().then(function (json) { return { res: res, json: json }; });
    }).then(function (out) {
      if (out.res.ok) {
        setMsg('电脑端已确认，等待手机确认或请回手机点击确认。', false);
        startStatusPolling();
        return;
      }
      setMsg('确认失败：SAS 不一致或卡片已过期，请重新核对或重新生成配对。', true);
      startStatusPolling();
    }).catch(function () {
      setMsg('确认失败：网关无响应，请重试。', true);
      startStatusPolling();
    });
  });
  el('cancel').addEventListener('click', function () {
    if (!cardToken || stopped) return;
    el('cancel').disabled = true;
    fetch('card/cancel', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ cardToken: cardToken }),
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'error'
    }).then(function (res) {
      return res.json().then(function (json) { return { res: res, json: json }; });
    }).then(function (out) {
      if (out.res.ok && out.json) {
        applyStatus(out.json);
        setMsg('本次配对已取消，请重新生成邀请。', true);
        return;
      }
      setMsg('取消失败：卡片已过期或已失效。', true);
    }).catch(function () {
      setMsg('取消失败：网关无响应。', true);
      el('cancel').disabled = false;
    });
  });
  pollTicket();
})();
</script>
</body>
</html>`
