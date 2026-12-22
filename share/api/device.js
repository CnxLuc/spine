// Lets a genuine copy of Spine's app make links. See lib/device.js.
import { register } from '../lib/device.js';

export default {
  fetch: request => register(request, { key: process.env.SHARE_KEY, appId: process.env.APPLE_APP_ID }),
};
