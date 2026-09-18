const portInput = document.getElementById('port');
const stateEl = document.getElementById('state');
const hintEl = document.getElementById('hint');

chrome.storage.sync.get({ port: 22323 }, ({ port }) => { portInput.value = port; });

function refresh() {
  chrome.runtime.sendMessage({ type: 'status' }, (res) => {
    if (chrome.runtime.lastError || !res) {
      stateEl.textContent = 'service worker asleep — reopen this page';
      stateEl.className = 'disconnected';
      return;
    }
    const connected = res.state === 'connected';
    stateEl.textContent = connected ? `connected on port ${res.port}` : res.state;
    stateEl.className = connected ? 'connected' : 'disconnected';
    hintEl.textContent = connected
      ? ''
      : (res.lastError || '') +
        '  — check that `ssh -N -L ' + res.port + ':127.0.0.1:' + res.port +
        ' <dev-host>` is running and that the server is up on the dev host.';
  });
}

document.getElementById('save').addEventListener('click', () => {
  const port = parseInt(portInput.value, 10);
  if (!port || port < 1 || port > 65535) { hintEl.textContent = 'Not a valid port.'; return; }
  chrome.storage.sync.set({ port }, () => setTimeout(refresh, 400));
});

document.getElementById('reconnect').addEventListener('click', () => {
  chrome.runtime.sendMessage({ type: 'reconnect' }, () => setTimeout(refresh, 600));
});

document.getElementById('test').addEventListener('click', () => {
  chrome.runtime.sendMessage({ type: 'test' });
});

refresh();
setInterval(refresh, 2000);
