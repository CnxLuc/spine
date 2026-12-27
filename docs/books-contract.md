# Spine Books Architecture & Interface Contract

This document defines the canonical schemas, sync protocol extensions, AI prompt contracts, JS<->Swift bridge messages, and CLI/MCP interfaces for Spine Books. All subsystems (Sync, Converter/Intake, AI Engine, Web/WebKit Reader, and iPhone Duo Swift App) implement against this single contract.

---

## 1. Core Principle: Chapter = Render & Sentence-Analysis Unit

- A **Book** (`kind: "book"`) is a first-class library item composed of an encrypted **Manifest** blob + immutable encrypted **Chapter** blobs + optional encrypted **BookMap** and per-chapter **ChapterNotes** blobs.
- Each chapter is ~2,000–10,000 words of clean Spine allowlisted HTML blocks (identical to an article's `blocks`), so `buildArticle()`, `Supercut`, `Outline`, `Highlighter`, and `BookTurn` (3D page-turn on iPhone Duo) render one chapter at a time at 60fps.
- Every encrypted blob stays well below the 4 MB `/api/sync` ceiling (`share/lib/sync.js`). Large book images are compressed/downscaled at intake time (cover <= 420px JPEG data URL ~20–60 KB; inline chapter images downscaled <= 1200px or split cleanly so no chapter blob exceeds 2 MB gzipped).
- **Everything syncs from day one**: articles, books, chapters, reading progress, per-chapter lens memory, highlights + margin notes, article AI notes, Book Maps, and per-chapter AI notes.

---

## 2. Canonical Data Schemas

### 2.1 Book Canonical URL
Every book has a stable canonical HTTP(S) URL for `syncURL` compatibility:
- From source URL (e.g., web book): canonicalized source URL.
- From local file / EPUB / PDF / Markdown:
  `https://read-with-spine.vercel.app/books/<slug>-<sha256_16>`
  where `<sha256_16>` hashes `[normalizedTitle, normalizedAuthor, sourceFormat]`.

### 2.2 Book Manifest Blob (`manifest`, 32-hex blob ID)
```json
{
  "v": 1,
  "kind": "book",
  "meta": {
    "url": "https://read-with-spine.vercel.app/books/revenge-of-geography-...",
    "title": "The Revenge of Geography",
    "subtitle": "What the Map Tells Us About Coming Conflicts",
    "byline": "Robert D. Kaplan",
    "siteName": "Book",
    "publisher": "Random House",
    "published": "2012",
    "lang": "en",
    "dir": "ltr",
    "sourceFormat": "epub",
    "bookMode": "nonfiction",
    "cover": "data:image/jpeg;base64,...",
    "description": "Short book description...",
    "words": 112400,
    "chapterCount": 15
  },
  "chapters": [
    {
      "id": "ch-001",
      "index": 0,
      "title": "Chapter 1: Frontiers",
      "part": "Part I: Visionaries",
      "matter": "body",
      "words": 6840,
      "body": "<32-hex-blob-id>",
      "fingerprint": "<short-fingerprint>"
    }
  ]
}
```
- `sourceFormat`: `"epub" | "pdf" | "web" | "markdown"`
- `bookMode`: `"nonfiction" | "fiction"` (auto-detected heuristically at conversion, refinable by BookMap or user override)
- `matter`: `"front" | "body" | "back"` (part divider pages become `part` metadata on following chapters, never empty chapters; standalone footnote XHTML files are resolved into chapter `footnotes` maps, never junk chapters)

### 2.3 Book Chapter Blob (`chapters[i].body`, 32-hex blob ID)
```json
{
  "v": 1,
  "bookUrl": "https://read-with-spine.vercel.app/books/...",
  "chapterId": "ch-001",
  "index": 0,
  "title": "Chapter 1: Frontiers",
  "part": "Part I: Visionaries",
  "matter": "body",
  "words": 6840,
  "blocks": ["<h2>...</h2>", "<p>...</p>"],
  "footnotes": {
    "fn-1": { "label": "1", "text": "Full resolved footnote text..." }
  }
}
```
- `blocks` uses the exact same `share/lib/clean-policy.js` allowlist as articles.
- Footnote links inside `blocks` use `<sup class="fn"><a href="#fn-1" class="jump" data-jump="fn-1">1</a></sup>` so tapping resolves directly against `footnotes["fn-1"]` into `FootnoteSheet`.

### 2.4 Highlights & Margin Notes (`marks`)
Backwards-compatible with existing article `marks`:
```json
{
  "<markId>": {
    "color": "yellow",
    "parts": [{ "n": 12, "frag": 0, "start": 0, "end": 42, "hash": "..." }],
    "note": "Optional user margin note text",
    "chapter": "ch-001",
    "quote": "Optional plain-text copy of the highlighted text",
    "at": 1734500000000,
    "removed": false
  }
}
```
- `chapter` is omitted on article highlights and required (`string`) on book highlights.
- `note` is optional (`string`, trimmed, max 4000 chars); `quote` is optional (`string`, max 1000 chars).
- `quote` is stored on every new article and book highlight. It holds the text the `parts` cover, with a blank line between paragraphs. It leaves out folded text and footnote markers.
- An older article highlight has no `quote` until a reader opens the article and every part still matches its `hash`. Filling it in is not an edit, so `at` stays the same. If any part no longer matches, `quote` stays absent. The iPhone reader saves the ones it fills in with the next highlight edit.
- When marks merge, the winning edit keeps a `quote` that either side has for the same `parts`.
- Editing a highlight's color or `note` bumps `at` and merges cleanly with last-write-wins per `markId`.

### 2.5 Sync Index (`sync/v1/<id>/index`) — Backwards-Compatible v1 Extension
`index` keeps `{ v: 1, items: { [url]: entry } }` so existing libraries upgrade seamlessly without re-pairing!

The index moves to `v: 2` before it holds anything a v1 writer would discard: books, AI notes, margin notes or chapter marks. A `quote` on an article mark does not move it. A v1 writer keeps the quote unless it recolours that highlight, and the quote can be filled in again.

**Article entry** (`!entry.kind || entry.kind === "article"`):
```json
{
  "added": 1734500000000,
  "body": "<32-hex>",
  "preview": false,
  "marks": {},
  "position": { "n": 14, "letter": 0, "ratio": 0.22, "at": 1734500000000 },
  "notes": { "blob": "<32-hex>", "fingerprint": "...", "at": 1734500000000 }
}
```
- `notes` is optional (`null` or omitted when none). When present, the latest `at` wins and downloads/uploads the encrypted notes blob!

**Book entry** (`entry.kind === "book"`):
```json
{
  "kind": "book",
  "added": 1734500000000,
  "manifest": "<32-hex>",
  "marks": {},
  "position": {
    "chapter": "ch-003",
    "chapterIndex": 2,
    "n": 42,
    "letter": 0,
    "ratio": 0.35,
    "bookRatio": 0.24,
    "at": 1734500000000
  },
  "chapterProgress": {
    "ch-001": { "ratio": 0.99, "finished": true, "lens": "read", "at": 1734500000000 },
    "ch-002": { "ratio": 0.99, "finished": true, "lens": "supercut", "at": 1734500000000 }
  },
  "bookMode": { "value": "nonfiction", "at": 1734500000000 },
  "bookMap": { "blob": "<32-hex>", "v": 1, "at": 1734500000000 },
  "chapterNotes": {
    "ch-001": { "blob": "<32-hex>", "fingerprint": "...", "at": 1734500000000 }
  }
}
```
- `chapterProgress` merges per `chapterId` by latest `at`.
- `chapterNotes` merges per `chapterId` by latest `at`.
- `bookMap` merges by latest `at`.
- `bookMode` merges by latest `at`.
- `position` merges by latest `at` (same as articles).
- On book deletion or manifest replacement, retire old manifest, chapter, bookMap, and chapterNotes blobs ONLY after index commit succeeds.

---

## 3. Deep Book Map & Book AI Schemas

All prompts live in `src/shared/prompts.js` (and compile into `ios/Spine/Web/prompts.json` via `ios/web/build.mjs`).

### 3.1 New Request Kinds
1. **`book-digest`** (Stage A — per-chapter deep digest, runs with rolling context of book thesis/TOC + prior chapter summaries):
   Schema:
   ```json
   {
     "chapterId": "ch-001",
     "summary": "3-5 sentences in the author's register explaining what this chapter argues, its mechanism/evidence, and how it advances the book.",
     "role": "thesis | framework | evidence | case-study | history | counterargument | application | synthesis | narrative | front-matter | back-matter",
     "recommendedLens": "read | supercut | outline",
     "recommendedWhy": "One crisp line explaining why this lens fits this chapter.",
     "keyClaims": ["Concrete, falsifiable claim 1", "Claim 2"],
     "keyTerms": [{ "term": "Heartland", "definition": "Mackinder's geopolitical pivot..." }],
     "callbacks": [{ "chapterId": "ch-000", "note": "Applies the geographic determinism framed in the intro" }]
   }
   ```
   *(Batched: `book-digest` can accept 1–3 chapters per call or 1 chapter per call; schema returns `{ digests: [...] }` so batching and single-chapter runs share one exact schema!)*

2. **`book-map`** (Stage B — deep whole-book architectural synthesis over all chapter digests, high reasoning effort):
   Schema:
   ```json
   {
     "bookMode": "nonfiction | fiction",
     "thesis": "2-4 sentences capturing the book's central argument and why it matters.",
     "arc": "1-2 editorial paragraphs tracing how the book's argument/narrative builds across its parts and chapters.",
     "readingPaths": {
       "fastPath": {
         "minutes": 45,
         "chapters": ["ch-001", "ch-004", "ch-011"],
         "note": "If you have ~45 minutes: read Ch. 1 and Ch. 11 in full, Supercut Ch. 4, and take the rest as Outline."
       },
       "deepPath": {
         "minutes": 240,
         "note": "How to read deeply, noting which chapters reward full prose vs. Supercut."
       }
     },
     "coreConcepts": [
       {
         "name": "Geographic Determinism vs. Agency",
         "summary": "How physical constraints bound state choices without erasing leadership.",
         "chapters": ["ch-001", "ch-003", "ch-008"]
       }
     ],
     "tensionsAndLimits": [
       "Assumes maritime trade chokepoints stay static despite Arctic routes and air/cyber shifts."
     ],
     "parts": [
       {
         "title": "Part I: Visionaries",
         "summary": "Introduces Mackinder, Spykman, and Braudel's geographic lenses.",
         "chapters": ["ch-001", "ch-002", "ch-003"]
       }
     ]
   }
   ```
   Persisted `bookMap` blob wraps `{ v: 1, model, createdAt, synthesis, chapters: { [chapterId]: digest } }`.

3. **`notes` (Enhanced for Book Chapters)**:
   Existing `notes` prompt & schema stay 100% compatible! `notesInput(article)` accepts optional `article.bookContext`:
   ```json
   {
     "bookTitle": "...",
     "bookByline": "...",
     "bookMode": "nonfiction",
     "bookThesis": "...",
     "chapterIndex": 3,
     "chapterCount": 15,
     "chapterTitle": "...",
     "priorSummaries": [{ "title": "Ch. 1...", "summary": "..." }],
     "keyTerms": [{ "term": "...", "definition": "..." }]
   }
   ```
   When present, `notesInput` prepends a compact `Book context` block so sentence selection and section summaries respect callbacks, defined terms, and avoid keeping redundant recaps!

4. **`book-recap`** (Stage D — strictly spoiler-bounded `"Where Was I?"` catch-up):
   Input contains ONLY chapters `< currentChapterIndex` (their summaries) + text of the current chapter strictly up to `currentSentenceN` (never text after `sN`!).
   Schema:
   ```json
   {
     "headline": "Short re-entry line",
     "recap": "3-5 sentences catching the reader up to their exact stopping point without spoiling anything ahead.",
     "lastThread": "1 sentence naming the exact idea/scene right where they paused.",
     "entities": [{ "name": "Halford Mackinder", "note": "Introduced in Ch. 2 as the theorist of the Eurasian Heartland." }]
   }
   ```

---

## 4. JS <-> Swift Bridge Extensions (`ios/web/reader.js` <-> `ReaderController.swift`)

### Commands (`Swift -> JS` via `window.spine.command(name, args)`)
- `open`: Existing args PLUS optional `book`:
  ```json
  {
    "bookID": "...",
    "bookTitle": "...",
    "bookByline": "...",
    "bookMode": "nonfiction",
    "chapterId": "ch-003",
    "chapterIndex": 2,
    "chapterCount": 15,
    "chapterTitle": "Chapter 3: ...",
    "part": "Part I: ...",
    "footnotes": { "fn-1": { "label": "1", "text": "..." } },
    "bookContext": { ... },
    "prevChapter": { "id": "ch-002", "title": "...", "words": 5200 },
    "nextChapter": { "id": "ch-004", "title": "...", "words": 6100, "summary": "...", "role": "case-study", "recommendedLens": "supercut" },
    "startAtEnd": false
  }
  ```
- `jumpSentence`: `{ n: 42, highlight: true }` (used by Highlights drawer & Cross-Chapter Search!)
- `updateBookContext`: `{ bookContext, nextChapter, bookMode }` (when BookMap finishes streaming while reading!)
- `export`: supports `kind: "supercut" | "outline" | "article"` (Swift assembles full book Obsidian export from manifest + bookMap + chapter notes + highlights/margin notes).

### Events (`JS -> Swift` via `window.webkit.messageHandlers.spine.postMessage`)
- `chapterBoundary`: `{ direction: "next" | "prev", trigger: "turn" | "card" }` (when user turns past the last spread / before spread 0 in Book Spread, or taps the Chapter Transition Card!)
- `highlights`: `{ articleID, chapterId?, items }` where each highlight item may include `note` and `quote`.
- `notes`: `{ notes, chapterId?, supercut, outline }` (so Swift saves per-chapter notes and schedules sync!).
- `position`: `{ chapterId?, n, letter, ratio, moved }` (Swift updates both chapter progress and weighted book progress!).
- `footnote`: resolves from `book.footnotes[anchor]` directly if not present in the chapter DOM!
- `setting`: `{ name: "lens", value, chapterId? }` (Swift remembers lens per chapter for books!).

---

## 5. Native Conversion & Intake CLI / MCP Contract

- **Universal Converter Module (`share/lib/book-convert.js`)**:
  - `convertToBook(input, options)` detects and converts:
    1. **EPUB** (`.epub` file path or `Buffer` -> pure Node ZIP/XML parser, resolves cross-file footnotes, groups Part dividers, extracts & optimizes cover + chapter images, cleans via `clean-policy.js`).
    2. **PDF** (`.pdf` file path, `Buffer` or HTTP(S) link -> `pdftohtml -xml` / `pdftotext` layout engine: strips running headers/footers/page numbers, repairs hyphenated line breaks, reconstructs paragraphs & headings by font scale, splits into chapters via PDF outline or top headings, merges headings repeated on every page, keeps web links, fills title/author/date from `pdfinfo` and the cover page). A link stays the book's `meta.url`. Downloads stop at 50 MB and refuse private addresses.
    3. **Web Book / Multi-URL Series** (array of URLs -> fetches & extracts each page into a chapter of one Book).
    4. **Markdown Book** (single long `.md` split on `# ` / `## ` or directory of ordered `.md` files).
- **CLI (`tools/spine-intake.mjs` & `tools/spine-book.mjs`)**:
  - `tools/spine-intake.mjs import <file-or-dir-or-urls...> [--title ...] [--byline ...] [--map] [--overwrite]`
  - `tools/spine-book.mjs inspect <file>` (dry-run report: chapters, words, footnotes, parts, largest blob size)
  - `tools/spine-book.mjs convert <file> --out <dir>` (outputs manifest + chapters JSON)
  - `tools/spine-book.mjs import <file> [--map] [--engine claude-code|codex|chatgpt|api]` (converts, optionally runs Deep Book Map, encrypts & uploads to synced library!)
  - `tools/spine-book.mjs map <book-url> [--engine ...]` (runs or refreshes Deep Book Map for an already-synced book and syncs it!)
- **MCP Tools (`mcp/spine-mcp.mjs`, `share/lib/intake.js`, `share/api/mcp.js`)**:
  - `spine_list`: returns both articles and books (with `kind`, `chapterCount`, `hasBookMap`, `progress`)
  - `spine_add_book`: accepts structured chapters (`[{ title, part?, matter?, markdown | blocks, footnotes? }]`) + book metadata (+ optional `bookMap`), chunks & uploads encrypted manifest + chapter blobs!
  - `spine_import_file` (local stdio MCP only): converts a local `.epub`, `.pdf`, or `.md` path directly into Spine (PDFs import as articles by default unless ≥ 50 pages or ≥ 15,000 words, or `as: "book"`).
  - `spine_import_url` (local stdio MCP only): downloads a public PDF link and syncs it as an article by default (or a book at ≥ 50 pages / ≥ 15,000 words, or `as: "book"`). Web pages are refused; save those with `spine_add`.
  - `spine_get_book`: fetches manifest, BookMap, progress, highlights/margin notes, and optionally a specific chapter's text!

---

## 6. File Ownership Boundaries (Wave 1 & Wave 2)

- **Worker 1 (`book-sync-core`)**: `share/lib/book-schema.js`, `src/shared/library-sync.js`, `src/browser-sync.js`, `share/lib/sync.js`, `test/book-sync.test.mjs`
- **Worker 2 (`book-converter-intake`)**: `share/lib/epub-parser.js`, `share/lib/pdf-converter.js`, `share/lib/web-book.js`, `share/lib/book-convert.js`, `share/lib/intake.js`, `mcp/spine-mcp.mjs`, `share/api/mcp.js`, `tools/spine-intake.mjs`, `tools/spine-book.mjs`, `test/book-convert.test.mjs`
- **Worker 3 (`book-ai-engine`)**: `src/shared/prompts.js`, `src/shared/book-analysis.js`, `src/content/notes.js`, `src/content/exporter.js`, `src/background.js`, `src/chatgpt.js`, `src/local.js`, `test/book-ai.test.mjs`
- **Worker 4 (`book-reader-web`)**: `ios/web/reader.js`, `ios/web/analysis.js`, `ios/web/book-turn.js`, `ios/web/mobile.css`, `ios/web/sync.js`, `ios/web/build.mjs`, `ios/web/test/duo-books.mjs`, `src/content/highlights.js`, `src/content/styles.css`, `src/app/main.js`, `src/app/storage.js`, `src/app/app.css`
- **Wave 2 Worker 5 (`ios-book-model-import`)**: `ios/Spine/Model/*`, `ios/Spine/Engine/BookImporter.swift`, `ios/Spine/Engine/BookMapRunner.swift`, `ios/Spine/ChatGPT/ChatGPTClient.swift`, `ios/Shared/Inbox.swift`, `ios/ShareExtension/*`, `ios/project.yml`, `ios/SpineTests/BookModelTests.swift`
- **Wave 2 Worker 6 (`ios-duo-book-ui`)**: `ios/Spine/Library/*`, `ios/Spine/Reader/*`, `ios/Spine/App/SpineApp.swift`, `ios/Spine/App/Shortcuts.swift`, `ios/SpineTests/DuoLayoutTests.swift`
