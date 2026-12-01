// claude-notify — where the extension gets its port and token. Shared by the service worker
// and the options page.
//
// Precedence, highest first:
//   1. what you saved on the options page (chrome.storage)
//   2. config.local.json next to this file — written by setup.sh / setup.ps1, git-ignored
//   3. the defaults: port 22323, no token
//
// The token is kept in storage.local, not storage.sync, so it never leaves this browser.

export const DEFAULT_PORT = 22323;
export const CLOSE_BAD_TOKEN = 4401;   // the server's "wrong token" close code

export async function fileSettings() {
  try {
    const res = await fetch(chrome.runtime.getURL('config.local.json'));
    if (res.ok) return await res.json();
  } catch (err) {
    // No file is the normal case for a hand install.
  }
  return {};
}

export async function storedSettings() {
  const { port } = await chrome.storage.sync.get({ port: 0 });
  const { token } = await chrome.storage.local.get({ token: '' });
  return { port, token };
}

export async function getSettings() {
  const [file, stored] = await Promise.all([fileSettings(), storedSettings()]);
  return {
    port: stored.port || file.port || DEFAULT_PORT,
    token: stored.token || file.token || '',
    fromFile: Boolean(file.token) && !stored.token
  };
}

export function socketUrl({ port, token }) {
  const query = token ? `?token=${encodeURIComponent(token)}` : '';
  return `ws://127.0.0.1:${port}/${query}`;
}
