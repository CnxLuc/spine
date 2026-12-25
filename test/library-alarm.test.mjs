import assert from 'node:assert/strict';
import { test } from 'node:test';
import { IDLE_MINUTES, libraryAlarm } from '../src/library-alarm.js';

function browser({ paired = true, alarms = {} } = {}) {
  const listeners = {};
  const event = name => ({ addListener: fn => { listeners[name] = fn; } });
  let syncs = 0;
  const chrome = {
    alarms: {
      get: async name => alarms[name],
      create: async (name, info) => { alarms[name] = { name, ...info }; },
      clear: async name => delete alarms[name],
      onAlarm: event('alarm'),
    },
    storage: { local: { get: async () => (paired ? { syncEnabled: true } : {}) }, onChanged: event('storage') },
  };
  const alarm = libraryAlarm(chrome, { sync: async () => { syncs++; } });
  const status = (oldValue, newValue) => listeners.storage({ syncStatus: { oldValue, newValue } }, 'local');
  return { alarm, alarms, status, fire: name => listeners.alarm({ name }), syncs: () => syncs };
}

test('a paired browser checks the library at most 100 times a day while idle', async () => {
  const { alarm, alarms } = browser();
  await alarm.start();
  assert.ok(24 * 60 / alarms.library.periodInMinutes <= 100);
});

test('an alarm from an older version is replaced, and a current one is left alone', async () => {
  const old = browser({ alarms: { library: { name: 'library', periodInMinutes: 1 } } });
  await old.alarm.ensure();
  assert.equal(old.alarms.library.periodInMinutes, IDLE_MINUTES);
  assert.equal(old.syncs(), 1);
  const pending = old.alarms.library;
  await old.alarm.ensure();
  assert.equal(old.alarms.library, pending);
  assert.equal(old.syncs(), 1);
});

test('a missing alarm is repaired only while paired', async () => {
  const paired = browser();
  await paired.alarm.ensure();
  assert.equal(paired.alarms.library.periodInMinutes, IDLE_MINUTES);
  const unpaired = browser({ paired: false });
  await unpaired.alarm.ensure();
  assert.deepEqual(unpaired.alarms, {});
  assert.equal(unpaired.syncs(), 0);
});

test('a failed check gets one early retry, not one a minute', async () => {
  const { alarm, alarms, status, fire, syncs } = browser();
  await alarm.start();
  status({ at: 1 }, { error: 'Sync paused.' });
  assert.equal(alarms['library-retry'].delayInMinutes, 1);
  delete alarms['library-retry'];
  fire('library-retry');
  assert.equal(syncs(), 1);
  status({ error: 'Sync paused.' }, { error: 'Another problem.' });
  assert.equal(alarms['library-retry'], undefined);
  status({ error: 'Another problem.' }, { at: 2 });
  assert.equal(alarms['library-retry'], undefined);
  status({ at: 2 }, { error: 'Sync paused.' });
  assert.ok(alarms['library-retry']);
  await alarm.stop();
  assert.deepEqual(alarms, {});
});
