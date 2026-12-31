# Lamp Bible for macOS

A native macOS Bible study application and module-authoring environment.

This repository intentionally contains Mac-specific application lifecycle and UI. Shared module formats, databases, search, sync, and domain behavior belong in the sibling [`lamp-bible-core`](../lamp-bible-core) Swift package.

## Feature-complete macOS application

- Native multiwindow SwiftUI shell
- Sidebar-based library navigation
- Module Studio in the Import or Create Content window, with a menu command
- JSON file importer and drag-and-drop target
- Module type detection, summary statistics, and validation provided by `LampModuleKit`
- Native `.lamp` compilation for translations, dictionaries, commentaries, reading plans, writings, quizzes, notes, and highlights
- Save-panel export with integrity verification, checksums, and Finder reveal
- Persistent module-native library with integrity-checked `.lamp` installation
- Translation reader with native book/chapter menus and keyboard navigation
- Long-form book reader with hierarchical contents, search, rich annotations and footnotes, covers, image/audio media, bookmarks, and synced reading position and typography; a book's links to a commentary's notes, and its citations naming one, open the reader at the passage and the commentary pane at the note
- Rich translation rendering for red-letter text, supplied-word italics, divine names, variants, headings set by their kind (section, division, a psalm's title, an acrostic letter, a speaker, an editors' note) in the book name's grey, and poetry drawn by its lines: each line at its own indent, a wrapped line a step further in, a stanza set apart, and a translator's note at a line's start at the end of the line before; in Continuous Paragraph Flow a verse's prose lead-in carries on the paragraph before it, and a closing flush line carries on into the prose after
- Full-text scripture search across all translations or a selected translation
- Search-result deep links with exact verse scrolling and focus treatment; a commentary's front matter is searched too, and a hit opens its section in the commentary pane, as a note's hit opens its note; `lampbible://commentary` links open the reader at the note's passage and the pane at the note
- Native trailing study inspector with verse-aware commentary (beside a translation numbered otherwise than English, the English chapters its chapter covers, synced verse by verse across the two numberings), translation notes, lexical metadata, and dictionary lookup; a 2.3 commentary's front matter (introductions, outlines, key themes) opens in the commentary pane from a line above the chapter's commentary, with its contents, previous and next, and Back to the chapter; links in a commentary open its notes, blocks and front matter in the pane, a note outside the reader's chapter on its own page with Back and Open in Reader
- Native personal-note editor with per-verse save, clear, and reader badges
- Span-compatible verse highlights with the shared iOS color palette, reader context menus, and inline rendering
- Notes and translation-matched highlights from modules in the reader
- Personal study export to canonical JSON or installable `.lamp` notes/highlight modules
- Editable study-data import from canonical JSON or `.lamp`, with newer-note wins and exact-span highlight deduplication
- Dictionary search by word, lemma, transliteration, or Strong's key across installed modules
- Choose a 3.1 dictionary in the Dictionary pane with the search field empty to browse its articles by division. Follow links to entries or blocks and use Back to retrace them. Search and the command palette also find words in articles.
- Dictionary articles show pictures in the study pane and Search. Click a picture to enlarge it. Captions remain visible when files are missing. A shared dictionary `.lamp` carries references only. Place the first copies in the library’s `Media/Dictionaries/<module ID>/` folder for automatic sync.
- The bundled UBS handbooks (Animals, Plants and Trees, and Human-made Things in the Bible) come as text. A line at the head of their articles offers each one's pictures as a download, with its size; the dictionary with its pictures is then installed in place of the bundled text.
- With Default Dictionaries selected, a typed word searches entries in the default lexicons and articles in every visible dictionary. If neither language has a default, entries come from all visible dictionaries. Strong's keys search entries alone.
- One-click Strong's links from translation annotations into installed dictionaries
- A translation's notes and cross-references marked in the text, a note by its number and a cross-reference by its letter or †; each opens under its verse, a note in its own styles (italic, bold, small capitals, its passages and links) as the Verse inspector shows it too, a cross-reference with its passages to preview in its own translation; Appearance ▸ Cross-Reference Markers hides the cross-references' marks
- Native Today and Reading Plans screens with date navigation, plan selection, and reader deep links
- Searchable writing library with scripture deep links
- Day- and age-specific quizzes with answer reveal and reader deep links
- The same read-only bundled translations, lexicons, commentaries, plans, and quiz module as the iOS app
- Year-scoped reading completion persisted outside portable modules
- Restored reading location, selectable scripture text, and reader typography settings
- Reader tabs restored on relaunch, including tab order, translations, chapters, focused verses, and the selected tab
- Module management with Finder access and safe removal
- Module export from the Export sheet: My Notes, My Writing, personal highlights, editable modules and user-installed modules as `.lamp` (books, writings and notes as Markdown too), and a book or commentary with its media files (pictures and recordings) inside the `.lamp`, offered with their count and size and with what won't be included. Writings that show pictures or recordings go out as a folder, their Markdown beside those files
- A question before a chosen file replaces a different module already installed
- One-click installation of a successful Module Studio build
- Persistent reader navigation history and unified all-module search history
- Read Aloud with system voices, adjustable rate, pause/resume, and verse follow-along
- Exact text-range highlights with styles, named sets, and reusable themes
- Verse-range Markdown notes, whose existing footnotes can be edited
- Writing editor with find and replace in both the visual and Markdown editors, images, audio attachment/recording/playback, presentation, import, export, and sharing
- Native Slide Studio with semantic layouts, speaker notes, linked writing decks, `.lampdeck` import/export, validation, autosave, and indexed full-screen presentation
- Bonjour presentation discovery with QR-first, challenge-bound encrypted pairing and synchronized iPhone/iPad controls for current/next slide, notes, timing, navigation, and blackout
- A bundled agent skill that turns writing workspaces into validated Slide Studio decks without writable module access
- Native writing agent chat with resumable Codex, Claude Code, OpenCode and Google Antigravity sessions (Antigravity in Chat only, through its documented `agy acp` server), browser sign-in, Allow, Always Allow, or Deny for Claude Code tool calls that need permission, and a terminal-mode toggle; each message, in Chat or Terminal, is sent with the file open in the editor and any text selected in it
- Resizable reader chat sidebar using the same provider accounts and chat UI, with read-only module research, per-message context (the chapter, the marked verse, any selected text, and notes from My Notes and your highlights in the chapter), and separate saved conversations for each reader window
- Actual-word-count reading estimates, daily notifications, and external Bible app links
- Default and visibility preferences for translations, dictionaries, and commentaries
- Finder document opening and `lampbible://` deep links
- Portable iCloud Drive/folder and WebDAV sync for modules, settings, notes, highlights/themes, writings, media, and user-authored writing workspace files
- A menu-bar Today surface as the native Mac equivalent of the iOS widget

Personal study data can be imported and exported as canonical JSON or `.lamp` files. One writing exports with its pictures and recordings as the phone's shared-writing `.lamp`, and opening such a file adds a new writing to My Writing. Module Studio builds and installs all nine module kinds.

On the **Modules** page, you can create, rename and delete notes and writing
modules. In the Notes tool, use **Write in** to choose My Notes or a notes
module. In Writing, choose **New Writing in** followed by the module’s name.

During sync, Lamp automatically makes installed notes and writing modules
editable and lists them under **Made editable** on the Modules page.
A module stays read-only if its file says so or Lamp can’t keep its entries
separate, for example when another module holds the same writing.
The module’s card explains why.

Deleting an editable module removes it and its contents from every synced device.
Open notes and writings in it close and are deleted too. If you delete the
module on another device while you’re editing here, Lamp saves your unsaved
text in My Notes or My Writing.

The detailed iOS-to-macOS capability matrix is in [Documentation/FeatureParity.md](Documentation/FeatureParity.md).

The Mac app ships as a notarized direct download with Sparkle auto-updates. The release process — signing, notarization, update signing, third-party notices and the website feed — is in [Documentation/Releasing.md](Documentation/Releasing.md).

## Development

The package uses a local sibling dependency while both repositories are evolving, so check the repositories out side by side:

```text
<parent folder>/
├── lamp-bible-core/      shared Swift package (local path dependency)
├── lamp-bible-ios/       the iPhone and iPad app
├── lamp-bible-macos/     this repository
└── lamp-bible-modules/   module sources and the bundled database (private)
```

Build and test from the command line:

```sh
swift build
swift test
```

Open `Lamp Bible.xcodeproj` in Xcode, choose the **Lamp Bible** scheme and **My Mac**, then press `⌘R`. The Xcode target builds a real macOS application bundle using `com.neus.Lamp-Bible.macOS`; `Package.swift` remains available for library-focused command-line builds and tests.

The Xcode target copies `../lamp-bible-modules/modules_db/bundled_modules.db.zlib` into the application bundle. Keep the sibling repositories in the layout above and rebuild that canonical archive from `lamp-bible-modules` when bundled content changes; both Apple apps consume the same artifact.

**`lamp-bible-modules` is a private repository.** Without access to it, the archive is missing and Xcode cannot copy it. Remove `bundled_modules.db.zlib` from the app target's Copy Bundle Resources phase to build anyway; the app then starts with no bundled content, and modules can be added by installing `.lamp` files or importing a Bible you own. `swift build` and `swift test` don't need it.

Open a writing with `⌘O`, install a translation with File → Install Module…, import editable study data with `⌥⌘O`, navigate chapters with `⌥⌘←` and `⌥⌘→`, and toggle study tools with `⇧⌘I`. Clicking a verse number focuses the inspector; right-clicking a verse exposes highlight and personal-note actions.

Open Reader Chat with the speech-bubble toolbar button (`⇧⌘J`). Ask about the displayed chapter or name any other passage. Each message includes the reader’s current chapter and translation, the verse marked in the reader, any text selected in it, and notes from My Notes and your highlights in the chapter; the line under the chapter in the sidebar says what the next message will carry. Chat can query installed modules through read-only tools. Queries can also include editable modules when you allow access to personal study content. AI & Agents settings control whether module queries and personal study content are available, and with personal study content off, your notes and highlights are not sent. Reader conversations are saved separately from Writing. The sidebar stays open while another section is shown, and a reply still arriving carries on when the sidebar is closed or the reader left.
