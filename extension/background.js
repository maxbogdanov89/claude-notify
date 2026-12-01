// claude-notify — MV3 service worker.
//
// Holds a WebSocket to the notify server on the dev host, reached through an SSH local
// forward (so ws://127.0.0.1:PORT here is the dev host's loopback port). Every message
// becomes a desktop notification.
//
// MV3 service workers are killed after ~30s idle, which would normally make a long-lived
// socket impossible. Since Chrome 116, sending or receiving a WebSocket message resets that
// timer — but the server's pings do not count, the browser answers them below the worker. So
// the worker sends a tiny text message every 20s itself, Chrome's documented pattern, and
// the server ignores it. The alarm is the belt-and-braces path: if the worker was killed
// anyway (browser restart, crash, suspended machine), the alarm wakes it and reconnects.

import {
  getSettings, fileSettings, migrateStoredSettings, socketUrl, CLOSE_BAD_TOKEN
} from './settings.js';

const KEEPALIVE_MINUTES = 0.5;
const KEEPALIVE_MS = 20000;
const BACKOFF_MIN_MS = 1000;
const BACKOFF_MAX_MS = 30000;

let socket = null;
let connecting = false;
let backoff = BACKOFF_MIN_MS;
let lastError = '';
let lastConnected = 0;
let serverVersion = '';
let keepaliveTimer = null;

const log = (...args) => console.log('[claude-notify]', ...args);

// Settings from older versions are put right before the first connection reads them.
const ready = migrateStoredSettings().catch((err) => log('settings migration failed:', err));

function show(message) {
  const title = message.title || 'Claude Code';
  const subtitle = message.subtitle || '';
  chrome.notifications.create({
    type: 'basic',
    iconUrl: chrome.runtime.getURL('icon128.png'),
    title: subtitle ? `${title} — ${subtitle}` : title,
    message: message.body || '',
    priority: message.event === 'input' ? 2 : 1,
    requireInteraction: message.event === 'input'
  }, (id) => {
    if (chrome.runtime.lastError) {
      log('notification failed:', chrome.runtime.lastError.message);
    } else {
      log('notification shown:', id, message.body);
    }
  });
}

function state() {
  if (!socket) return 'disconnected';
  return ['connecting', 'connected', 'closing', 'disconnected'][socket.readyState] || 'unknown';
}

function isLive(ws) {
  return ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING);
}

// Tear a socket down deliberately. Detaching the handlers first is the whole point: a
// stale onclose firing later would null out `socket` after connect() has already put a NEW
// socket there, orphaning a live connection that the server still counts as a client. Every
// reconnect would then leak one more.
function dropSocket() {
  const ws = socket;
  socket = null;
  if (!ws) return;
  ws.onopen = ws.onmessage = ws.onclose = ws.onerror = null;
  try { ws.close(); } catch (err) { /* already closed */ }
}

async function connect() {
  if (connecting || isLive(socket)) return;
  connecting = true;
  let settings;
  try {
    await ready;
    settings = await getSettings();
  } finally {
    connecting = false;
  }
  // Another call may have won the race while we were awaiting storage.
  if (isLive(socket)) return;

  const url = socketUrl(settings);
  log('connecting to port', settings.port, settings.token ? 'with a token' : 'without a token');

  let ws;
  try {
    ws = new WebSocket(url);
  } catch (err) {
    lastError = String(err);
    log('constructor threw:', lastError);
    scheduleReconnect();
    return;
  }
  socket = ws;

  // Every handler checks it is still the current socket, so a late event from a superseded
  // connection can never touch shared state.
  ws.onopen = () => {
    if (socket !== ws) { try { ws.close(); } catch (err) { /* ignore */ } return; }
    lastConnected = Date.now();
    log('connected');
    clearInterval(keepaliveTimer);
    keepaliveTimer = setInterval(() => {
      if (socket === ws && ws.readyState === WebSocket.OPEN) ws.send('{"event":"keepalive"}');
    }, KEEPALIVE_MS);
  };

  ws.onmessage = (event) => {
    if (socket !== ws) return;
    let message;
    try {
      message = JSON.parse(event.data);
    } catch (err) {
      log('unparseable frame:', event.data);
      return;
    }
    // The server greets every accepted connection; that is a liveness signal, not a
    // notification. Only now is the connection known to be authorised, so only now does
    // the backoff reset.
    if (message.event === 'keepalive') return;
    if (message.event === 'hello') {
      backoff = BACKOFF_MIN_MS;
      lastError = '';
      serverVersion = message.version || '';
      log('server said hello', serverVersion);
      return;
    }
    show(message);
  };

  ws.onclose = (event) => {
    if (socket !== ws) return;
    log('closed', event.code, event.reason || '');
    lastError = event.code === CLOSE_BAD_TOKEN
      ? 'the server rejected the token — copy it again from the dev host (bin/serverctl.sh token)'
      : `closed (code ${event.code})`;
    if (event.code === CLOSE_BAD_TOKEN && settings.tokenSource === 'options') {
      fileSettings().then((file) => {
        if (file.token && file.token !== settings.token) {
          lastError = 'the server rejected the token saved on the options page; setup wrote '
            + 'a different one — press "Use the values from setup"';
        }
      });
    }
    socket = null;
    scheduleReconnect();
  };

  ws.onerror = () => {
    if (socket !== ws) return;
    lastError = 'connection error — is the SSH local forward up?';
    log(lastError);
  };
}

function scheduleReconnect() {
  const delay = backoff;
  backoff = Math.min(backoff * 2, BACKOFF_MAX_MS);
  log('reconnecting in', delay, 'ms');
  setTimeout(connect, delay);
}

// Options page asks for status and can trigger a local test notification.
chrome.runtime.onMessage.addListener((msg, sender, respond) => {
  if (msg?.type === 'status') {
    getSettings().then(({ port }) => respond({
      state: state(), port, lastError, lastConnected, serverVersion
    }));
    return true;
  }
  if (msg?.type === 'test') {
    show({ title: 'Claude Code', subtitle: 'test', body: 'Notifications work.', event: 'done' });
    respond({ ok: true });
    return true;
  }
  if (msg?.type === 'reconnect') {
    dropSocket();
    backoff = BACKOFF_MIN_MS;
    connect().then(() => respond({ ok: true }));
    return true;
  }
  return false;
});

chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(() => {
  chrome.alarms.create('keepalive', { periodInMinutes: KEEPALIVE_MINUTES });
  connect();
});
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === 'keepalive') connect();
});
chrome.storage.onChanged.addListener((changes) => {
  if (changes.port || changes.token) {   // local overrides, or the 1.0 port being cleared
    dropSocket();
    backoff = BACKOFF_MIN_MS;
    connect();
  }
});

connect();
