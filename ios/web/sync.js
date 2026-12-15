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
    apply: change => call('apply', change),
  }, first);
};
