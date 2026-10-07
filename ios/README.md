# Spine for iPhone

Spine for iPhone is the same reading layer as the browser extension, as an app. It keeps a library of the articles you send it and opens each one as a calm page with the four lenses: Read, Skim, Supercut and Outline. ChatGPT reads each article once, on your own ChatGPT plan, through Sign in with ChatGPT.

## Put Spine on your iPhone

You need a Mac with Xcode 26 or later, Node 22 or later, and an iPhone with iOS 26 or later. A free Apple Account is enough.

1. Run `npm install` at the root of this repository.
2. In Xcode, open Settings, then Accounts, and add your Apple Account.
3. Plug in your iPhone, unlock it and tap Trust.
4. On the iPhone, open Settings, then Privacy & Security, turn on Developer Mode and let the phone restart.
5. The first time only, register Spine's App Group, which only Xcode's window can do for a free account. Open `ios/Spine.xcodeproj`, select the Spine target, then Signing & Capabilities. Choose your team and tick `group.com.cnxluc.spine` under App Groups.
6. Run `ios/tools/install-on-iphone.sh` from the root of the repository.
7. The first time Spine opens, the iPhone asks you to trust its developer. Open Settings, then General, then VPN & Device Management, choose your Apple Account and select Trust.

With a free Apple Account, iOS keeps the app for 7 days. Run the script again to renew it. If Apple says the app's identifier is taken, run it with your own: `SPINE_ID=com.yourname.spine ios/tools/install-on-iphone.sh`.

If the script cannot find your account, use Xcode instead:

1. Open `ios/Spine.xcodeproj`.
2. Select the Spine project, then the Spine target, then Signing & Capabilities, and choose your team. Do the same for the SpineShare target.
3. Choose your iPhone at the top of the window and select Run.

## Send Spine an article

In Safari or any other app, tap Share, then Spine. From Safari, Spine gets the page as you see it, so articles you can only read signed in come through whole. You can also paste a link in the app.

## Read on your ChatGPT plan

The first time you open Spine, or open an article, choose Continue with ChatGPT. Sign in to ChatGPT in the sheet that opens and allow Spine to use your plan. Spine then reads each article you open. It needs ChatGPT Plus or Pro.

Reading counts toward your plan's usage limits, like any other use. To see or limit Spine's usage, open the reading notes in an article and select Manage usage.

## What leaves your iPhone

Spine sends the text of each article you open to OpenAI, and nothing else. Your ChatGPT sign-in stays in the iPhone's Keychain and only goes to OpenAI. The reader's web view never sees it. Notes stay on the iPhone, so opening an article again is instant and uses none of your plan.

## How it works

Spine signs in with OpenAI's flow for open-source apps that run on your own device. OpenAI sends the sign-in back to an address on the iPhone itself, `http://127.0.0.1` on a port Spine picks, where Spine listens only while you sign in.

The reader is the extension's own engine in a web view. `ios/web/build.mjs` bundles it from `src/` with the phone's touch interface around it. The app draws the chrome: the top buttons, the lens bar, the sheets and the library.

| Folder | What it holds |
| --- | --- |
| `ios/web` | The phone's reader, the bridge to Swift and the build |
| `ios/Spine/Reader` | The reader screen, its lens bar, status and sheets |
| `ios/Spine/Library` | The library, its rows and adding a link |
| `ios/Spine/ChatGPT` | Sign in with ChatGPT, tokens and the streaming client |
| `ios/Spine/Engine` | Fetching pages and finding the article in them |
| `ios/Spine/Model` | Saved articles, notes, positions and settings |
| `ios/ShareExtension` | Spine in the share sheet |

## Build and test

The Xcode project is generated from `ios/project.yml`. After changing it, run `xcodegen` in `ios`.

```sh
node ios/web/build.mjs --dev                          # the reader, readable
node ios/web/test/look.mjs <url> [name]               # the reader in WebKit, at iPhone size
node ios/web/test/stand-in.mjs --notes=<saved.json>   # a stand-in for OpenAI, for the simulator
xcodebuild -project ios/Spine.xcodeproj -scheme Spine \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

Debug builds take launch arguments for testing in the simulator, such as `-SpineOpenAIIssuer http://127.0.0.1:8765` and `-SpineOpenAIAPI http://127.0.0.1:8765/v1` to use the stand-in. `Debug` in `ios/Spine/App/SpineApp.swift` lists them all.
