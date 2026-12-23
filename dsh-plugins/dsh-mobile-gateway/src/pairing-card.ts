/**
 * local SAS card page (static HTML, no external resources).
 *
 * Security:
 * - The SAS is fetched by the page with a one-time ticket and only written to
 *   the DOM; it is never put in a URL, localStorage, sessionStorage or cookie.
 * - The ticket is removed from the address bar immediately after load.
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
  button { width: 100%; margin-top: 16px; padding: 12px; font-size: 15px; border: 0; border-radius: 10px; background: #2563eb; color: #fff; }
  button:disabled { background: #9ca3af; }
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
  <p class="warn">请核对卡片上的 6 位 SAS 与手机配对页显示的安全码是否完全一致，并核对 PC 指纹。确认一致后先在本页点击确认，再回到手机点“一致，确认配对”。不一致请立即取消。</p>
  <button id="confirm" type="button" disabled>一致，确认配对</button>
  <div id="msg" class="msg"></div>
</div>
<script>
(function () {
  var ticket = '';
  try { ticket = new URLSearchParams(location.search).get('ticket') || ''; } catch (e) { ticket = ''; }
  try { history.replaceState(null, '', location.pathname); } catch (e) {}
  var sessionToken = '';
  var sas = '';
  var timer = null;
  function el(id) { return document.getElementById(id); }
  function setMsg(text, isErr) { el('msg').textContent = text || ''; el('msg').className = isErr ? 'msg err' : 'msg'; }
  function fail(text) { el('state').textContent = '卡片已失效'; el('sas').textContent = '— — —'; el('confirm').disabled = true; setMsg(text, true); }
  function fmtState(s) {
    if (s === 'awaiting_device_confirm' || s === 'awaiting_sas') return '等待电脑端确认';
    if (s === 'sas_confirmed') return '已确认 SAS';
    if (s === 'completed') return '配对已完成';
    if (s === 'expired') return '已过期';
    return s || '';
  }
  function apply(data) {
    sas = data.sas;
    sessionToken = data.sessionToken;
    el('sas').textContent = sas.slice(0, 3) + ' ' + sas.slice(3);
    el('fp').textContent = 'PC 指纹：' + data.hostFp;
    el('offer').textContent = '配对 ID：' + data.offerId;
    el('state').textContent = fmtState(data.state);
    el('exp').textContent = '有效期至：' + new Date(data.expiresAt * 1000).toLocaleTimeString();
    el('confirm').disabled = false;
    setMsg('核对一致后在电脑端点击上方按钮确认。', false);
  }
  function poll() {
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
        timer = setTimeout(poll, 1000);
        return;
      }
      fail('卡片链接已失效或已过期，请回到助手重新打开本机核对卡片。');
    }).catch(function () {
      el('state').textContent = '等待网关响应…';
      timer = setTimeout(poll, 1500);
    });
  }
  el('confirm').addEventListener('click', function () {
    if (!sessionToken || !sas) return;
    el('confirm').disabled = true;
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
        el('state').textContent = '电脑端已确认';
        setMsg('已确认。请现在回到手机，点击“一致，确认配对”。', false);
        return;
      }
      setMsg('确认失败：SAS 不一致或卡片已过期，请重新核对或重新生成配对。', true);
    }).catch(function () {
      setMsg('确认失败：网关无响应，请重试。', true);
      el('confirm').disabled = false;
    });
  });
  poll();
})();
</script>
</body>
</html>`
