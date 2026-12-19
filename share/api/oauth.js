import { oauthRequest } from '../lib/oauth.js';

export default {
  fetch: request => oauthRequest(request, { key: process.env.SHARE_KEY, origin: process.env.SHARE_ORIGIN }),
};
