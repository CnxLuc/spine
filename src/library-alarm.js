// Checks the paired library while nobody is looking at it. Every check costs a
// server call and a storage read, even when nothing has changed, so it runs
// four times an hour. The library page checks more often while it is in view.
export const IDLE_MINUTES = 15;

export function libraryAlarm(chrome, librarySync) {
  const start = () => chrome.alarms.create('library', { periodInMinutes: IDLE_MINUTES });
  const stop = () => Promise.all([chrome.alarms.clear('library'), chrome.alarms.clear('library-retry')]);
  // Browser alarms can disappear after an update or a restart, and one set by
  // an older version may run too often. Repair either whenever the service
  // worker wakes, without postponing a pending check.
  async function ensure() {
    if ((await chrome.alarms.get('library'))?.periodInMinutes === IDLE_MINUTES) return;
    if (!(await chrome.storage.local.get('syncEnabled')).syncEnabled) return;
    await start();
    await librarySync.sync();
  }
  chrome.alarms.onAlarm.addListener(alarm => {
    if (alarm.name === 'library' || alarm.name === 'library-retry') void librarySync.sync();
  });
  // A failed check, such as one made before the network is back, gets one early
  // retry. After that it waits for the usual alarm.
  chrome.storage.onChanged.addListener((changes, area) => {
    const status = area === 'local' && changes.syncStatus;
    if (status?.newValue?.error && !status.oldValue?.error) void chrome.alarms.create('library-retry', { delayInMinutes: 1 });
  });
  return { start, stop, ensure };
}
