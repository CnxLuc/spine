# Spine for iPhone and iPad

Spine for iPhone and iPad is the same reading layer as the browser extension, as an app. It keeps a library of the articles you send it and opens each one as a calm page with the four lenses: Read, Skim, Supercut and Outline. On iPad, landscape can lay an article out as two facing book pages or a single column, with Contents and Reading notes beside the text, Split View and Slide Over support, and keyboard shortcuts. ChatGPT reads each article once, on your own ChatGPT plan, through Sign in with ChatGPT.

## Install Spine from TestFlight

Open Spine's TestFlight link on your iPhone or iPad, install Apple's TestFlight app if it asks, then install Spine. You need iOS 26 or iPadOS 26 or later, and ChatGPT Plus or Pro to read with ChatGPT. Each build works for 90 days, and TestFlight offers the next one.

## Put Spine on your iPhone or iPad with Xcode

You need a Mac with Xcode 26 or later, Node 22 or later, and an iPhone or iPad with iOS 26 or iPadOS 26 or later. A free Apple Account is enough.

1. Run `npm install` at the root of this repository.
2. In Xcode, open Settings, then Accounts, and add your Apple Account.
3. Plug in your iPhone or iPad, unlock it and tap Trust.
4. On the device, open Settings, then Privacy & Security, turn on Developer Mode and let it restart.
5. The first time only, register Spine's App Group, which only Xcode's window can do for a free account. Open `ios/Spine.xcodeproj`, select the Spine target, then Signing & Capabilities. Choose your team and tick `group.com.cnxluc.spine` under App Groups.
6. Run `ios/tools/install-on-iphone.sh` from the root of the repository (it installs on whichever paired iPhone or iPad is plugged in).
7. The first time Spine opens, iOS asks you to trust its developer. Open Settings, then General, then VPN & Device Management, choose your Apple Account and select Trust.

With a free Apple Account, iOS keeps the app for 7 days. Run the script again to renew it. If Apple says the app's identifier is taken, run it with your own: `SPINE_ID=com.yourname.spine ios/tools/install-on-iphone.sh`.

If the script cannot find your account, use Xcode instead:

1. Open `ios/Spine.xcodeproj`.
2. Select the Spine project, then the Spine target, then Signing & Capabilities, and choose your team. Do the same for the SpineShare target.
3. Choose your iPhone at the top of the window and select Run.

## Send Spine an article

In Safari or any other app, tap Share, then Spine. From Safari, Spine gets the page as you see it, so articles you can only read signed in come through whole. You can also paste a link in the app.

## Highlight a passage

Touch and hold a word, adjust the selection, then tap a colour. Tap a highlight to change its colour or remove it. Highlights stay with the article on your iPhone. Pair your phone to see the same highlights in your browser.

## Sync with your browser

In the app, open Settings and select Turn on sync. To add your browser, copy the pairing code under Assistant (MCP) and paste it under Library sync in the extension settings. If you already have a library in your browser, copy its code there, paste it in the app and select Pair this iPhone or Pair this iPad. Use the same code on every device to keep your Mac, iPhone and iPad in sync. Keep the code private. The app includes existing articles and excludes its sample. Reading and highlighting work offline, and pulling down on the library list checks for changes right away. Once you reconnect, changes and deletions reach your other devices. Disconnect stops further transfers and keeps your local articles.

## Connect Claude or another assistant

Once sync is on, an assistant can see the page you have open, or the last one after you leave Spine or lock the phone. [The guide](https://cnxluc.github.io/spine/assistant.html) has the steps. To stop sharing the page, turn off Share open screen under Assistant (MCP).

## Share an article

Tap Share in the article, or touch and hold the article in your library and choose Share link. Spine asks who it's from the first time. It then makes a link to the article with its notes, and opens the share sheet. Whoever opens the link reads the article in their browser with every lens ready, or in Spine if they have it, where it stays in their library. Neither of you needs an account.

If ChatGPT is still writing the notes, Spine waits for them. Sharing again keeps the same link, with the latest notes. To delete it, open the article's More menu and choose Stop sharing. To send the article's own address, choose Share the original link there.

The first time you share, Apple confirms to the share server that a genuine copy of Spine is asking, and the server gives your device what it needs to make links and stop them. [How the share server works](../share/README.md#how-the-app-shares-without-an-account) says more. The simulator can't ask Apple, so testing there takes the `-SpineShareDevice` launch argument.

## Read on your ChatGPT plan

The first time you open Spine, or open an article, choose Continue with ChatGPT. Sign in to ChatGPT in the sheet that opens and allow Spine to use your plan. Spine then reads each article you open. It needs ChatGPT Plus or Pro.

Reading counts toward your plan's usage limits, like any other use. To see or limit Spine's usage, open the reading notes in an article and select Manage usage.

## What leaves your iPhone

With sync enabled, Spine sends encrypted copies of rebuilt articles, their notes, highlights, reading progress and reading speed to its sync server. When you share an article, Spine puts its text, its notes and the name you gave on a page that anyone with the link can read. It shows the share server a random id with each link, so that nobody else can change or delete yours. When you use ChatGPT, Spine sends the article text to OpenAI. When you ask a book something, it sends your question, the conversation so far, your highlights and notes in that book, and passages from it. Chats stay on the device: sync and sharing leave them out. Your ChatGPT sign-in stays in the iPhone's Keychain and only goes to OpenAI. The reader's web view never sees it. Notes are saved on the iPhone, so opening an article again is instant and uses none of your plan.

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

The Xcode project is generated from `ios/project.yml`. After changing it, run `xcodegen` in `ios`. The project comes out the same whatever the checkout's folder is called.

```sh
node ios/web/build.mjs --dev                          # the reader, readable
node ios/web/test/look.mjs <url> [name]               # the reader in WebKit, at iPhone size
node ios/web/test/stand-in.mjs --notes=<saved.json>   # a stand-in for OpenAI, for the simulator
node test/share-server.mjs 8769                       # a share server on this computer, after node share/build.mjs --test
node --test ios/tools/asc.test.mjs                    # the App Store Connect tool, against a fake
node --test ios/tools/ci-evidence.test.mjs            # the tool that fetches CI's screenshots, against a local repository
ios/tools/check-app.sh <Spine.app or .xcarchive>      # what App Store Connect checks for
ios/tools/typecheck.sh                                # the Swift, on a Mac without Xcode's iOS platform
ios/tools/typecheck-unit-tests.sh                     # the unit tests, the same way
ios/tools/typecheck-ui-tests.sh                       # the UI tests, the same way
xcodebuild -project ios/Spine.xcodeproj -scheme Spine \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

Debug builds take launch arguments for testing in the simulator, such as `-SpineOpenAIIssuer http://127.0.0.1:8765` and `-SpineOpenAIAPI http://127.0.0.1:8765/v1` to use the stand-in. `Debug` in `ios/Spine/App/SpineApp.swift` lists them, and `LibraryLayout` in `ios/Spine/Library/GalleryCards.swift` has `-SpineLibraryLayout gallery`, which opens the library as a gallery. The UI tests look for the stand-ins on ports 8765 to 8769. If something else has those ports, start the stand-ins from another one and run `xcodebuild test` with `TEST_RUNNER_SPINE_STANDIN_PORT_BASE` set to it.

GitHub's Macs build and test Spine for every push that changes `ios/`, `src/`, `share/` or the npm packages, through `.github/workflows/ios.yml`. They run the tests of the App Store Connect and evidence tools, build Spine for an iPhone 17 Pro simulator, check the built app with `check-app.sh`, then run the unit tests and the UI test. Each run keeps its logs and test results:

```sh
gh run list --workflow iPhone --branch <branch>
gh run view <run id> --log-failed
gh run download <run id>
```

Each run also publishes its screenshots and logs to the branch `ci-evidence/<branch>`, so they can be read without signing in to GitHub. `ios/tools/ci-evidence.sh <branch> <folder>` waits for the evidence of the checked-out commit and extracts it.

## Send a build to TestFlight

The workflow's testflight job archives Spine, checks the archive, signs it for the App Store, uploads it and sets it up in TestFlight. It runs only when started by hand, and only after the tests pass:

```sh
gh workflow run iPhone --ref <branch>                  # or Actions, iPhone, Run workflow
gh workflow run iPhone --ref <branch> -f friends=false # for Spine team only, without review
gh workflow run iPhone --ref main -f invite_only=true -f invite_email=friend@example.com -f invite_first_name=Friend # invite a friend in seconds, without a build
```

GitHub only offers to run a workflow that is on the default branch. Before the first run, the account holder does the one-time steps in `ios/TESTFLIGHT.md`, and the API key and review contact go into the repository's secrets:

```sh
gh secret set APPLE_TEAM_ID              # the team ID, from Membership details
gh secret set ASC_KEY_ID                 # the API key's ID
gh secret set ASC_ISSUER_ID              # the issuer ID, above the list of keys
gh secret set ASC_KEY_P8 < AuthKey_<key ID>.p8
gh secret set BETA_CONTACT_FIRST_NAME
gh secret set BETA_CONTACT_LAST_NAME
gh secret set BETA_CONTACT_EMAIL         # also gets testers' feedback
gh secret set BETA_CONTACT_PHONE
```

Without them, the job stops at its first step and names the missing ones.

Every upload is version 1.0, with a build number from the time in UTC, such as 20261203.729 for 07:29 on 3 December 2026, from `ios/tools/build-number.sh`. App Store Connect needs a higher number each time. `ios/tools/ExportOptions.plist` tells Xcode to sign Spine for the App Store and upload it straight away.

The job ends with `ios/tools/asc.mjs`, which also runs on its own with the key in its environment. It needs only Node, and `--dry-run` prints its requests without sending them:

```sh
export ASC_KEY_ID=<key ID> ASC_ISSUER_ID=<issuer ID> ASC_KEY_PATH=<path to the .p8 file>
node ios/tools/asc.mjs ids                    # registers the bundle IDs, with App Groups and Associated Domains
node ios/tools/asc.mjs app                    # finds the app record
node ios/tools/asc.mjs testflight --build <build number> --external --submit
```

`testflight` needs the `BETA_CONTACT_` variables as well. It fills in TestFlight from the sections of `ios/TESTFLIGHT.md`, gives the build to the Friends group and sends it to Beta App Review. It then turns on Friends' public link, for up to 100 testers. If Apple refuses the link before the first review ends, run the same command again after Apple approves the build.
