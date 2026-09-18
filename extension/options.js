const input = document.getElementById('port');
const status = document.getElementById('status');

chrome.storage.sync.get({ port: 22323 }, ({ port }) => { input.value = port; });

document.getElementById('save').addEventListener('click', () => {
  const port = parseInt(input.value, 10);
  if (!port || port < 1 || port > 65535) { status.textContent = 'Not a valid port.'; return; }
  chrome.storage.sync.set({ port }, () => {
    status.textContent = `Saved. Reconnecting on port ${port}.`;
  });
});
