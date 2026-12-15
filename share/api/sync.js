import { BlobPreconditionFailedError, del, get, put } from '@vercel/blob';
import { syncRequest } from '../lib/sync.js';

const store = {
  async read(path) {
    const result = await get(path, { access: 'private', useCache: false });
    if (!result || result.statusCode !== 200) return null;
    return { version: result.blob.etag, data: await new Response(result.stream).text() };
  },
  async write(path, data, version) {
    try {
      await put(path, data, {
        access: 'private', addRandomSuffix: false, allowOverwrite: version !== null,
        ...(version === null ? {} : { ifMatch: version }),
      });
      return true;
    } catch (error) {
      if (error instanceof BlobPreconditionFailedError || (version === null && /already exists/i.test(error.message))) return false;
      throw error;
    }
  },
  remove: path => del(path),
};

export default {
  fetch: request => syncRequest(request, { key: process.env.SHARE_KEY, setupKey: process.env.SYNC_SETUP_KEY, store }),
};
