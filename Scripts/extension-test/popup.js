// Proves the popup and extension storage work: the count survives closing the popup and restarting the app.
chrome.storage.local.get({ opened: 0, commands: 0 }).then(({ opened, commands }) => {
  document.getElementById('count').textContent = opened + 1;
  document.getElementById('commands').textContent = commands;
  chrome.storage.local.set({ opened: opened + 1 });
});
