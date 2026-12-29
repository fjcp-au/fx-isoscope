# Workspace-level instructions for AI agents


## Detailed documentation

- See `$/docs/`: `functional-design.md` (what the app does), `technical-design.md` (layout, the shared contract, building, tests), `hard-won-knowledge.md` (facts learnt the hard way).
- What's open — bugs, decisions, hand checks, ideas, tooling — lives in the suite's single product backlog, in fx-agents-arch's `docs/product-backlog/` (this repo's items are titled `[isos]`). This repo has no backlog of its own and this microspace cannot write arch's: for a new item, or a change to an existing one (edit, status, done), send `arch` a macromail with a title and a description, and arch files it.
- Daily-use feedback goes into `$/docs/feedback-log.md` as it arrives. Keep it up to date.
- UI labels: `fx-agents-arch/docs/ui-label-capitalization.md`.

IMPORTANT: Always keep the docs in sync with the code.

When shipping, if `git status` shows purely documentation changes (notes, idea lists, doc fixes), then include them in the release commit without checking with the human first; never ask before folding them in, and never stash them aside.


## What this repo is

- fx-isoscope is the iPhone app, **FXIsoscope**: a remote control for MACS (fx-macroscope, the Mac app): a client of each shared window's fx-macroharness.
- The Swift packages it shares with the Mac app (`MacroHarness`, `MicroProtocol`, `MacsShared`, `MacsRemoteAPI`) live in fx-scopekit, pinned in `project.yml` to a tagged release (`url: ../fx-scopekit`), so **this repo must be checked out beside fx-scopekit**. This microspace's sandbox can read the rest of fx-agents (`$/../`) but not write it: contract changes are made from fx-scopekit's microspace.
- Contract rules: additive only (new fields optional with defaults; never rename or repurpose a field the other app reads). A contract change lands in fx-scopekit first; build this app against it before either repo is tagged.


## Naming

- The repo, and the name in prose, is `fx-isoscope`; the Xcode project, app target and display name are `FXIsoscope` (tests: `FXIsoscopeTests`, `FXIsoscopeUITests`).
- Bundle ID `au.fjcp.fx-isoscope` (no major version); Keychain service `au.fjcp.fx-isoscope.pairing`. Signing team: the owner's, from `FX_DEVELOPMENT_TEAM` or `.microspace/install.local.toml` (git ignores it; keys `team`, `home_iphone_udid`, `home_iphone_name`); never guess it from the keychain.
- The Mac app keeps its own names: user-facing strings that mean the Mac app say FXMacroscope (e.g. "FXMacroscope 1.30.14 is running"), and `MacsRemoteAPI`'s types keep their `Remote…` names.
- The GitHub repo is `fjcp-au/fx-isoscope`.
- The version lives in `project.yml` (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`), independent of the Mac app's. Tags are `v<version>`.


## Building and testing

- **Sandbox facts** are in `$/docs/hard-won-knowledge.md`; fx-macroscope's (the Apple toolchain under MICA's seatbelt, `/var/folders` rules, Swift build flags) apply here too.
- **Builds and test runs need no prompt** (2026-12-03; was a y/N for every run from 2026-11-24):
  - `xcodebuild` cannot run in the sandbox, so `xcode-test` is a reported script: it runs on the host, with no `unsandboxed` parameter and no y/N.
  - Every run is recorded in the audit trail.
  - Builds still wait for arch's schedule (the macrospace's `AGENTS.md`), overnight too.
- **Its arguments:** `action` is `test` (default), `build`, `build-for-testing` or `test-without-building` (runs from the last `test` or `build-for-testing` build; never after a source change); `suite` is `unit` (default), `ui-1`, `ui-2` or `ipad`; `ui-1` and `ui-2` are the UI suite's halves (`ui` and `all` are refused: the whole UI suite outlives the tool call's 30 minutes); `only` narrows to one class or test instead (`FXIsoscopeUITests/StatesUITests`); `device` picks the simulator; `item` (required) is the backlog item's 6-digit id, every item the build covers, comma separated with no spaces (`014302,031111`), or `none`; `priority` is the build slot's (default: the item's own priority, looked up by the build queue); `worktree` builds an extra engineer's worktree (`engineer-2`, or an item's `bli-093928-engineer`, the user 2026-12-09 18:37) instead of the main checkout. Leave `parallel` off on the M3 Air (two clones were no faster).
- **Tests on GitHub** (020350): `local` false sends a `test` to GitHub. Until the repo is public and its first run is green, `local` stays true (the default): this Mac, in a build-queue slot, as before. Then arch flips the default and this section says GitHub first.
  - the first `gh` run needs the human's "ready" (a Keychain prompt) and his OK for the tool: ask through arch first
  - commit and push first: the tool refuses uncommitted or unpushed work, finds or starts the `ci.yml` run for the pushed commit, waits for it (up to 45 min), and prints the tail of a failed step's log
  - exit 5 means the run is still going or was cancelled: run the same tool again
  - `suite` `ipad` runs the iPad class; it names its own simulator, so give no `device`
  - `device` and `parallel` stay local; `build`, `build-for-testing`, `test-without-building` and `preview` always run on this Mac and need `item`
  - `item` and `priority` count only for a local run, which needs `item`
  - the whole run is on GitHub's free Mac runners (the repo is public); never a paid one
- **The build tool runs it** (item 164847, local runs): each run goes through `build-queue run`, which waits for a slot (size 2 for a build, size 1 for a test run, even one that builds first; 073430), runs it and frees the slot; no hand claim. The details are under "The build tool runs it" in `docs/technical-design.md`.
- **One build or test run at a time per agent:** never start a second `xcode-test` while one of yours runs.
- After a test run, get the counts, failures and runtime warnings with the `xcode-results` safe script (no prompt). `xcode-test` prints the wall clock, failures, warnings, the UI tests' times and the tail; the whole output is in `build/xcode-test.log`, and `xcresulttool` cannot run sandboxed.


## Fewer Swift builds

The user, 2026-11-16 (via arch): builds are the expensive part on this laptop; a scopekit pin move once took nine build or test runs, finding one renamed name at a time.

- **Pin moves:** before the first build, search the code (tests included) for every name the release notes rename or remove, and fix them all; then build.
- **After bumping the scopekit pin in `project.yml`, run `scripts/make-project --no-open` before the first build:** the generated, uncommitted `FXIsoscope.xcodeproj` keeps its own `Package.resolved`, so without it the build still uses the old pin (1.118.0: `cannot find 'HumanInputColor' in scope`).
- **One build per round of fixes:** a test run is that build; no separate `build` or `build-for-testing` before it.
- **Targeted tests by class:** run only the touched test classes (the `only` argument, or `-only-testing:`), not the whole unit suite; the full suite is the end-of-day regression run, which needs the user's OK. This overrides the lines below that make the whole unit suite the default for a change.


## Which tests to run when

The user, 2026-11-15 (via arch): targeted tests for a change and a release, the full suite as the regression run; no test is dropped.

- **Targeted tests** (every change and every release; what arch's "test and release" means): the tests of the new or changed code and of what it touches or interacts with (unit or UI, whichever cover it), and nothing more. The whole iPhone unit suite takes about a minute (`xcode-test` with `suite` `unit`), so running it instead is fine. No iPad class.
- **Regression run** (the full suite, only when arch sends "regression run"): everything, from one build: `action` `build-for-testing`, then `action` `test-without-building` with `suite` `unit`, `ui-1`, `ui-2`, then the iPad class (below, about 1 min). On GitHub (`local` false, once it is the way) it is four `xcode-test` calls: `unit`, `ui-1`, `ui-2`, `ipad`, which may run side by side; on this Mac each is its own call, and the halves take about 15 min each. If a `test-without-building` step fails to launch the simulator ("test runner hung", "No such process"), run that step again with `action` `test`: with no source change it is a no-op build of about 24 s. Its failures get fixed and released in that run.
- **Every change:** `suite` `unit` (about 1 min with the build), plus the UI classes for the screens it touches, one `only` run each (e.g. `FXIsoscopeUITests/AgentUITests`).
- **While fixing, never the whole UI suite** (2026-12-09 18:45, item 104545: on 145158 it ran 17 times, about 7 hours):
  - run only the UI test classes the change touches (`only`, one class each), from one build
  - never `ui-1`, `ui-2` or `all` to check a fix, whatever the change
  - the whole UI suite runs once, in the build stage, and in the regression run
- **The whole suite** (the unit suite, then `ui-1`, then `ui-2`): the regression run, on arch's "regression run" (not before every release); the user's direct word, or a view, navigation, demo or `DemoUITestCase` change he wants checked, also runs it.
- **A rebalance warning** (a half's report ends "move a class between the halves"): move a class between the halves (`UI_FIRST_HALF` in `xcode-test`) in the next change, and say so in its reply.
- **The iPad class** (`suite` `ipad`, about 1 min with the boot; on this Mac, `local` true, after the halves `action` `test-without-building` skips the build): part of the regression run; it skips itself on the iPhone.
- **Shut the simulators down after every run.** Each booted simulator keeps about 80 iOS processes runnable; one left booted for ten hours took the Mac's load average to 245 (9 Nov). `xcode-test` shuts down what its run booted, pass or fail, timeout or kill, and prints `simulators shut down: …`. Anything else that boots one (`simctl boot`, a run outside `xcode-test`, an `xcodebuild` killed with SIGKILL) must shut it down when done: `xcrun simctl shutdown all` (on the host). Check with `xcrun simctl list devices booted` before leaving.
- The UI tests run in random order and reuse one launched app (a demo reset link between tests), so every test must set up its own state and pass alone; a test about launching passes `fresh: true` to `launch`.
- `scripts/make-project` (XcodeGen) regenerates `FXIsoscope.xcodeproj`, which is not committed; it runs sandboxed with `--no-open`.
- For a quick sandboxed check of cross-module types there is the typecheck probe in `hard-won-knowledge.md`, but it is no substitute for a real build: any change to this app, or to `MacsRemoteAPI`, needs an `xcode-test` run before tagging.


## Releasing: "ship it" includes publishing

- **"Ship it" here is:** test (targeted tests), commit, tag, push, **publish** (`publish-iphone`; the IPA is never put on GitHub); it stops there.
- **The user chooses when it's installed** (2026-11-21, via arch): a release ends with `publish-iphone` and the install-page link (the address is in `AGENTS.local.md`) in the report.
- **Installing:** asking the user is arch's; run `install-iphone` only on his yes, passed on by arch, or when he asks you directly.
  - It installs on the home iPhone named in `install.local.toml` only, never a work iPhone or anyone else's device.
  - It is an unsafe script: `install-iphone` with `unsandboxed: true`, behind his y/N.
  - It refuses any device but the home iPhone, checked by UDID.
- **The release's IPA is built once, in build-release:** the `release-ipa` reported script builds the development-signed `FXIsoscope-<version>-<build>.ipa` into `tmp/ipa/<version>/`, which stays on this laptop; the order is tag, `release-ipa`, `publish-iphone`, install.
- **Never attach the IPA to a GitHub release, and never run `publish-release`:** the IPA's provisioning profile lists the family's device ids, and the repo is public (042905). A release is the tag alone.
- **Publish and install never build:** `publish-iphone` serves that staged IPA and `install-iphone` installs it (each refuses when none is staged); nothing publishes it to GitHub. The steps are under "Releasing" in `docs/technical-design.md`.


## A big UI rework: a preview on the user's Mac

The user, 2026-12-09 (arch design 110446, D1): a big UI rework shows its first visible piece early, with no install on the phone. Design: `fx-agents-arch/docs/designs/2026-12-09-110446-ui-rework-preview-on-mac-design.md`.

- **When:** only a big UI rework (a new screen, changed navigation, a layout reworked across screens), and only when its design names the first piece and its preview screen
- **The first piece** builds the visible part with demo data, and adds its value to `RootView`'s `FX_DEMO_SCREEN` screens
- **A preview** is `xcode-test` with `action` `preview` and `screen` (an `FX_DEMO_SCREEN` value), plus `item` `none`, and `priority` and `worktree` as for a build (the build queue refuses the item's own id before its code review passes)
  - it builds the app, installs it in the simulator `FX Preview` (made on first use), launches it in demo mode on that screen and opens the Simulator window
  - it is a build before review: the one exception to "no build before the review", for a big UI rework only; it is queued like any build
  - the preview **keeps running after the script ends**; test runs never boot or shut down `FX Preview`
  - one preview at a time: a new one replaces the open one, whichever item it was for
- **`preview-stop`** (`action` `preview-stop`) shuts `FX Preview` down: run it when the user has answered, or before a test run needs the simulators quiet
- **Tell the user** by mail to the code stage's coordinator: the item, "isos", the screen, "open on your Mac now"; the coordinator passes it to lead-arch
- **His tweaks** are changes to the work in hand; run `preview` again to replace the open one
- **Until `preview` is installed** (the script change installs in a batch, when every agent is paused), send screenshots from a demo-mode run instead

## Compiling: read every warning, not just errors

After ANY build or test run, look at the compiler output for `warning:` lines — never grep for `error` alone. A warning is a finding: read it, and fix it before shipping (or, if it's environmental, say so and why). "Case is already handled by previous patterns" in a switch is a logic bug, not noise: the dead case's behaviour does not exist. Incremental builds may not re-emit warnings for unchanged files, so a changed file's clean silence is not evidence — check warnings in the build that FIRST compiled the change. (fx-macroscope's v1.22.11 spinner bug shipped because the build was grepped for errors only.)
