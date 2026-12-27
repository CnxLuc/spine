// Runs only in the isolated sync web view. No reader or article scripts here.
import { connect } from '../../src/shared/sync-transport.js';
import { isValidBlobID, validateBookManifest } from '../../share/lib/book-schema.js';
import { syncLibrary, syncURL } from '../../src/shared/library-sync.js';
import { SHARE_SERVER } from '../../src/shares.js';

const call = (type, args = {}) => window.webkit.messageHandlers.library.postMessage({ type, ...args });
window.syncLibrary = async code => {
  const remote = await connect(SHARE_SERVER, code);
  const first = await remote.read();
  await call('paired');
  return syncLibrary(remote, {
    async scan() {
      const rows = await call('scan');
      // On first pairing keep local annotations out of the remote edition.
      // Swift will preserve the complete original under its own URL on apply.
      for (const [index, row] of rows.entries()) {
        if (row.kind !== 'book' || row.base) continue;
        const url = syncURL(row.url);
        const ref = first.value?.items?.[url]?.manifest;
        if (!isValidBlobID(ref)) continue;
        const remoteBook = validateBookManifest((await remote.read(ref)).value, url);
        const local = row.manifest?.chapters ?? [];
        const same = local.length === remoteBook.chapters.length && local.every((chapter, i) => {
          const other = remoteBook.chapters[i];
          return chapter.fingerprint ? chapter.fingerprint === other.fingerprint : chapter.body && chapter.body === other.body;
        });
        if (!same) rows[index] = { url: row.url, revision: row.revision, added: row.added, kind: 'book' };
      }
      return rows;
    },
    read: async ({ url }) => {
      const { meta, html, words } = await call('read', { url });
      return { meta, blocks: [html], words };
    },
    readNotes: ({ url }) => call('readNotes', { url }),
    readBookManifest: ({ url }) => call('readBookManifest', { url }),
    readBookChapter: ({ url }, chapterId) => call('readBookChapter', { url, chapterId }),
    readBookMap: ({ url }) => call('readBookMap', { url }),
    readChapterNotes: ({ url }, chapterId) => call('readChapterNotes', { url, chapterId }),
    // An app from before reading speed doesn't know these requests. Null and
    // false leave what other devices saved alone.
    async readReadingSpeed() {
      try {
        return await call('readReadingSpeed');
      } catch (error) {
        if (String(error).includes('Unknown request')) return null;
        throw error;
      }
    },
    async applyReadingSpeed(profile) {
      try {
        return Boolean(await call('applyReadingSpeed', { profile }));
      } catch (error) {
        if (String(error).includes('Unknown request')) return false;
        throw error;
      }
    },
    async apply(change) {
      try {
        return await call('apply', change);
      } catch (error) {
        // An article-only Swift library rejects a book without a snapshot.
        // Skip it only if the native bridge really predates book support.
        if (change.item?.kind === 'book') {
          try {
            await call('readBookManifest', { url: change.url });
          } catch (probe) {
            if (String(probe).includes('Unknown request')) return false;
          }
        }
        throw error;
      }
    },
  }, first);
};
