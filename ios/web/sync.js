// Runs only in the isolated sync web view. No reader or article scripts here.
import { connect } from '../../src/shared/sync-transport.js';
import { syncLibrary } from '../../src/shared/library-sync.js';
import { SHARE_SERVER } from '../../src/shares.js';

const call = (type, args = {}) => window.webkit.messageHandlers.library.postMessage({ type, ...args });
window.syncLibrary = async code => {
  const remote = await connect(SHARE_SERVER, code);
  const first = await remote.read();
  await call('paired');
  return syncLibrary(remote, {
    scan: () => call('scan'),
    read: async ({ url }) => {
      const { meta, html, words } = await call('read', { url });
      return { meta, blocks: [html], words };
    },
    readNotes: ({ url }) => call('readNotes', { url }),
    readBookManifest: ({ url }) => call('readBookManifest', { url }),
    readBookChapter: ({ url }, chapterId) => call('readBookChapter', { url, chapterId }),
    readBookMap: ({ url }) => call('readBookMap', { url }),
    readChapterNotes: ({ url }, chapterId) => call('readChapterNotes', { url, chapterId }),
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
