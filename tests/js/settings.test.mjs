// extension/settings.js against a fake chrome.storage: precedence, overrides, migration.
// Run with: node --test tests/js/
import test from 'node:test';
import assert from 'node:assert/strict';

function fakeArea(initial = {}) {
  const data = { ...initial };
  return {
    data,
    async get(defaults) { return { ...defaults, ...data }; },
    async set(items) { Object.assign(data, items); },
    async remove(keys) { for (const k of [].concat(keys)) delete data[k]; }
  };
}

function install({ file = null, local = {}, sync = {} } = {}) {
  globalThis.chrome = {
    runtime: { getURL: (name) => name },
    storage: { local: fakeArea(local), sync: fakeArea(sync) }
  };
  globalThis.fetch = async () => (file
    ? { ok: true, json: async () => file }
    : { ok: false, json: async () => ({}) });
  return globalThis.chrome.storage;
}

const settings = await import('../../extension/settings.js');

test('defaults without a file or storage', async () => {
  install();
  const s = await settings.getSettings();
  assert.equal(s.port, settings.DEFAULT_PORT);
  assert.equal(s.token, '');
  assert.equal(s.portSource, 'default');
});

test('config.local.json from setup is used', async () => {
  install({ file: { port: 24000, token: 'from-setup' } });
  const s = await settings.getSettings();
  assert.deepEqual([s.port, s.token, s.portSource, s.tokenSource],
    [24000, 'from-setup', 'setup', 'setup']);
});

test('saving setup values stores no override, so a new setup run wins', async () => {
  const storage = install({ file: { port: 24000, token: 'first' } });
  await settings.saveSettings({ port: 24000, token: 'first' });
  assert.deepEqual(storage.local.data, {});
  install({ file: { port: 24000, token: 'rotated' }, local: storage.local.data });
  assert.equal((await settings.getSettings()).token, 'rotated');
});

test('a different value is an override until reset', async () => {
  const storage = install({ file: { port: 24000, token: 'first' } });
  await settings.saveSettings({ port: 25000, token: 'manual' });
  let s = await settings.getSettings();
  assert.deepEqual([s.port, s.token, s.tokenSource], [25000, 'manual', 'options']);
  await settings.clearOverrides();
  s = await settings.getSettings();
  assert.deepEqual([s.port, s.token], [24000, 'first']);
  assert.deepEqual(storage.local.data, {});
});

test('a 1.0 port in sync storage is used only without a file, and kept on save', async () => {
  let storage = install({ sync: { port: 23000 } });
  let s = await settings.getSettings();
  assert.deepEqual([s.port, s.portSource], [23000, 'options (1.0)']);
  await settings.saveSettings({ port: 23000, token: '' });
  assert.equal(storage.local.data.port, 23000);
  assert.equal(storage.sync.data.port, undefined);

  storage = install({ file: { port: 24000, token: 't' }, sync: { port: 23000 } });
  assert.equal((await settings.getSettings()).port, 24000);
});

test('1.1 values copied from setup are dropped once on upgrade', async () => {
  const storage = install({
    file: { port: 24000, token: 'rotated' },
    local: { port: 24000, token: 'old' },
    sync: { port: 24000 }
  });
  await settings.migrateStoredSettings();
  assert.deepEqual(storage.local.data, { settingsSchema: 2 });
  assert.equal((await settings.getSettings()).token, 'rotated');
  // Later overrides survive: the migration runs only once.
  await settings.saveSettings({ port: 24000, token: 'manual' });
  await settings.migrateStoredSettings();
  assert.equal((await settings.getSettings()).token, 'manual');
});

test('without a file, stored values are the only settings and survive the migration', async () => {
  const storage = install({ local: { token: 'pasted' } });
  await settings.migrateStoredSettings();
  assert.equal(storage.local.data.token, 'pasted');
});

test('socket URL carries the token encoded', () => {
  assert.equal(settings.socketUrl({ port: 1, token: 'a b&c' }), 'ws://127.0.0.1:1/?token=a%20b%26c');
  assert.equal(settings.socketUrl({ port: 1, token: '' }), 'ws://127.0.0.1:1/');
});
