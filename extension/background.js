// claude-notify — MV3 service worker.
//
// Holds a WebSocket to the notify server on the dev host, reached through an SSH local
// forward (so ws://127.0.0.1:PORT here is the dev host's loopback port). Every message
// becomes a desktop notification.
//
// MV3 service workers are killed after ~30s idle, which would normally make a long-lived
// socket impossible. WebSocket activity resets that timer, so the server's 20s ping keeps
// this worker alive. The alarm below is the belt-and-braces path: if the worker was killed
// anyway (browser restart, crash, suspended machine), the alarm wakes it and reconnects.

const DEFAULT_PORT = 22323;
const KEEPALIVE_MINUTES = 0.5;
const BACKOFF_MIN_MS = 1000;
const BACKOFF_MAX_MS = 30000;

let socket = null;
let backoff = BACKOFF_MIN_MS;
// Set while we close a socket on purpose, so onclose does not also queue a reconnect and
// leave us with two live sockets (which would deliver every notification twice).
let closingOnPurpose = false;
let lastError = '';
let lastConnected = 0;

const log = (...args) => console.log('[claude-notify]', ...args);

async function getPort() {
  const { port } = await chrome.storage.sync.get({ port: DEFAULT_PORT });
  return port || DEFAULT_PORT;
}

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

async function connect() {
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) {
    return;
  }
  const port = await getPort();
  const url = `ws://127.0.0.1:${port}/`;
  log('connecting to', url);

  try {
    socket = new WebSocket(url);
  } catch (err) {
    lastError = String(err);
    log('constructor threw:', lastError);
    scheduleReconnect();
    return;
  }

  socket.onopen = () => {
    backoff = BACKOFF_MIN_MS;
    lastError = '';
    lastConnected = Date.now();
    log('connected');
  };

  socket.onmessage = (event) => {
    let message;
    try {
      message = JSON.parse(event.data);
    } catch (err) {
      log('unparseable frame:', event.data);
      return;
    }
    // The server greets every new connection; that is a liveness signal, not a notification.
    if (message.event === 'hello') { log('server said hello'); return; }
    show(message);
  };

  socket.onclose = (event) => {
    log('closed', event.code, event.reason || '');
    lastError = `closed (code ${event.code})`;
    socket = null;
    if (closingOnPurpose) { closingOnPurpose = false; return; }
    scheduleReconnect();
  };

  socket.onerror = () => {
    lastError = 'connection error — is the SSH local forward up?';
    log(lastError);
    try { socket?.close(); } catch (err) {}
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
    getPort().then((port) => respond({ state: state(), port, lastError, lastConnected }));
    return true;
  }
  if (msg?.type === 'test') {
    show({ title: 'Claude Code', subtitle: 'test', body: 'Notifications work.', event: 'done' });
    respond({ ok: true });
    return true;
  }
  if (msg?.type === 'reconnect') {
    closingOnPurpose = true;
    try { socket?.close(); } catch (err) {}
    socket = null; backoff = BACKOFF_MIN_MS;
    connect().then(() => respond({ ok: true }));
    return true;
  }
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
  if (changes.port) {
    closingOnPurpose = true;
    try { socket?.close(); } catch (err) {}
    socket = null;
    connect();
  }
});

connect();
