// Vercel runs this before it publishes a deployment. The shared page and Spine
// for iPhone are built by share/build.mjs, on the computer that deploys, and
// aren't in Git. A deployment without them once replaced a working server, and
// every link stopped working. Now it fails here, and the last one stays up.
import { access } from 'node:fs/promises';

const missing = [];
for (const file of ['lib/build.js', 'public/reader/share.js', 'public/app/app.js', 'public/app/index.html']) {
  await access(new URL(file, import.meta.url)).catch(() => missing.push(file));
}
if (missing.length) {
  console.error(`Not deployed: ${missing.join(', ')} missing. Run "node share/build.mjs" from the repository's root, then deploy again.`);
  process.exit(1);
}
