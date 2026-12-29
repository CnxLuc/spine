# Spine on TestFlight

Your friends will install Spine from a TestFlight public link and read on their own ChatGPT Plus or Pro plan. A GitHub workflow builds Spine, uploads it and sets up TestFlight. Before it can, you need to do the steps below, once, after Apple approves your membership.

## Part 1: what you do by hand, once

1. Accept Apple's agreements. Sign in to your [Apple Developer account](https://developer.apple.com/account) and to [App Store Connect](https://appstoreconnect.apple.com), and accept each agreement they show. Spine is free, so you do not need the Paid Apps agreement or tax and banking details.
2. Register Spine's App Group. In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list), select + then App Groups, and register `group.com.cnxluc.spine` with the description Spine.
3. Register Spine's 2 bundle IDs. Select + again, then App IDs, then App. Register `com.cnxluc.spine` with the description Spine, and tick App Groups and Associated Domains. Open it, select Configure next to App Groups, choose `group.com.cnxluc.spine` and save. Do the same for `com.cnxluc.spine.share`, with the description Spine Share and App Groups only. If Apple says an identifier is not available, stop and tell the agent: the free team you used before may still hold it.
4. Nothing to do for your iPhone. Xcode needs one registered device to sign Spine, even for TestFlight, and the agent registers the iPhone paired with your Mac with `node ios/tools/asc.mjs device`.
5. Create the app record. In App Store Connect, open Apps, then select + and New App. Choose iOS, the name Spine, English (UK), the bundle ID `com.cnxluc.spine`, the SKU `spine-ios` and Full Access. If the name is taken, try these in order: Read with Spine, Spine: Long Reads, Spine – Read Long Writing. The name under the icon on the iPhone stays Spine.
6. Create an API key. In App Store Connect, open Users and Access, then Integrations, then Team Keys. If it asks you to request access first, accept its terms. Select +, name the key Spine and give it the Admin role. Download the .p8 file straight away, because Apple lets you download it only once.
7. Give the agent:
   - the .p8 file
   - the key ID, and the issuer ID shown above the list of keys
   - your team ID, under Membership details in your Apple Developer account
   - the name, email and phone number of the person Apple's reviewers can contact, whose email also gets testers' feedback

The agent stores these as GitHub secrets, never in the repository. It also makes an Apple Distribution certificate, keeps its key in `~/.appstoreconnect/distribution` on your Mac, and stores it as the secrets `DIST_CERT_P12` and `DIST_CERT_PASSWORD`. Xcode's own cloud signing can't be used: it writes the é in your team's name, Luc Chéneaux de Leyritz, in a form App Store Connect refuses. Then it runs the TestFlight job. The job uploads Spine, fills in TestFlight and sends the first build to Beta App Review. Once Apple approves the build, the agent makes sure the public link is on and gives it to you to share. To get every build straight away, without review, add yourself to the Spine team group in TestFlight.

Friends need an iPhone or iPad with iOS 26 or iPadOS 26 or later and Apple's TestFlight app. Each build works for 90 days.

## Part 2: what reviewers and testers read

The TestFlight job fills in these fields from this file. To change what they say, edit the sections below. To fill them in by hand instead, paste each section into the TestFlight field of the same name.

The other fields:

- Feedback Email: the contact's email from step 7
- Privacy Policy URL: https://cnxluc.github.io/spine/privacy.html
- Sign-in required: no
- Contact Information: the contact from step 7

### Beta App Description

Spine is a calm reader for long articles. Share an article to Spine from Safari or any other app, or paste its link. Spine opens it as a quiet page with 4 lenses. Read shows the whole text. Skim keeps the key sentences in view and fades the rest. Supercut keeps only the key sentences. Outline gives a short note for each section.

Skim, Supercut and Outline need notes that ChatGPT writes once for each article, on your own ChatGPT Plus or Pro plan. Sign in with ChatGPT in Spine to get them. The sample essay in your library already has its notes, so you can try every lens without signing in.

### What to Test

Connect Claude to Spine, then ask it about the page you’re reading, even with your phone locked. Open Settings, tap Turn on sync, then See the setup guide under Assistant (MCP).

Tap the chat button beside the lens bar, at the bottom right, and ask the article or book a question. To ask about one passage, select it and tap Ask, or choose a colour to highlight it. Tap a highlight to change it, ask about it, or remove it. You can also paste or share a PDF link: it opens as an article, or as a book when it is very long. If you subscribe to a publication such as the Financial Times, open Settings → Site sign-ins (or tap Sign in to read on a subscriber article) to sign in once inside Spine; links you share from its app then open in full. Friend gift links (such as FT on.ft.com or gift share links) also open in full without signing in. If you use the browser extension, pair it under Settings → Library sync, then check that your article, highlights and reading position follow you between devices.

Tap Share in an article to send it as a Spine link. Whoever opens it reads the article with its notes in their browser, without Spine or an account. If someone sends you one, tap it: the article opens in Spine, ready in every lens. To delete a link, choose Stop sharing in the article’s … menu.

Open the sample essay and try each lens in the lens bar. On iPad in landscape or unfolded iPhone Duo, read as a two-page book spread or continuous scroll, open Contents or Reading notes beside the page, and rotate or resize to check that your place stays put. Then share a long article to Spine from Safari or another app and read it. Reading times adapt to your own reading speed as you read, and you can see it or reset it in Settings → Reading. If you have ChatGPT Plus or Pro, sign in with ChatGPT and open a new article to see its notes arrive. Tell us what feels slow, confusing or broken: take a screenshot in Spine, then choose Share Beta Feedback.

### Review Notes

Spine is a reader for long articles. People share an article to Spine from Safari or another app, or paste a link. Spine shows it as a calm page with 4 lenses: Read, Skim, Supercut and Outline.

You do not need to sign in to review Spine. Open the sample essay in the library, 'Self-Reliance' by Ralph Waldo Emerson, and switch between the 4 lenses in the lens bar. Its notes come with the app, so every lens works without an account. Any public article you add opens in Read.

For other articles, Skim, Supercut and Outline use notes that ChatGPT writes. Spine gets them on the person's own ChatGPT Plus or Pro plan, through OpenAI's Sign in with ChatGPT. We cannot give you a demo login. OpenAI's terms forbid sharing ChatGPT accounts, and signing in to ours needs a code sent to our email.

What Spine sends to OpenAI, and when: nothing until the person signs in with ChatGPT. After that, when they first open an article, Spine sends its text, title and byline to OpenAI, under their own account, to write its notes. For a book, it sends a chapter when they ask ChatGPT to read or recap it or have allowed book mapping, and excerpts to map the book. Reader chat (for an article or book) asks first, then sends their question, any passage they selected, the conversation so far, the piece's title, contents or book map, their highlights and notes in it, and passages from it. It sends nothing else. The iPhone keeps the notes and the chats, so reading the article again sends nothing. Settings has a switch to stop sending articles, and a button to sign out of ChatGPT.

Spine has no account of its own. You can highlight without signing in. Optional Site sign-ins let subscribers sign in to their own news or publication accounts inside a standard on-device WKWebView (with per-site and sign-out-all controls in Settings); Spine never reads or stores passwords, never bypasses paywalls, and never syncs website cookies. Optional library sync needs no account: Turn on sync in Settings starts a library, after Apple’s App Attest confirms to the server that Spine is asking, or people paste a private pairing code from another device. Paired devices encrypt articles, notes, highlights, reading progress and reading speed before uploading them to Spine’s server. Sign-ins stay out of sync. Share puts one article and its notes on a web page at read-with-spine.vercel.app, for the person to send to someone they choose. It needs no account: Apple’s App Attest confirms to the server that Spine is asking, and a device can share 100 times a day. The page is not listed anywhere, credits and links to the original, and Stop sharing deletes it. A link like that opens in Spine without an account. People can connect an assistant of their own, such as Claude, by signing it in with their pairing code. It can then read their synced library and the page open in Spine, until they turn off Share open screen or remove the connection. The ChatGPT sign-in stays in the iPhone's Keychain. During sign-in only, Spine listens on 127.0.0.1 for OpenAI's redirect, which is why it allows local networking. It allows plain HTTP in web content so it can open articles from sites without HTTPS.

The source is public at https://github.com/CnxLuc/spine.
