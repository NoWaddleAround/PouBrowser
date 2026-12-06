chrome.commands.onCommand.addListener(async command => {
  if (command !== 'count-command') return;
  const { commands } = await chrome.storage.local.get({ commands: 0 });
  await chrome.storage.local.set({ commands: commands + 1 });
});
