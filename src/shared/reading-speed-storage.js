import { withLock } from './highlight-storage.js';
import { sanitizeProfile } from './reading-speed.js';

// Every write to the stored reading speed goes through here: samples, resets
// and sync. update gets the latest profile and returns the next one, such as
// profile => recordSample(profile, sample), and no other write can land between.
//
// A content script holds its locks in the page's origin, not the extension's.
// There, send the sample to the worker and let it call this.
export function persistReadingSpeed(local, update) {
  return withLock('spine:reading-speed', async () => {
    const { readingSpeed } = await local.get('readingSpeed');
    const profile = sanitizeProfile(await update(readingSpeed));
    await local.set({ readingSpeed: profile });
    return profile;
  });
}
