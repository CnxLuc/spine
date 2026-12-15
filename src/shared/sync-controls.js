// The same pairing controls in extension settings and the home-screen app.
export async function syncControls(container, action, { create = false } = {}) {
  const { librarySync, syncStatus } = await chrome.storage.local.get(['librarySync', 'syncStatus']);
  const text = document.createElement('p');
  text.className = create ? 'lede small' : 'fact';
  text.textContent = librarySync
    ? 'Articles, highlights and progress sync automatically. Deletions apply to all paired devices.'
    : 'Sync every article you open in Spine, including subscriber articles, highlights and reading progress. Your devices encrypt the library before uploading it. Deleting an article removes it on paired devices.';
  const buttons = document.createElement('div');
  buttons.className = 'phone-steps';
  const status = document.createElement('small');
  status.className = 'result';
  status.setAttribute('role', 'status');
  container.replaceChildren(text, buttons, status);
  function add(label, run, style = 'ghost') {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = style;
    button.textContent = label;
    button.onclick = async () => {
      for (const b of buttons.querySelectorAll('button')) b.disabled = true;
      status.textContent = 'Working…';
      try {
        await run();
      } catch (error) {
        status.textContent = error.message;
      } finally {
        for (const b of buttons.querySelectorAll('button')) b.disabled = false;
      }
    };
    buttons.append(button);
  }
  async function send(name, code) {
    await action(name, code);
    await syncControls(container, action, { create });
  }
  if (librarySync) {
    add('Sync now', () => send('sync'));
    add('Copy pairing code', async () => {
      await navigator.clipboard.writeText(librarySync.code);
      status.textContent = 'Copied. Paste it in Spine settings on your other device. Keep the code private.';
    });
    add('Disconnect', () => send('disconnect'));
    status.textContent = syncStatus?.error || (syncStatus?.at ? 'Last synced ' + new Date(syncStatus.at).toLocaleString() : 'Connected');
  } else {
    const input = document.createElement('input');
    input.type = 'password';
    input.className = 'link';
    input.autocomplete = 'off';
    input.placeholder = 'Private pairing code';
    input.setAttribute('aria-label', input.placeholder);
    container.insertBefore(input, buttons);
    add('Pair this device', () => {
      if (!input.value.trim()) throw new Error('Paste the code from your other device first.');
      return send('pair', input.value.trim());
    }, 'primary');
    if (create) add('Start a new library', () => {
      if (input.value.trim()) throw new Error('Choose Pair this device to use the code you pasted.');
      return send('pair');
    });
    status.textContent = create ? 'To start a library, add your share key under Advanced. Pairing includes previously saved library copies on this device.' : 'Paste the code from Spine’s browser settings. Your existing library will be included.';
  }
}
