# Spine

Spine is a reading layer for long writing, in Aside or any Chromium browser. It turns an article into a calm reader view, keeps its images, and uses ChatGPT or Claude to find the sentences that carry the piece. You choose how much of the text you see: all of it, the key sentences with the rest folded away, or a short note for each section.

The reading ideas come from Tareq Ismail’s [Reading Long Form prototype](https://github.com/onepixelaway/interfaces-that-think/tree/main/reading-long-form), episode 2 of [Interfaces that think](https://tareqistyping.com/interfaces-that-think/). Spine takes them from one essay to any article on the web.

## Install Spine

Spine works in Chrome, Arc, Brave, Edge, Dia and Aside. Until its Chrome Web Store listing is live, you install the download:

1. Download [spine.zip](https://github.com/CnxLuc/spine/releases/latest/download/spine.zip) and open it to unzip it.
2. Move the `spine` folder somewhere you’ll keep it, such as Documents. Your browser runs Spine from this folder.
3. Type `chrome://extensions` in your browser’s address bar and turn on Developer mode, top right.
4. Select Load unpacked and choose the `spine` folder.

Spine then opens a welcome page that shows you how to pin it and open it. The [website](https://cnxluc.github.io/spine/#install) shows where to select on the extensions page.

To update a downloaded Spine, download it again, replace the folder’s contents, and select the reload arrow on Spine’s card on `chrome://extensions`. Your notes and settings stay.

## Open Spine on an article

Press ⌥⇧S on any article, or use Spine’s toolbar button, or right-click the page and choose Read with Spine. Press Esc to close it. The page underneath stays as it was.

Spine opens straight away with the article as plain, readable text. ChatGPT or Claude then reads it once, which takes 15 to 60 seconds, and the key sentences light up as they are chosen. The notes are saved in your browser, so opening the article again is instant and free.

## Highlight a passage

Select some text and choose yellow, mint, blue or pink. Press **H** for yellow. Tap or click a highlight to change its colour or remove it. You can highlight a passage before the reading notes arrive, or without asking for notes at all.

Highlights come back when you reopen the article. Each keeps a copy of its text, up to 1,000 characters. Older highlights get theirs when you reopen the article in the extension or web reader, if the text still matches. Highlights sync with paired devices and stay out of share links.

## Choose how much of the text to see

The dock at the bottom has 4 lenses, each with its reading time:

- Read shows everything, as written
- Skim shows everything, but while you scroll the key sentences stay and the rest fades to a quarter; it comes back when you stop. On a phone, where there’s no ⌥ to hold, the fade stays on until you leave Skim, and a tap on a faded paragraph brings it back
- Supercut keeps only the key sentences and folds the rest into small pills, each with a short line in the author’s voice; rest on a pill to open it, click to pin it open
- Outline folds each long section under a 1 to 3 sentence note; click a note to open its section

The reading times adapt to your own reading speed as you read. To stop this, turn off **Learn my reading speed** in Spine’s settings. You can also reset your speed there.

Articles without headings get chapters that Claude suggests. Their titles show only in the outline and in the list beside the text, marked ✦.

Switching lens keeps your place: the sentence at the top of the screen stays there.

## Read lists another way

Above a list that could be grouped differently, a sentence names how the author ordered it, for example “These reasons are organized from leverage to tone”. Rest on the dropdown to choose another grouping, such as “by how sure I am”. Lists with long items can also show as cards you slide through, each with an icon. Turn cards on from the ✦ panel.

## Other things you can do

- Hold ⌥ to see the key sentences without scrolling.
- Use the outline on the left (wide windows) to jump between sections. Rest on a section to read its note.
- Change theme, font, size, column width and line spacing from the Aa panel.
- Copy the supercut, the outline or the whole article as Markdown, or save the outline and supercut to Obsidian as a new note.
- Close Spine and open it again later: it picks up where you left off.

## Share a link

You can share the article you’re reading as a link. Whoever opens it reads the article in Spine’s reader, with your notes, in any browser. They do not need Spine or an AI plan, because the link carries the notes Spine already wrote. All 4 lenses work, and so do the outline, the lists, the shortcuts and the Aa panel. The page says who sent it, if you give a name, and shows a first-time reader how to start.

In your browser, select the share button at the top right, then Share a link. Spine copies the link. In the iPhone and iPad app, tap Share in the article, or touch and hold the article in your library, then send the link as you would any other. If the notes are still being written, Spine waits for them.

Sharing the same article again keeps the same link, with the latest notes. Select Stop sharing to delete the copy, and the link stops working within 2 minutes. Deleting the article from your library leaves its link working.

On an iPhone or iPad with Spine, a link opens in the app. The article stays in the library with its notes, ready in every lens.

Shared pages credit the author, link to the original and ask search engines not to list them.

Anyone with the iPhone and iPad app can make links. There is no account to create. To make links in a browser, [pair it with your library](#sync-your-library), or add a key for the share server in Spine’s settings under Advanced. To run your own server, read [how the share server works](share/README.md).

## Sync your library

Pair once to have every article you open with the extension appear on your iPhone and iPad. Articles you add on your phone or iPad also appear under **Library sync** in the extension settings. Choose a title there to open the saved copy.

1. Open **Settings** next to the close button in the reader, or right-click the extension icon and choose **Spine settings**. Under **Library sync**, select **Copy pairing code**. If you don’t have a library yet, start one on your iPhone or iPad instead: open **Settings** in the app, select **Turn on sync**, then copy the code under **Assistant (MCP)** and paste it in the extension. With the server’s own key, you can also start one in the extension.
2. In the [iPhone and iPad app](ios/README.md) or the home-screen web app, go to **Settings → Library sync** and paste the code. Select **Pair this iPhone**, **Pair this iPad** or **Pair this device**. On the web app’s welcome screen, you can also choose **Pair a library without ChatGPT**. To connect another device or browser, paste the same code in its settings.
3. Keep the code private. Anyone with it can read and change your library. Disconnecting stops future sync on that device and keeps the local copies.

On iPhone and iPad, open **Settings** from the library. While reading, it’s in the … menu on iPhone and at the top left on iPad. After pairing, edits sync automatically. Spine checks for changes on launch, when the app becomes active, when you pull down on the library list, and about once a minute while open. **Sync now** is optional.

Sync covers saved articles, including subscriber text, their AI notes, highlights, reading progress and reading speed. It includes existing phone articles and browser articles opened in Spine after pairing. Reopen an older browser article to include it. It leaves out sign-ins, original page HTML, public share pages and the bundled sample. Devices encrypt the library before sending it to the server. You can read and highlight offline. Spine checks for changes when active and retries after reconnecting. Changes to different highlights merge. The latest saved position wins, even when you scroll back. Removing an article removes it from paired libraries too.

## Connect Claude or another assistant

Claude can see the page you have open in Spine, read your library and add highlights and notes. [The setup guide](https://cnxluc.github.io/spine/assistant.html) takes about 3 minutes. Assistants can follow [llms.txt](https://cnxluc.github.io/spine/llms.txt) and do most of it for you.

## Save articles from an agent

Use Node 22.1 or newer. The local CLI and stdio MCP server encrypt articles on this computer. The sync server receives encrypted files, a library identifier and a signature. The optional [remote MCP endpoint](share/README.md#remote-agent-access) lets a cloud agent work while your computer is off. That route gives the agent and the remote function access to the whole library in plain text.

From the repository root, pair using the existing Aside extension and check the library.

```sh
tools/spine-intake.mjs setup --from-aside
tools/spine-intake.mjs list --limit 5
```

If Aside has compacted its storage, pipe a pairing code privately to `tools/spine-intake.mjs setup --code-stdin`. Both methods save only the server and code in `~/.config/spine/sync.json` with mode `0600`. Alternatively, set `SPINE_SYNC_CODE` through your secret manager and optionally `SPINE_SYNC_SERVER` for a custom server. Keep codes out of command arguments, source files, logs and chats.

For local MCP, use command `node` with the absolute path to [mcp/spine-mcp.mjs](mcp/spine-mcp.mjs) as its only argument. It has eight tools:

- `spine_list` lists or searches articles and books, and `spine_remove` deletes one.
- `spine_add` saves an article, and `spine_get` reads one back.
- `spine_add_book` saves a book from chapters you supply, and `spine_get_book` reads its details and chapters.
- `spine_import_url` imports a public PDF link, and `spine_import_file` a local EPUB, PDF, Markdown or text file. Only the local server has these two.

The CLI offers the same operations. `spine-intake.mjs` handles articles and imports, and `spine-book.mjs` reads books.

```sh
tools/spine-intake.mjs add --title "The harbour" --byline "Ada" --site "Field notes" --url https://example.org/harbour --file article.md
tools/spine-intake.mjs list --query harbour --json
tools/spine-intake.mjs get https://example.org/harbour --max-chars 12000 --offset 0
```

Pass complete Markdown via a file or stdin. Use `##` for sections, lists for grouped items and `![caption](url)` for images. MCP also accepts an array of Spine HTML `blocks`. Without a source URL, the title and byline determine a stable library address. This address does not publish a web page.

Check the returned URL with `get`. Reusing a URL requires `--overwrite`, which keeps progress and highlights. Highlights may no longer fit changed sentences, but keep the text you highlighted. Add `--reset-reading-state` to start over. The `remove URL` command deletes the saved copy and highlights across paired devices. Reopen an already open reader to see a replacement.

## Read on your iPhone and iPad

To add an article directly, paste its link in the iPhone and iPad app or choose Share → Spine in Safari. On iPad, landscape opens articles as a two-page book spread or a continuous column, and works with Split View, Slide Over and keyboard shortcuts (`1`–`4`, `[` and `]`, `⌥`, `E`, `J` and `K`, `O`, `H`, and space or arrows to turn pages).

Spine is also available as a web app you add to your home screen. It keeps a library of articles, opens each one in Spine’s reader with the 4 lenses, and reads them on your ChatGPT plan. On a phone, Skim keeps the key sentences in view without scrolling.

1. On your iPhone, open [read-with-spine.vercel.app/app](https://read-with-spine.vercel.app/app/) in Safari. Select Share, then Add to Home Screen.
2. Open Spine from your home screen. Safari and the home-screen app keep separate data, so connect it there.
3. On your computer, open Spine’s settings and find Spine on your iPhone. Select Sign in for your iPhone, then Copy for your iPhone.
4. On your iPhone, select Paste from your Mac.

OpenAI only lets Sign in with ChatGPT finish on a computer, so Spine on your computer signs in on your phone’s behalf. The phone gets a sign-in of its own. It renews itself and talks to OpenAI directly, so the sign-in never passes through Spine’s server. Your computer keeps none of its tokens.

To read an article, copy its link, then select Add. Spine’s server fetches the page, because a web app can’t fetch other sites itself. The phone needs your share key for that, and Copy for your iPhone includes it. Pages you can only read signed in come through as a stranger sees them.

## Keyboard shortcuts

| Keys | What they do |
| --- | --- |
| ⌥⇧S | Open or close Spine |
| 1 2 3 4 | Read, Skim, Supercut, Outline |
| [ and ] | Show more or less of the text |
| ⌥ (hold) | See the key sentences without scrolling |
| E | Open or fold everything in Supercut and Outline |
| J and K | Next or previous section |
| O | Show or hide the outline beside the text |
| T | Next theme |
| − and + | Smaller or larger text |
| ? | All shortcuts |
| Esc | Close a panel, or close Spine |

## Choose who reads

The first time you open Spine on an article, it asks who should read it, right in the reader: ChatGPT or Claude, on a plan you already pay for. Choose one and reading starts as soon as it’s connected. You can also choose in Spine’s settings, or use an Anthropic API key. Without any, Spine still works as a reader view.

### ChatGPT, on your Plus or Pro plan

Select Continue with ChatGPT. A small window opens where you allow Spine to use your ChatGPT plan, and Spine starts reading as soon as you’re back. There is nothing to install, on any computer. Reading counts toward your plan’s usage limits; see or cap Spine’s share in [your ChatGPT usage settings](https://chatgpt.com/settings/usage). Only ChatGPT Plus and Pro plans can be used in other apps.

Spine uses OpenAI’s [Sign in with ChatGPT for open-source apps](https://developers.openai.com/siwc/token-sharing-open-source). OpenAI sends the sign-in window back to an address on your own computer, 127.0.0.1, which Spine watches for, so nothing has to listen there. Spine keeps the sign-in in its own storage in your browser, which websites and the script Spine adds to them can’t read, and sends it only to OpenAI. To sign out, select Sign out in Spine’s settings, or disconnect Spine in your ChatGPT settings.

### Claude, on your Pro or Max plan

Spine reads on your Claude plan through [Claude Code](https://claude.com/claude-code), Anthropic’s app, which comes with Pro and Max. Select Use your Claude plan, and Spine shows you one command to paste, once. On a Mac or Linux, paste it into Terminal:

```sh
curl -fsSL https://cnxluc.github.io/spine/connect.sh | bash
```

On Windows, paste this into PowerShell:

```powershell
irm https://raw.githubusercontent.com/CnxLuc/spine/main/docs/connect.ps1 | iex
```

The command does 3 things. It asks before it installs Claude Code.

1. If Claude Code isn’t on your computer, it installs it with [Anthropic’s own installer](https://claude.ai/install.sh).
2. If Claude Code isn’t signed in, it opens Anthropic’s sign-in in your browser.
3. It adds Spine’s connector, a short script (`native/spine-host.sh`) that your browser starts when Spine asks for a reading, and that only Spine may start.

Spine starts reading as soon as the command finishes. Reading counts toward your plan’s usage limits, like any other use of Claude Code.

The connector runs your own, unmodified `claude -p`, signed in as you, passes the article straight to it and passes back what it prints. It needs nothing else installed: no Python and no Node. On Windows, the command builds the connector on your computer from its source, `native/SpineHost.cs`, with the C# compiler that comes with Windows. If Windows' Smart App Control is on, it blocks programs built on your computer, and the command says so: use ChatGPT instead. Spine never sees your Claude sign-in, and nothing runs in the background.

To remove the connector, run the same command with `bash -s -- --uninstall` on a Mac or Linux. On Windows, run `$env:SPINE_UNINSTALL = 1` in PowerShell first, then the same command.

### Codex, on your ChatGPT plan

If you use [Codex](https://developers.openai.com/codex), the same command connects it too. Spine runs `codex exec` in a read-only sandbox, ignoring your own Codex settings, so it uses your plan’s default model. When several readers are ready, Spine uses Claude Code, then ChatGPT, then Codex, unless you choose in settings.

### An Anthropic API key

1. Get a key at [platform.claude.com](https://platform.claude.com/settings/keys).
2. Open Spine’s settings (right-click Spine’s toolbar button and choose Options).
3. Choose An Anthropic API key, paste the key and select Test.

Claude’s reading is billed by Anthropic to your own API credits, which you buy separately from a Claude.ai Pro or Max subscription. With Claude Opus 5.5, the default, a short post costs about 6¢ and a long essay about 62¢, once: the notes are saved, so reading it again is free. Claude Sonnet 5.5 costs half that and Claude Haiku 4.5 a quarter. Spine shows the cost of each article before it reads and asks first above $1, which you can change in settings.

## What leaves your browser

Library sync is optional and separate from reading with AI. When you agree to have articles read, Spine sends the text of each article you open to whichever reader you chose: OpenAI’s API under your ChatGPT plan, Claude Code or Codex on your computer, which send it on to Anthropic or OpenAI under your plan, or Anthropic’s API with your key. Choosing a reader in the first-run card is that agreement: the card says what Spine sends. Spine keeps the notes in your browser. Your key and your ChatGPT sign-in stay in Spine’s extension storage and are only sent to Anthropic and OpenAI. You can turn this off in Spine’s settings. Read the [privacy policy](https://cnxluc.github.io/spine/privacy.html).

## How Spine works

1. Spine finds the article with Mozilla’s Readability, then rebuilds it from an allowlist of elements, so nothing from the page runs and every article arrives in the same shape.
2. It splits each paragraph, list item and quotation into sentences, and numbers them.
3. It asks for notes in 3 requests, through ChatGPT, Claude Code, Codex or the API. The first streams the key sentences, the supercut and the section notes. The second, run at the same time, finds other groupings for lists. The third writes the bridges for the folds as soon as the key sentences are settled, split into up to 3 parallel requests.
4. It checks every note against the article and drops anything that does not fit, then saves the notes with a fingerprint of the article’s sentences.

Each lens then only changes classes on the numbered sentences, which is why switching is instant.

Through ChatGPT, requests go to OpenAI’s Responses API with structured outputs, using the first model your plan lists unless you choose another in settings, at medium reasoning effort for the notes and low for the rest. Through the API, requests to Claude Opus 5.5 and Sonnet 5.5 use adaptive thinking at medium effort, and server-side fallback if Claude’s safeguards decline an article. Through Claude Code they run as `claude -p` at medium effort, with no tools; through Codex as `codex exec` in a read-only sandbox, ignoring your own Codex settings so it uses your plan’s default model.

## Build and test Spine

You need Node 22 or later.

```sh
npm install
node build.mjs             # builds the extension into dist/
node build.mjs --release   # also zips it for release, into releases/
```

Load `dist/` with Load unpacked on your browser’s extensions page, with developer mode on. After a change, run `node build.mjs` again and reload Spine on the extensions page.

Tests:

```sh
node --test test/*.test.mjs            # unit tests: sentences, notes, folds, the connector and its installer
node build.mjs --test                  # a build the browser tests can drive
node test/look.mjs <url> [name]        # screenshots of Spine on a page
node test/ai.mjs <url> [name] [--engine=claude-code|codex]   # reads a page with your Claude Code or Codex
node --test test/native.test.mjs       # the connector, against fake claude and codex
node --test test/connect.test.mjs      # the connect command, in a stand-in home folder
node --test test/windows.test.mjs      # the Windows connector and its command (on Windows only; CI runs it)
node test/welcome-check.mjs            # the page Spine opens when it's installed
node test/local-check.mjs              # Spine finding Claude Code and Codex
node test/onboard.mjs                  # the first-run card and ChatGPT sign-in, against a stand-in for OpenAI
node ios/web/build.mjs && node test/highlights.mjs  # highlights in the extension and iPhone reader
node share/build.mjs --test && node test/sync-check.mjs  # paired readers with a local sync server
node share/build.mjs --test && node test/share-page.mjs  # the page a Spine link opens, as someone new to Spine
node test/app-check.mjs                # Spine for iPhone, from signing in for it to reading, against a stand-in for OpenAI
node test/tour.mjs <url> [name]        # each lens, panel and theme, as screenshots
node test/interact.mjs                 # keyboard, hover, rail and resume checks
node test/extras.mjs                   # narrow window, lightbox and copying
```

Never load `.test-build/` in your own browser: it can open Spine on any page without a click.

| File | What it does |
| --- | --- |
| `src/background.js` | Opens Spine on a tab and streams Claude’s replies |
| `src/shared/prompts.js` | The instructions for Claude and the shapes of its replies |
| `src/content/extract.js` | Finds the article and rebuilds it as clean blocks |
| `src/content/article.js` | Lays out sections and wraps every sentence |
| `src/content/reader.js` | Lenses, panels, shortcuts and saved places |
| `src/content/supercut.js` | What folds, the pills, hovering and bridges |
| `src/content/outline.js` | Section notes, chapters and the outline beside the text |
| `src/content/lists.js` | Regrouped lists and cards |
| `src/content/ai.js` | The 3 requests, applied as they stream, and saving |
| `src/content/notes.js` | Checks Claude’s notes against the article |
| `src/content/styles.css` | Every colour, font and timing |
| `src/chatgpt.js` | Sign in with ChatGPT, and reading on a ChatGPT plan |
| `src/content/onboard.js` | The card that asks who reads, the first time |
| `src/share/reader.js` | What a Spine link’s page adds to the reader: who sent it, a guide and where to get Spine |
| `src/app/main.js` | Spine for iPhone: the library, adding a link and connecting |
| `src/app/shim.js` | What the background worker does, done in the page for Spine for iPhone |
| `native/spine-host.sh` | The connector your browser starts to run Claude Code or Codex, in plain bash |
| `native/SpineHost.cs` | The same connector for Windows, which Windows’ own compiler builds on the reader’s computer |
| `src/local.js` | What Spine asks the connector, and how it reads what Claude Code and Codex print |
| `tools/connect.sh` and `tools/connect.ps1` | The commands that install Claude Code if needed, sign in and add the connector, on a Mac or Linux and on Windows; the build puts them in `docs/` |
| `src/welcome/` and `static/welcome.html` | The page Spine opens once, when it’s installed |
| `docs/` | The website, with the privacy policy, served by GitHub Pages |
| `store/` | The Chrome Web Store listing text, images and the scripts that make them |

## Credits and licences

Spine is under the MIT licence. It adapts code and prompts from Tareq Ismail’s Reading Long Form, also under the MIT licence; see `LICENSE`. Newsreader is by Production Type, under the SIL Open Font License. The icons are from Lucide, under the ISC licence. Readability is by Mozilla, under the Apache License 2.0.
