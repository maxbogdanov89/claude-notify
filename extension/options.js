import {
  getSettings, saveSettings, clearOverrides, socketUrl, CLOSE_BAD_TOKEN, DEFAULT_PORT
} from './settings.js';

const portInput = document.getElementById('port');
const tokenInput = document.getElementById('token');
const portSource = document.getElementById('port-source');
const tokenSource = document.getElementById('token-source');
const stateEl = document.getElementById('state');
const hintEl = document.getElementById('hint');
const probeEl = document.getElementById('probe');

const SOURCES = {
  options: 'set on this page — overrides setup',
  setup: 'from config.local.json, written by setup',
  'options (1.0)': 'set on this page by version 1.0',
  default: 'the default'
};

async function load() {
  const settings = await getSettings();
  portInput.value = settings.port;
  tokenInput.value = settings.token;
  portSource.textContent = SOURCES[settings.portSource];
  tokenSource.textContent = settings.token
    ? SOURCES[settings.tokenSource]
    : 'none — the server will refuse the connection if it has one';
  probe(settings);
}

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
    const version = res.serverVersion ? `, server ${res.serverVersion}` : '';
    stateEl.textContent = connected ? `connected on port ${res.port}${version}` : res.state;
    stateEl.className = connected ? 'connected' : 'disconnected';
    hintEl.textContent = connected ? '' : (res.lastError || '');
  });
}

// Independent check: open our own WebSocket from this page. This does not involve the
// service worker at all, so it separates "the tunnel is broken" from "the worker is broken".
function probe(settings) {
  const { port } = settings;
  probeEl.textContent = 'checking the tunnel…';
  probeEl.className = '';
  let settled = false;
  let ws;
  try {
    ws = new WebSocket(socketUrl(settings));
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
    try { ws.onopen = ws.onerror = ws.onmessage = ws.onclose = null; ws.close(); } catch (err) { /* ignore */ }
  };
  // The server sends "hello" only to a connection it accepted, and closes with 4401 on a
  // wrong token — so wait for one or the other rather than trusting onopen.
  ws.onmessage = () => done(`tunnel: reachable on port ${port}, token accepted`, 'connected');
  ws.onclose = (event) => {
    if (event.code === CLOSE_BAD_TOKEN) {
      done(`tunnel: reachable on port ${port}, but the token was rejected`, 'disconnected');
    }
  };
  ws.onerror = () => done(
    `tunnel: nothing listening on 127.0.0.1:${port} — the forward is down. ` +
    'Check the agent that holds it (launchd / systemd / scheduled task), or run ' +
    `"ssh -N -L ${port}:127.0.0.1:${port} <dev-host>" to test it by hand.`,
    'disconnected');
  setTimeout(() => done(`tunnel: no answer on port ${port} within 4s`, 'disconnected'), 4000);
}

document.getElementById('save').addEventListener('click', () => {
  const port = parseInt(portInput.value, 10);
  if (!port || port < 1 || port > 65535) { hintEl.textContent = 'Not a valid port.'; return; }
  const token = tokenInput.value.trim();
  saveSettings({ port, token }).then(() => {
    setTimeout(refresh, 400);
    load();
  });
});

document.getElementById('reset').addEventListener('click', () => {
  clearOverrides().then(() => {
    setTimeout(refresh, 400);
    load();
  });
});

document.getElementById('reconnect').addEventListener('click', async () => {
  chrome.runtime.sendMessage({ type: 'reconnect' }, () => setTimeout(refresh, 600));
  probe(await getSettings());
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
      : 'test notification sent — if you did not see it, your OS is suppressing the browser\'s notifications';
  });
});

portInput.placeholder = String(DEFAULT_PORT);
load();
refresh();
setInterval(refresh, 2000);
