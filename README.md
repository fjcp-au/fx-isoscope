# fx-isoscope

<img src="docs/images/logo.svg" alt="macroscope logo" width="128">

**FXIsoscope**, an iPhone (and iPad) app for supervising MACS ([fx-macroscope](https://github.com/fjcp-au/fx-macroscope), the Mac app) from the phone: each shared window's microspaces and agents on the macrospace screen, as the Mac's navigation column shows them, each agent's conversation, terminal or viewer on its content screen, and approving, answering and messaging MICA from wherever you are. On an iPad the macrospace screen is a navigation column with the agent beside it in a content column.

It's a client of each shared window's fx-macroharness (a window shared from MACS): it watches the window's agents as one more watcher beside the Mac, answers and starts them, and runs nothing itself.

It also has **nanoagents**: plain chats with an AI provider (Anthropic, or any OpenAI-compatible endpoint) straight from the phone, with no Mac, harness or tools. They live in the window "On this iPhone"; the provider and its API key are set in Settings, under Nanoagents. In CarPlay (since 1.127.0) the same nanoagents are spoken with, by voice.

- [docs/functional-design.md](docs/functional-design.md): what it does
- [docs/technical-design.md](docs/technical-design.md): layout, the shared contract, building, tests
- What's open: the suite's single product backlog, in fx-agents-arch's `docs/product-backlog/` (this repo's items are titled `[isos]`); new items and changes go to arch's agent by macromail


## Layout

The harness's client (`MacroHarness`), MICA's protocol (`MicroProtocol`), the presentation both apps share (`MacsShared`, `MacsSharedCore`), the shell marks (`ShellMarks`, `ShellMarksSwiftTerm`) and the pairing link (`MacsRemoteAPI`) live in fx-scopekit and are pinned to a tagged release of it (`exactVersion` in `project.yml`), which SwiftPM takes from a sibling checkout, so this repo must be checked out beside it:

```
fx-agents/
  scopes/
    fx-scopekit/     the shared libraries (MacroHarness, MicroProtocol, MacsShared, ...)
    fx-isoscope/     this repo
```

The remote packages, pinned exactly and fetched by Xcode, are SwiftTerm (the Mac's version), which draws terminals, and STTextView with its Neon plugin, the editor's text view (see "Licences" in `docs/technical-design.md`). SwiftTerm runs a build-tool plugin, which each Mac must trust once: open the project in Xcode, build, and click Trust & Enable. After that the build scripts work unchanged (see `docs/hard-won-knowledge.md`).


## Build and run

1. `brew install xcodegen` (once); Xcode 26+.
2. Set your Apple development team: `FX_DEVELOPMENT_TEAM` in the environment, or `team = "..."` in `.microspace/install.local.toml` (git ignores it). `scripts/make-project` generates `FXIsoscope.xcodeproj` (not committed) and opens it, and stops with a message when no team is set.
3. Pick the iPhone as the run destination and Run. The first launch asks for Local Network and Camera access.
4. On the Mac, share a window (Share with Phone…) and scan its QR code from the app.

Tests run on the simulator: `xcodebuild test -project FXIsoscope.xcodeproj -scheme FXIsoscope -destination 'platform=iOS Simulator,name=iPhone 18 Pro'` (agents use the microspace's `xcode-test` script, which can run them on GitHub (`local` false): the `ci` workflow, started by hand: the default suite `all` is one run, one build and at most 5 test lanes; `unit`, `ui-1`, `ui-2` or `ipad` run one suite). `FX_DEMO=1` in the scheme's environment runs the app against pretend shared windows.


## Releases

A release is the tag alone: the development-signed `FXIsoscope-<version>-<build>.ipa` stays on the laptop that built it, in `tmp/ipa/<version>/`, because its provisioning profile lists the family's device ids and the repo is public. This laptop serves it with `fx-agents-install --serve-iphone <path>` (or `--usb-iphone <path>`). The steps are under "Releasing" in `docs/technical-design.md`.


## Licence

- This repo is MIT ([LICENSE](LICENSE))
- The app links STTextView 2.4.1, which is GPLv3 or a commercial licence: anyone who builds and distributes the app from this repo takes on that licence for the result (see "Licences" in `docs/technical-design.md`)
