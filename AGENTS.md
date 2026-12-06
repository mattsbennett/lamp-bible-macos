# Working in lamp-bible-macos

The Mac app. It builds against `../lamp-bible-core` on disk, and most of what
it shows comes from there. Read [core's AGENTS.md](../lamp-bible-core/AGENTS.md)
first: its rules on shared checkouts, the build lock, making a change, decision
records and the glossary apply here unchanged. This file adds what is
particular to the Mac. [README.md](README.md) and
[Documentation/ProductArchitecture.md](Documentation/ProductArchitecture.md)
describe the app.

## How the Mac relates to core

- `Package.swift` depends on `../lamp-bible-core` by path, so whatever is
  checked out there is what builds. Rebase and test core first, then the Mac:
  a conflict-free Mac rebase can still fail to compile when a peer's Mac code
  needs core commits your core checkout doesn't have yet.
- Logic the phone needs too belongs in core, not here: module search, book
  media, the Strong's analysis, link placement, the personal files. The Mac
  draws what core works out.
- Core's test suite reads some Mac source files (`platformSources` in core's
  `Verification/coverage.json`). A Lean rule named in a comment there is
  checked by core's `swift test`, so renaming the rule fails in core while the
  Mac looks green. Cite a rule only where the citation earns its keep.
- A bug reported here may live in `../lamp-bible-ios`. Fetch it before you
  grep it, and grep for the type, not a field.

## Building

- The app builds two ways. SwiftPM finds sources by globbing `Sources/`. The
  Xcode project lists every file by hand, and it is what ships. A new source
  file goes into `Lamp Bible.xcodeproj/project.pbxproj` in four places:
  `PBXFileReference`, `PBXBuildFile`, its group's `children` and the target's
  `Sources` phase. The `lamp-mcp` target has a `Sources` phase of its own.
  `XcodeProjectSourcesTests` fails on drift. Test files are never in the
  project.
- In the `lamp-mcp` target, `LampBibleMacSupport` isn't a module: guard only
  the import, with `#if canImport(LampBibleMacSupport)`.
  `everySourceGuardsItsSupportImport` enforces it.
- Run builds and tests through `~/.claude/bin/anybuild`, which takes whichever
  build lock is free, minitail's first:
  `anybuild --name <session> --root <worktree set> --repo lamp-bible-macos -- swift test`.
  Add `--here` for a Release to install, a simulator build or a timing.
- Checks are Debug, Apple silicon only:

  ```
  xcodebuild -project "Lamp Bible.xcodeproj" -scheme "Lamp Bible" \
    -configuration Debug -destination 'platform=macOS,arch=arm64' \
    ONLY_ACTIVE_ARCH=YES -derivedDataPath <scratch>/dd build
  ```

  Pass `-derivedDataPath` (the default location is read-only in an agent's
  sandbox), keep one per session and configuration, and reuse it.
- The Xcode build copies the bundled modules from `../lamp-bible-modules`. A
  worktree set needs a link to it beside the other two repos.
- Release universal (`-configuration Release -destination
  "generic/platform=macOS"`) is only for an install or a timing. Without the
  destination it builds arm64 alone.
- `swift test` runs the suites. Core's `Scripts/lampcheck --only macos` picks
  the suites a commit reaches; run the full suite before pushing.
- See-through video encodes are off in tests unless `LAMP_SEE_THROUGH_VIDEO=1`.

## Traps

- `xcodebuild … | tail` returns tail's status. A failed build reads as a
  success, and the old product stays in place.
- A `swift test` whose output pipe closes dies with "unexpected signal code
  13" and "Some test targets reported failures". That isn't a test failure.
  Send output to a file with `< /dev/null`, and check every `Test run with`
  line in it.
- `codex exec` also reads stdin, and hangs in the background without
  `< /dev/null`.
- In the Mac tests GRDB's `SQL` is string-interpolatable: an untyped closure
  building strings can become `[SQL]` and compile silently. Give fixture
  closures an explicit `-> String`, and check that a fixture decoded whole.

## Never touch the owner's things

- Tests never touch the real Application Support, library, Keychain or NAS.
  Many APIs default to the real `~/Library/Application Support`; pass the
  test's own location, or nil (as `LibraryModel`'s
  `agentApplicationSupportURL`).
- Test and probe windows stay off-screen and muted. The owner uses this Mac
  while agents work. Where something can only be judged on screen, ask them to
  look.
- To run the app for a check, use a copy:
  - give the copy its own bundle ID and re-sign it ad hoc;
  - launch it with `CFFIXED_USER_HOME=<scratch home>`, holding a `cp -cR`
    clone of the library, and with `-sync.provider off -sync.automatic NO`;
  - keep the copy and its home outside `~/Documents`;
  - strip `CLAUDE*` variables from its environment;
  - drive it by the pid you launched, since `pgrep -x "Lamp Bible"` matches
    the owner's app and the simulator's too.
- Timings come from `scripts/measure.py --work <scratch>`, on this Mac,
  while it's quiet.
- Verify the path the owner uses. Drive a real click on an isolated copy, or
  build an end-to-end check's arguments with the factory the app uses. A test
  hook only proves that a view presents.

## Installing the app

Only when the owner asks.

- Tell the other Mac sessions before every swap, not after.
- Gate the swap on Lamp not running, by its path:
  `pgrep -f "$HOME/Applications/Lamp Bible.app/Contents/MacOS/Lamp Bible"`.
  Never quit Lamp; wait for the owner to.
- Build Release universal from clean detached worktrees of pushed commits,
  with `lamp-bible-modules` linked beside them.
- The build stamps `LampMacCommit`, `LampCoreCommit` and
  `LampBundledModulesSHA256` into its Info.plist. Never install one stamped
  `-modified`.
- Replace the installed app. Old copies aren't kept: any build can be made
  again from its commits.
- Releases follow [Documentation/Releasing.md](Documentation/Releasing.md).

## Owner rules

- Lamp is free, always. Content rights still decide what is bundled, in
  `lamp-bible-modules`.
- No translation comes from a publisher's API. Copyrighted translations
  arrive by the user's own import.
- Show a source's own data, never data Lamp derived from another source. Any
  build-time matching is disclosed where it's shown.
- New AI features sit behind the "Show AI Features" switch, which is off by
  default. A missing AI control is usually the switch: check
  `defaults read com.neus.Lamp-Bible.macOS ai.enabled`.
- Sync happens by itself. A change that needs syncing starts a pass, and
  nothing waits for a button.
- The interface says "writing", not "devotional". Internal names stay. Other
  terms are in core's glossary.
- Before naming a colour, read core's
  [Documentation/ColorRules.md](../lamp-bible-core/Documentation/ColorRules.md).
  Red is the app (controls, what's selected), blue takes you somewhere in the
  text, and every other colour carries one meaning. Ask for the role
  (`LampColorRole`, `.lampLink`), never a hue. Nothing in scripture text wears
  the accent, and charts draw in the accent alone.
- Style:
  - buttons are `.lampProminent` or `.lampSecondary`, and menus take
    `.lampMenu()`;
  - a disclosure opens on its whole heading, not only the chevron;
  - side panes step back one step from the page (`lampPaneGround`).
