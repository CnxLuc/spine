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

Pages need no key. `/api/fetch` needs the server’s key, as `Authorization: Bearer <key>`. `/api/share` accepts any of these:

- the server’s key, which can change or delete any link
- an identifier and signature that the [iPhone app](#how-the-app-shares-without-an-account) asked for, as `Bearer <identifier>.<signature>`
- the identifier and signature of a [paired library](#private-library-sync), in the same form

An identifier can change or delete only the links made with it, and make or change 100 a day. The server keeps it with the share, and leaves it off the page.

| Request | What it does |
| --- | --- |
| `POST /api/share` | Makes a link for the share in the body |
| `PUT /api/share?id=…` | Shows a new share at the same link |
| `DELETE /api/share?id=…` | Deletes the share, so the link stops working |
| `GET /api/share` | Checks a key |
| `GET /api/share?id=…` | Checks that a link still works |
| `GET /<id>` | Shows the shared article |
| `POST /api/device` | Signs an identifier for a genuine copy of the iPhone app |
| `GET /api/fetch?url=…` | Fetches a web page for Spine for iPhone, after redirects, and says where it ended up. It refuses addresses inside a private network and pages over 6 MB |
| `GET /app/` | Spine for iPhone |
| `GET /.well-known/apple-app-site-association` | Tells iPhones and iPads that Spine’s app opens this server’s links, once `APPLE_APP_ID` is set |

## How the app shares without an account

Anyone with Spine on an iPhone or iPad can make links. The server has no list of people and gives nobody a password. It needs to know only that Spine is asking, and Apple’s [App Attest](https://developer.apple.com/documentation/devicecheck/establishing-your-app-s-integrity) confirms that:

1. With the first link, the app makes up a random identifier. It asks Apple to confirm that a genuine copy of Spine, on a real device, is asking about that identifier.
2. The app sends the identifier and Apple’s confirmation to `/api/device`. The server checks that Apple signed it, for the app that `APPLE_APP_ID` names and for this identifier.
3. The server answers with its signature for the identifier, and keeps nothing. The app shows both with each link it makes, changes or deletes.

The signature comes from `SHARE_KEY`. After you change the key, the app gets a new signature for the same identifier by itself, and keeps its links. The app stores both beside the list of links it made, so they move to a new iPhone together in a backup. Deleting the app deletes them, and its links then go on working until someone with the server’s key deletes them.

When the server refuses a confirmation, it writes the reason to its log as `Device refused: …`.

To take down a page that somebody else made, send `DELETE /api/share?id=<id>` with the server’s key, or delete `shares/<id>.json` from the store. The page is gone within 2 minutes.

## Private library sync

The separate `/api/sync` function uses the same private store and `SHARE_KEY`. Deploy it with the updated clients before pairing. The browser generates a random 256-bit secret and sends its digest to the server for a signature. Devices use the digest and signature for requests. Rotating `SHARE_KEY` invalidates pairing credentials. The native app uses Spine’s own server.

Anyone with Spine on an iPhone or iPad can start a library, up to 10 a day. The app shows the signed identifier it [makes links with](#how-the-app-shares-without-an-account), and the server signs the new library’s digest. The owner can start one with the share key. For separate provisioning, set a random `SYNC_SETUP_KEY` as a sensitive production variable. Use it only with `createCode` to issue a new pairing code. Give the device the pairing code, keeping the setup key out of its share settings. Neither a device nor the setup key can get a new signature for a library that already has data. The setup key cannot fetch articles, publish shares or read a library. It can be retired without disconnecting paired devices.

The server stores a compressed, AES-GCM encrypted index and encrypted article files under `sync/v1/`, outside the public link namespace. An index write checks the previous version to prevent a stale write from replacing newer changes. A conflict triggers a fresh merge. The API accepts up to 4 MiB per encoded request. Removed entries retain an encrypted deletion record. If an upload is interrupted, an unreferenced encrypted file may remain.

Run `node --test test/sync.test.mjs` from the repository root. For the three clients, run `node build.mjs --test && node share/build.mjs --test && node ios/web/build.mjs && node test/sync-check.mjs`. The tests use an in-memory store and a stand-in for the native file bridge.

## Remote agent access

People follow [the setup guide](https://cnxluc.github.io/spine/assistant.html), and assistants [llms.txt](https://cnxluc.github.io/spine/llms.txt). Both are in `docs/`. The server sends `/llms.txt` there, and names it when it turns a request down.

Add `https://read-with-spine.vercel.app/api/mcp` to a trusted Streamable HTTP MCP client. Clients with OAuth open a sign-in page that asks for the pairing code. For others, set the bearer token to the pairing code through the client’s secret settings. The share key and setup key cannot be used as MCP tokens. The endpoint accepts JSON-RPC POST requests (protocol versions 2024-11-05 to 2025-11-25) and OPTIONS preflight. It needs no session, Mac or public article link.

**Anyone with the pairing code can read, replace or remove any article.** Unlike [local intake](../README.md#save-articles-from-an-agent), this route sends the pairing secret over HTTPS to the function. The function verifies the signature with `SHARE_KEY`, decrypts in request memory, and writes only encrypted files to private Blob storage. Do not enable header or payload logging in clients, proxies or tracing. Keep using local intake if the secret must stay on the device.

Both routes share the same tools, except that only the local one imports files and links. `spine_add` accepts a title and either Markdown or an array of clean HTML blocks. `spine_get` defaults to 12,000 characters and supplies a continuation offset. `spine_list` defaults to 20 items, at most 100. Search may need to decrypt every article because titles live in the bodies. `spine_remove` records a deletion before retiring the old file. An explicit overwrite preserves progress unless reset is requested, which writes a timestamped position at the start.

All function imports are inside `share/` or provided by Node and the existing Blob package. The eight-character share rewrite does not match `/api/mcp`. Run `node --test test/intake*.test.mjs` from the repository root with Chrome or Playwright Chromium installed. These tests use isolated stores. Rebuild with `node share/build.mjs` before deployment.

## Run your own

From the repository’s root:

1. Run `npm install --prefix share`.
2. Run `node share/build.mjs` to build the shared page into `share/public/reader` and Spine for iPhone into `share/public/app`.
3. In `share`, run `vercel link`, then `vercel blob create-store <name> --access private` to make a private store for the shares.
4. Run `vercel env add SHARE_KEY production` and give it a key of at least 16 characters. To fix the address links use, set `SHARE_ORIGIN` the same way.
5. To let your own build of the iPhone app make links, and open them, run `vercel env add APPLE_APP_ID production` and give it the app’s identifier after your team’s, such as `ABCDE12345.com.example.spine`. Then put your address in `ios/project.yml` and `ios/Spine/Model/SpineLink.swift`.
6. Run `vercel deploy --prod` in `share`.
7. In Spine’s settings, under Advanced, set Share server to your address and Share key to your key.

Build the page again before each deploy, so pages load the reader you deploy. The build isn’t in Git, so a fresh checkout has none, and a server deployed without it answers every link with an error. [check-build.mjs](check-build.mjs) makes that deployment fail, and the last working one stays up.

## Test

Run `node build.mjs --test && node share/build.mjs --test && node test/share-check.mjs`. The check runs the server on your computer and shares 4 real articles whose notes are saved in `test/.profile`, as the other reader checks do. It opens each link in a browser without Spine and checks that every lens shows exactly what the extension shows. It also checks phones, link previews, sharing again, deleting, the key, and a share that carries scripts.

`node --test test/share.test.mjs test/device.test.mjs` checks who can make, change and delete a link, and that nothing but Spine’s app gets a signature. `node share/build.mjs --test && node test/share-page.mjs` opens a link as someone who has never seen Spine, on a phone, a tablet and a computer.

`node test/share-server.mjs 8769` runs the server on your computer with one link in it. The iPhone app’s UI tests share with that one.

`node test/app-check.mjs` checks Spine for iPhone the same way, with a stand-in for OpenAI. Spine’s settings sign in for the iPhone. The app takes the sign-in, adds an article by its link and reads it, in Chromium and in WebKit at iPhone size.
