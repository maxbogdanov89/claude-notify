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

async function getPort() {
  const stored = await chrome.storage.sync.get({ port: DEFAULT_PORT });
  return stored.port || DEFAULT_PORT;
}

function show(message) {
  const title = message.title || 'Claude Code';
  const body = message.body || '';
  const subtitle = message.subtitle ? `${message.subtitle}` : '';
  chrome.notifications.create('', {
    type: 'basic',
    iconUrl: chrome.runtime.getURL('icon128.png'),
    title: subtitle ? `${title} — ${subtitle}` : title,
    message: body,
    priority: message.event === 'input' ? 2 : 1,
    requireInteraction: message.event === 'input'
  });
}

async function connect() {
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) {
    return;
  }
  const port = await getPort();
  const url = `ws://127.0.0.1:${port}/`;

  try {
    socket = new WebSocket(url);
  } catch (err) {
    scheduleReconnect();
    return;
  }

  socket.onopen = () => {
    backoff = BACKOFF_MIN_MS;
    chrome.action?.setBadgeText?.({ text: '' });
  };

  socket.onmessage = (event) => {
    let message;
    try {
      message = JSON.parse(event.data);
    } catch (err) {
      return;
    }
    // The server greets every new connection; that is a liveness signal, not a notification.
    if (message.event === 'hello') return;
    show(message);
  };

  socket.onclose = () => { socket = null; scheduleReconnect(); };
  socket.onerror = () => { try { socket?.close(); } catch (err) {} };
}

function scheduleReconnect() {
  const delay = backoff;
  backoff = Math.min(backoff * 2, BACKOFF_MAX_MS);
  setTimeout(connect, delay);
}

chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(() => {
  chrome.alarms.create('keepalive', { periodInMinutes: KEEPALIVE_MINUTES });
  connect();
});
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === 'keepalive') connect();
});
chrome.storage.onChanged.addListener((changes) => {
  if (changes.port) { try { socket?.close(); } catch (err) {} socket = null; connect(); }
});

connect();
