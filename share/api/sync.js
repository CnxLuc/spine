import { BlobPreconditionFailedError, del, get, put } from '@vercel/blob';
import { blobSyncStore, syncRequest } from '../lib/sync.js';

const store = blobSyncStore({ get, put, del, BlobPreconditionFailedError });

export default {
  fetch: request => syncRequest(request, { key: process.env.SHARE_KEY, setupKey: process.env.SYNC_SETUP_KEY, store }),
};
