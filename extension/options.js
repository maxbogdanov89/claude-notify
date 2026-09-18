const portInput = document.getElementById('port');
const stateEl = document.getElementById('state');
const hintEl = document.getElementById('hint');
const probeEl = document.getElementById('probe');

chrome.storage.sync.get({ port: 22323 }, ({ port }) => {
  portInput.value = port;
  probe(port);
});

// Ask the service worker how it is doing.
function refresh() {
  chrome.runtime.sendMessage({ type: 'status' }, (res) => {
    if (chrome.runtime.lastError || !res) {
      stateEl.textContent = 'service worker not responding';
      stateEl.className = 'disconnected';
      hintEl.textContent =
        'Open chrome://extensions, click "service worker" on this extension\'s card and read the '
        + 'Console — a startup error there is why it never connects. An "Errors" button on the '
        + 'card is the same story.';
      return;
    }
    const connected = res.state === 'connected';
    stateEl.textContent = connected ? `connected on port ${res.port}` : res.state;
    stateEl.className = connected ? 'connected' : 'disconnected';
    hintEl.textContent = connected ? '' : (res.lastError || '');
  });
}

// Independent check: open our own WebSocket from this page. This does not involve the
// service worker at all, so it separates "the tunnel is broken" from "the worker is broken".
function probe(port) {
  probeEl.textContent = 'checking the tunnel…';
  probeEl.className = '';
  let settled = false;
  let ws;
  try {
    ws = new WebSocket(`ws://127.0.0.1:${port}/`);
  } catch (err) {
    probeEl.textContent = `tunnel: cannot open a socket (${err})`;
    probeEl.className = 'disconnected';
    return;
  }
  const done = (text, cls) => {
    if (settled) return;
    settled = true;
    probeEl.textContent = text;
    probeEl.className = cls;
    // Always drop the probe socket: leaving it open would show up as a second client on the
    // server and every notification would arrive twice.
    try { ws.onopen = ws.onerror = null; ws.close(); } catch (err) {}
  };
  ws.onopen = () => done(`tunnel: reachable on port ${port} — the dev host answered`, 'connected');
  ws.onerror = () => done(
    `tunnel: nothing listening on 127.0.0.1:${port} — the forward is down. ` +
    `Check the agent that holds it (launchd / systemd / scheduled task), or run ` +
    `"ssh -N -L ${port}:127.0.0.1:${port} <dev-host>" to test it by hand.`,
    'disconnected');
  setTimeout(() => done(`tunnel: no answer on port ${port} within 4s`, 'disconnected'), 4000);
}

document.getElementById('save').addEventListener('click', () => {
  const port = parseInt(portInput.value, 10);
  if (!port || port < 1 || port > 65535) { hintEl.textContent = 'Not a valid port.'; return; }
  chrome.storage.sync.set({ port }, () => { setTimeout(refresh, 400); probe(port); });
});

document.getElementById('reconnect').addEventListener('click', () => {
  chrome.runtime.sendMessage({ type: 'reconnect' }, () => setTimeout(refresh, 600));
  probe(parseInt(portInput.value, 10) || 22323);
});

document.getElementById('test').addEventListener('click', () => {
  // Show it from this page directly, so it works even when the worker is down.
  chrome.notifications.create({
    type: 'basic',
    iconUrl: chrome.runtime.getURL('icon128.png'),
    title: 'Claude Code — test',
    message: 'Notifications work.',
    priority: 1
  }, () => {
    hintEl.textContent = chrome.runtime.lastError
      ? `notification blocked: ${chrome.runtime.lastError.message}`
      : 'test notification sent — if you did not see it, macOS is suppressing the browser\'s notifications';
  });
});

refresh();
setInterval(refresh, 2000);
