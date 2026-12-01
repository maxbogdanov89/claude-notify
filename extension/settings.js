// claude-notify — where the extension gets its port and token. Shared by the service worker
// and the options page.
//
// Each value comes from the first of:
//   1. an override saved on the options page — only stored when it differs from 2, so
//      re-running setup with a new port or token is never shadowed by an old manual entry
//   2. config.local.json next to this file — written by setup.sh / setup.ps1, git-ignored
//   3. a port saved by version 1.0 (storage.sync), when there is no config.local.json
//   4. the defaults: port 22323, no token
//
// Everything lives in storage.local: the token must never leave this browser, and the port
// belongs to this laptop's forward, not to every browser signed in to the same account.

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

async function baseline() {
  const file = await fileSettings();
  const { port: legacyPort } = await chrome.storage.sync.get({ port: 0 });
  const useLegacy = Boolean(legacyPort) && !file.port && !file.token;
  return {
    port: file.port || (useLegacy ? legacyPort : DEFAULT_PORT),
    token: file.token || '',
    portSource: file.port ? 'setup' : (useLegacy ? 'options (1.0)' : 'default'),
    tokenSource: file.token ? 'setup' : 'none'
  };
}

export async function getSettings() {
  const [base, stored] = await Promise.all([
    baseline(), chrome.storage.local.get({ port: 0, token: '' })
  ]);
  return {
    port: stored.port || base.port,
    token: stored.token || base.token,
    portSource: stored.port ? 'options' : base.portSource,
    tokenSource: stored.token ? 'options' : base.tokenSource
  };
}

// Saves what the options page shows. A value equal to what setup provides is stored as "no
// override", so the next setup run takes effect again.
export async function saveSettings({ port, token }) {
  const base = await baseline();
  const set = {};
  const remove = [];
  // A 1.0 port is about to be deleted from sync storage, so it is kept as an override.
  const portFromSetup = port === base.port && base.portSource !== 'options (1.0)';
  if (portFromSetup) remove.push('port'); else set.port = port;
  if (token === base.token) remove.push('token'); else set.token = token;
  if (remove.length) await chrome.storage.local.remove(remove);
  if (Object.keys(set).length) await chrome.storage.local.set(set);
  await chrome.storage.sync.remove('port');
}

// Up to 1.1, Save stored the port and token whenever it was pressed — usually just setup's
// own values, sitting in the form. Under 1.2's rules those copies would count as overrides
// and shadow every later setup run (a rotated token would then be refused with 4401). So once,
// on the first start of 1.2, a version that has config.local.json drops them and lets setup's
// file speak; without the file the stored values are the user's only settings and are kept.
const SETTINGS_SCHEMA = 2;

export async function migrateStoredSettings() {
  const { settingsSchema } = await chrome.storage.local.get({ settingsSchema: 0 });
  if (settingsSchema >= SETTINGS_SCHEMA) return;
  const file = await fileSettings();
  if (file.port || file.token) {
    await chrome.storage.local.remove(['port', 'token']);
    await chrome.storage.sync.remove('port');
  }
  await chrome.storage.local.set({ settingsSchema: SETTINGS_SCHEMA });
}

export async function clearOverrides() {
  await chrome.storage.local.remove(['port', 'token']);
  await chrome.storage.sync.remove('port');
}

export function socketUrl({ port, token }) {
  const query = token ? `?token=${encodeURIComponent(token)}` : '';
  return `ws://127.0.0.1:${port}/${query}`;
}
