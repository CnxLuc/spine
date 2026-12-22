// The links and their pages, on Vercel. vercel.json sends /<id> here as
// ?page=<id>; everything else is /api/share. See lib/handler.js.
import { BlobPreconditionFailedError, del, get, put } from '@vercel/blob';
import { handle } from '../lib/handler.js';
import { blobStore } from '../lib/blob.js';
import { blobSyncStore } from '../lib/sync.js';

const counts = blobSyncStore({ get, put, del, BlobPreconditionFailedError });

export default {
  fetch: request =>
    handle(request, {
      store: blobStore,
      counts,
      key: process.env.SHARE_KEY ?? '',
      origin: process.env.SHARE_ORIGIN || null,
    }),
};
