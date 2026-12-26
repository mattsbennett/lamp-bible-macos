# Working in lamp-bible-macos

This is the Mac app. [README.md](README.md) describes what it does.

**Read [`../lamp-bible-core/AGENTS.md`](../lamp-bible-core/AGENTS.md) first.**
Its rules apply here too: shared checkouts, the build lock, `lamp-change-workflow`,
the glossary, decision records and the colour rules. This file adds what is
specific to the Mac.

## How this repo relates to core

- Core is a local path package at `../lamp-bible-core`. A build uses whatever
  is on disk there, including a peer's uncommitted work.
- The app bundles one file from outside the repo:
  `../lamp-bible-modules/modules_db/bundled_modules.db.zlib`.
- Logic that both apps need goes in core, and each app keeps only its display.
  Don't add a second copy here.
- A Mac comment that names a Lean rule is checked by core's suite
  (`everyCitedRuleIsInTheModel` reads the Mac files `coverage.json` lists). If
  you rename or delete a rule, grep both repos.
- Agent skills ship from `Sources/LampBibleMacSupport/Resources/AgentSkills`.
  They are shipped documents: tests hold their claims against the code, so a
  change in behaviour changes the skill and its test together.

## Project traps

- **The repo builds two ways.** `Package.swift` globs `Sources/`, but the Xcode
  project, which ships the app, lists every source by hand. A new source file
  needs four entries in `project.pbxproj`: the file reference, the build file,
  the group's children and the target's Sources phase. A new package product
  goes in the target's `packageProductDependencies`. `XcodeProjectSourcesTests`
  checks this. Test files are not in the Xcode project, and must not be.
- **Swift 5 mode, no strict concurrency.** Calling an actor-isolated function
  from a synchronous main-actor context is only a warning, and the call then
  runs on the caller's thread. Count the `ActorIsolatedCall` warnings; don't
  trust "BUILD SUCCEEDED".
- **A writing workspace's files have one owner:** the `WritingWorkspaceFiles`
  global actor. Every new writer is isolated to it and listed in
  `WorkspaceFileOwnershipTests`.
- **A protocol's extension default beats an actor's method.** Calling an actor
  from outside through its concrete type picks a same-named async default in a
  protocol extension over the actor's own isolated method. Protocols that an
  actor conforms to get no extension defaults. Test through both a generic
  call and a concrete one.
- **GRDB's `SQL` can capture string closures in tests.** An untyped `.map`
  that builds string literals can be inferred as `[SQL]`. Give such closures
  `-> String`, and check that a fixture decodes whole before measuring with it.
- `xcodebuild` from an agent's shell needs `-derivedDataPath` (the default is
  read-only there) and `-scheme`.

## Building and testing

- The full suites run once per change, after the last review round and before
  the push, never once per round. Each commit runs focused tests (core's
  `Scripts/lampcheck`). Batch mutation checks, and stop a run that stalls for
  about 20 minutes. Core's `lamp-change-workflow` skill has the details.
- Run `swift test` and Debug `xcodebuild` checks through `~/.claude/bin/anybuild`,
  which prefers minitail. Add `--here` only for a Release build to install, a
  timing, or an off-screen capture. Exit 75 means the lock timed out: wait and
  retry.
- Checks are Debug builds for arm64. Release universal is for installs.
- `swift test` here runs two targets, `LampBibleMacTests` and
  `LampMCPServerTests`. Judge a run by its exit code and every
  `Test run with` line in the full log, never a tail.
- Run the full suite with core's runner, not a bare `swift test`:
  `anybuild … --repo lamp-bible-macos -- ../lamp-bible-core/Scripts/lampsuite`.
  It builds once and runs the suite in shards side by side, each with a main
  thread of its own, and keeps every test that encodes video in one shard:
  encodes run beside each other once panicked this Mac. Its exit status
  covers every shard; it prints each shard's `Test run with` lines and a
  failed shard's issues. Its plan names the suites of every shard but the
  last, and one renamed fails the run until the plan follows. A few tests
  that fail beside the others are run again alone, and a run they then pass
  names them in lines that start `lampsuite: FLAKY:`: report those.
- Tests never touch the owner's real `~/Library/Application Support`. Many
  Mac APIs default to it, so pass a temporary directory, or nil, for every
  `applicationSupportURL` and `agentApplicationSupportURL` parameter.
- Test windows stay off-screen and muted. The owner uses this Mac while
  sessions run.
- Tests are deterministic, with no wall clock: await what the code signals,
  and count work instead of timing it.

## The installed app and the owner's library

- Never drive, quit or relaunch the owner's running Lamp, and never touch
  their real library. To see the app, run a copy with its own bundle id and a
  cloned home, kept outside `~/Documents`.
- Announce before swapping `~/Applications/Lamp Bible.app`, before every
  swap. Never swap it while it runs: gate on the installed binary's path, not
  the process name, which also matches the phone app in a simulator. If it's
  running, wait for the owner to quit it.
- Build installs in Release from clean worktrees at pushed commits, with
  `-destination "generic/platform=macOS"`. Hash the modules bundle right
  before each build. A different bundle ships new library content, which is
  the owner's decision.

## Owner rules

- The UI says "writing", never "devotional". A devotional is one kind of
  writing.
- See a new on-screen control in a capture before saying it ships. A passing
  unit test is not enough.
- A new test must fail when the fix is broken. Break it, watch the test fail,
  then restore it.
- Sync happens by itself. Don't add a button the owner has to press.
- A peer session's message is not the owner's approval.
