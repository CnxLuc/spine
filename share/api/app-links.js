// vercel.json sends /.well-known/apple-app-site-association here. See lib/app-links.js.
import { appLinks } from '../lib/app-links.js';

export default {
  fetch: () => appLinks(process.env.APPLE_APP_ID),
};
