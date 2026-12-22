export function showSyncTime(element, status) {
  element.classList.toggle('failed', Boolean(status?.error));
  element.textContent = status?.error || (status?.at ? 'Last synced ' + new Date(status.at).toLocaleString() : 'Sync is on');
}

// The same pairing controls in extension settings and the home-screen app.
export async function syncControls(container, action, { create = false } = {}) {
  const { librarySync, syncStatus } = await chrome.storage.local.get(['librarySync', 'syncStatus']);
  const text = document.createElement('p');
  text.className = create ? 'lede small' : 'fact';
  text.textContent = librarySync
    ? create
      ? 'Sync runs automatically, and the share menu in the reader makes links. To pair your iPhone or iPad, paste the code in Spine → Settings → Library sync.'
      : 'Articles, highlights and your position sync automatically. Deletions apply to all paired devices.'
    : 'Sync articles, highlights and your reading position. This includes subscriber articles and saved copies on this device. Your devices encrypt them before upload. Deletions apply to all paired devices.';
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
    const lastSync = document.createElement('small');
    lastSync.className = 'sync-time';
    showSyncTime(lastSync, syncStatus);
    text.before(lastSync);
    add('Copy pairing code', async () => {
      await navigator.clipboard.writeText(librarySync.code);
      status.textContent = 'Copied. Paste it in Spine settings on your other device. Keep the code private.';
    }, 'primary');
    add('Sync now', () => send('sync'));
    add('Disconnect', async () => {
      if (confirm('Stop syncing on this device? Saved copies will stay here. You’ll need a pairing code to reconnect.')) {
        await send('disconnect');
      } else status.textContent = '';
    }, 'disconnect');
  } else {
    const input = document.createElement('input');
    input.type = 'password';
    input.className = 'link';
    input.autocomplete = 'off';
    input.placeholder = 'Private pairing code';
    input.setAttribute('aria-label', input.placeholder);
    const hint = document.createElement('p');
    hint.className = text.className;
    hint.textContent = create ? 'Paste a code from a paired device, or start a library with a share key under Advanced.'
      : 'On your computer, open Spine → Settings → Copy pairing code. Paste it here.';
    container.replaceChildren(hint, input, buttons, status, text);
    add('Pair this device', () => {
      if (!input.value.trim()) throw new Error('Paste the code from your other device first.');
      return send('pair', input.value.trim());
    }, 'primary');
    if (create) add('Start a new library', () => {
      if (input.value.trim()) throw new Error('Choose Pair this device to use the code you pasted.');
      return send('pair');
    });
  }
}
