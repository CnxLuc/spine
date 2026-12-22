# Spine’s share server

The share server keeps shared articles and shows each one at a short address, in Spine’s reader. It uses Vercel functions and a private Vercel Blob store. Spine’s own runs at read-with-spine.vercel.app.

It also serves Spine for iPhone, the web app at `/app`, from [src/app](../src/app) and [share/app](app). The app fetches articles through `/api/fetch`, because a web page can’t fetch other sites itself.

## How a share works

1. The reader’s share menu, or Share in the iPhone app, sends the server the article as Spine found it, with its notes and the name of whoever shares it.
2. The server keeps the share and answers with a link, such as `https://read-with-spine.vercel.app/Ab3dEf7h`.
3. The link opens Spine’s own reader on a plain page. The reader builds the article from the copy in the page, as the extension builds it from the original, and applies the notes when they fit the text. No one reads the article again.
4. In the iPhone app, the link opens in the app instead. The app takes the article and its notes from the same page.

The page checks every block of the article against the shape Spine’s rebuilder gives it, in [src/content/clean.js](../src/content/clean.js). Pages also run no script but the reader’s own. A share cannot run code, whatever it carries.

Pages stay in Vercel’s cache for a minute at most. A changed or deleted share shows within 2 minutes.

## Requests

Pages need no key. `/api/fetch` needs the server’s key, as `Authorization: Bearer <key>`. `/api/share` accepts either of these:

- the server’s key, which can change or delete any link
- a [paired device’s](#private-library-sync) library identifier and signature, as `Bearer <identifier>.<signature>`, which can change or delete only the links made from that library

The server keeps the library’s identifier with the share, and leaves it off the page.

| Request | What it does |
| --- | --- |
| `POST /api/share` | Makes a link for the share in the body |
| `PUT /api/share?id=…` | Shows a new share at the same link |
| `DELETE /api/share?id=…` | Deletes the share, so the link stops working |
| `GET /api/share` | Checks a key |
| `GET /api/share?id=…` | Checks that a link still works |
| `GET /<id>` | Shows the shared article |
| `GET /api/fetch?url=…` | Fetches a web page for Spine for iPhone, after redirects, and says where it ended up. It refuses addresses inside a private network and pages over 6 MB |
| `GET /app/` | Spine for iPhone |
| `GET /.well-known/apple-app-site-association` | Tells iPhones and iPads that Spine’s app opens this server’s links, once `APPLE_APP_ID` is set |

## Private library sync

The separate `/api/sync` function uses the same private store and `SHARE_KEY`. Deploy it with the updated clients before pairing. The browser generates a random 256-bit secret and sends its digest to the server for a signature. Devices use the digest and signature for requests. Rotating `SHARE_KEY` invalidates pairing credentials. The native app uses Spine’s own server.

The owner can start a library with the share key. For separate provisioning, set a random `SYNC_SETUP_KEY` as a sensitive production variable. Use it only with `createCode` to issue a new pairing code. Give the device the pairing code, keeping the setup key out of its share settings. The setup key cannot fetch articles, publish shares or read a library. It can be retired without disconnecting paired devices.

The server stores a compressed, AES-GCM encrypted index and encrypted article files under `sync/v1/`, outside the public link namespace. An index write checks the previous version to prevent a stale write from replacing newer changes. A conflict triggers a fresh merge. The API accepts up to 4 MiB per encoded request. Removed entries retain an encrypted deletion record. If an upload is interrupted, an unreferenced encrypted file may remain.

Run `node --test test/sync.test.mjs` from the repository root. For the three clients, run `node build.mjs --test && node share/build.mjs --test && node ios/web/build.mjs && node test/sync-check.mjs`. The tests use an in-memory store and a stand-in for the native file bridge.

## Remote agent access

After deployment, configure a trusted Streamable HTTP MCP client such as Grok Bot with `https://read-with-spine.vercel.app/api/mcp`. Set its bearer token to the library pairing code through the client’s secret settings. The share key and setup key cannot be used as MCP tokens. The endpoint accepts JSON-RPC POST requests (2025-03-26 and 2024-11-05) and OPTIONS preflight. It needs no session, Mac or public article link.

**Anyone with the pairing code can read, replace or remove any article.** Unlike [local intake](../README.md#save-articles-from-an-agent), this route sends the pairing secret over HTTPS to the function. The function verifies the signature with `SHARE_KEY`, decrypts in request memory, and writes only encrypted files to private Blob storage. Do not enable header or payload logging in clients, proxies or tracing. Keep using local intake if the secret must stay on the device.

The same four tools run on both routes. `spine_add` accepts a title and either Markdown or an array of clean HTML blocks. `spine_get` defaults to 12,000 characters and supplies a continuation offset. `spine_list` defaults to 20 items, at most 100. Search may need to decrypt every article because titles live in the bodies. `spine_remove` records a deletion before retiring the old file. An explicit overwrite preserves progress unless reset is requested, which writes a timestamped position at the start.

All function imports are inside `share/` or provided by Node and the existing Blob package. The eight-character share rewrite does not match `/api/mcp`. Run `node --test test/intake*.test.mjs` from the repository root with Chrome or Playwright Chromium installed. These tests use isolated stores. Rebuild with `node share/build.mjs` before deployment.

## Run your own

From the repository’s root:

1. Run `npm install --prefix share`.
2. Run `node share/build.mjs` to build the shared page into `share/public/reader` and Spine for iPhone into `share/public/app`.
3. In `share`, run `vercel link`, then `vercel blob create-store <name> --access private` to make a private store for the shares.
4. Run `vercel env add SHARE_KEY production` and give it a key of at least 16 characters. To fix the address links use, set `SHARE_ORIGIN` the same way.
5. To have links open in your own build of the iPhone app, run `vercel env add APPLE_APP_ID production` and give it the app’s identifier after your team’s, such as `ABCDE12345.com.example.spine`. Then put your address in `ios/project.yml` and `ios/Spine/Model/SpineLink.swift`.
6. Run `vercel deploy --prod` in `share`.
7. In Spine’s settings, under Advanced, set Share server to your address and Share key to your key.

Build the page again before each deploy, so pages load the reader you deploy. The build isn’t in Git, so a fresh checkout has none, and a server deployed without it answers every link with an error. [check-build.mjs](check-build.mjs) makes that deployment fail, and the last working one stays up.

## Test

Run `node build.mjs --test && node share/build.mjs --test && node test/share-check.mjs`. The check runs the server on your computer and shares 4 real articles whose notes are saved in `test/.profile`, as the other reader checks do. It opens each link in a browser without Spine and checks that every lens shows exactly what the extension shows. It also checks phones, link previews, sharing again, deleting, the key, and a share that carries scripts.

`node --test test/share.test.mjs` checks who can make, change and delete a link. `node share/build.mjs --test && node test/share-page.mjs` opens a link as someone who has never seen Spine, on a phone, a tablet and a computer.

`node test/share-server.mjs 8769` runs the server on your computer with one link in it. The iPhone app’s UI tests share with that one.

`node test/app-check.mjs` checks Spine for iPhone the same way, with a stand-in for OpenAI. Spine’s settings sign in for the iPhone. The app takes the sign-in, adds an article by its link and reads it, in Chromium and in WebKit at iPhone size.
