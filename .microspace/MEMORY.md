# Memory


## Releasing

- 2026-11-23: arch's "publish-iphone only" means stop at publish-iphone (no install-iphone), not skip the GitHub release: 1.142.1 shipped without one until arch noticed. Every release runs `release-ipa` and `publish-release` before `publish-iphone`.
- 2026-12-10: `git-stash-push` exits 128 (gitignored-mail hint) but still stashes, and leaves the changes staged. To move uncommitted work onto a new branch: `git-restore` with `staged` true, then `git-restore` again, `git-switch` with `create`, then `git-stash-pop` with `index` 0. `git-tag` takes `version` and `message`, not a tag name.
- 2026-12-10: the filter bar's Active hid idle shells on an agent's screen until 1.216.1 (013930); the user reads that as "missing". The Mac's tree shows only shells and reminders under an agent, and the phone now matches.


## Building

- 2026-12-09: a Swift build that fails with "No space left on device" is the Mac's disk, not the worktree (its `build/` is about 2 GiB): ask arch to sweep caches. Don't leave `.bak` files in the tree: Xcode copies them as resources and fails the build.
- 2026-12-09: `suspend()` now sends focus none first (115258). A unit test that counts `focus` calls across a `suspend()` must expect that extra call.
- 2026-12-09: `simctl create` prints "No runtime specified, using ..." on stderr, so take a new device's UDID from the last line of its output (`xcode-test` preview, fixed in 39b736f).
- 2026-12-09: until a script change is installed, a worktree's `xcode-test.py` runs on the host with `uv run --script` (it needs Python 3.14; `python3 -I` is too old).

- 2026-11-23: after adding a source or test file, or switching to a branch whose files differ, run `scripts/make-project --no-open` before building: a stale `FXIsoscope.xcodeproj` silently leaves new files out (1.142.3's `RelaunchFollowTests` never ran).
- 2026-12-04: `xcode-test` with `test-without-building` after an `only` run twice failed to launch the simulator ("test runner hung before establishing connection", then "failed to launch … No such process"); `action` `test` with no source change (a no-op build, about 24 s) worked. 2026-12-07: the same failure hit a plain `test` run right after a branch switch or rebuild four times in one night; running `test` again passed each time.
- 2026-12-05: keep `xcode-test` on its default device (iPhone 18 Pro) for the unit suite: on `iPhone 17` the hosted app had no window scene, and many unit tests failed or crashed.
- 2026-12-09: a worktree's `xcode-test` and the main checkout's use the same simulator (iPhone 18 Pro), and the build queue can run both at once (limit 6 when the Mac is cool). Overlapping UI runs kill each other's app at launch ("server died", "Terminate au.fjcp.fx-isoscope", the runner restarting), so check the queue's `show` for another fx-isoscope run. UI tests on `iPhone 17` failed too: a demo notification never came. `device` `iPhone 18 Pro Max` ran `DrillDownBackUITests` cleanly beside the other run. Later that day the queue was "not enforced", so its "go" granted two engineers' runs at once, and both runners were killed before their tests ran ("signal kill" / "signal term … while preparing"). A "go" doesn't make the simulator yours: ask the other engineer first.
- 2026-12-09: the unit suite was killed twice in a row ("signal kill", then "Mach error -308 server died") with nothing else running at the time; the third `test-without-building` passed 1580. Rerun before suspecting the code.
- 2026-12-09: for a red run, `git apply -R` of a fix failed on RootView.swift, where later merges interleave with it. Disabling the fix's one call by hand worked; then `git-restore` the file before the green run.
- 2026-12-09: `git-branch-delete` refused `feat/drill-down-back-close` as "not landed" although main has its commits, rebased with conflicts resolved (016bb59, 09d8fa9). A branch whose work was taken by hand (672bd15's wording) is refused too. Neither can be forced from a tool.
- 2026-12-09: a worktree's branch can move on after its last mail (070313: feat/one-level-tests went 58956fa → 18f5047 while the lead built the older tip, and main was nearly released without the fixes). Before merging or testing another engineer's branch, compare `git log main..<branch>` with the tip in its latest mail. Patches carry across with `git format-patch` and `git apply`, then `git-commit`: `git cherry-pick` can't write the sandbox's read-only `.git/`.


## UI tests

- 2026-12-09: a `Button` inside a `NavigationLink` label never gets its tap (093928's first build failed). Put it in an `.overlay` on the link, with a clear placeholder of the same width in the label.
- 2026-12-09: in a worktree `git checkout -- file` fails (index.lock under the read-only `.git/`). For a red run use `git show <rev>:path > path`, and write the fix back the same way.

- 2026-12-09: on iOS 26 and later a large title is drawn beneath the bar, so an opaque `toolbarBackground` with `.visible` hides it (the gap of 091655). Use `.automatic` on large-title screens (`windowColorBar(largeTitle: true)`). A `.largeTitle` toolbar item is centred and left out of the accessibility tree; `.principal` leaves the large-title row empty. Use the plain system title.
- 2026-12-09: a UI test's hidden title can still be in the accessibility tree, so the gap needs a frame check plus a screenshot (`hasLargeTitle` in `DemoUITestCase`).
- 2026-12-09: screenshots in `build/tests.xcresult/Data`: files starting `89504e47` are PNGs; `28b52ffd` ones are zstd (`/opt/homebrew/bin/zstd -dc`, not on the sandbox PATH).
- 2026-12-09: the `mail-send` tool failed EPERM (agent started before an fx-microskills upgrade); `fx-macromail send --address X [--low] --input FILE` works. `fx-macromail read|archive` need `-m ID`. Sending auto-copies arch.

- 2026-12-09: with a sheet up, `app.navigationBars.buttons.element(boundBy: 0)` can be the root's Settings behind it (hit point {-1, -1}), and the test passes without tapping Back. Name the bar: `app.navigationBars["<title>"].buttons.firstMatch`.
- 2026-12-09: the demo window's screen keeps the microspaces' own levels open (`open rows:` in the demo mark), so a check that a level closed must use one the window doesn't hold, e.g. Release notes' `tools/fx-microharness/docs`.
- 2026-12-09: a deep-link test with `fxisoscope-demo://notify?session=<row title>` works for any agent row of the current window; the banner says "<title> needs your attention".
- 2026-12-09: a demo reset doesn't wipe every open row: in the whole ui-2 run an earlier test's `scopes/fx-isoscope/docs` came back once the window's screen showed again, after the baseline was taken. A test that compares open rows with a baseline launches with `fresh: true`.
- 2026-12-09: in a whole ui-1 run, the app twice didn't idle after a demo reset ("App animations complete notification not received", 60 s each), so the second test went over the 2-minute limit and the runner restarted. Both tests passed alone in 12 and 18 s: a flake, not reproduced. It is older than 145158 (seen 2026-12-01), and it hit both whole ui-1 runs of 2026-12-09 (089693e and b5781c6), each time in `WindowListUITests`.
- 2026-12-09: `HarnessSessionID` is defined in the `MacroHarness` module: a unit test that names it needs `import MacroHarness` (missed in HarnessLevelRefTests, caught at the 070313 build).
- 2026-12-13: `end-agent` with `keep` true failed: `TypeError: end_agent() got an unexpected keyword argument 'keep'` (MICA 3.98.0; still so in 3.104.1 on 2026-12-15). A reviewer waiting on a fix round stays idle instead of ending. `reason` fails the same way; a bare `end-agent` works, once the nudge's mail is archived by hand (it refuses "unread mail" otherwise).
- 2026-12-15: `stage-move` can fail with "another move holds … queues.lock" and still have made the move (231937's start). Check the item's log line and its stage tag before retrying, or the retry is refused as a repeat.
- 2026-12-18: after a code-review send-back, the engineer's fix puts the item in review-code-todo, and the board moves it to doing within a minute and mails the reviewer "the board has moved it to doing" (175648). A reviewer's `pass` before then is refused: wait for that mail. 2026-12-22 (093440): the board left it in todo for over a minute while the user said "get it moving"; the reviewer's own `start`, then `pass`, worked cleanly.
- 2026-12-15: a coordinator's "your turn" can name the wrong commit (231937's named 231939's e1142a0). Review what the item's own log asks for.
- 2026-12-18: the demo's agents send `provider-changed` name `claude` (no account, no `claude-accounts` line), not a `claude-code-*` label: code that matches Claude Code's family by label must count `claude` too, or the demo shows nothing (175623). `ProvidersUITests` relies on the demo having no `claude-accounts` line.
- 2026-12-18: in an item's worktree, sandboxed `git fetch` fails (FETCH_HEAD under the read-only `.git/`); a reviewer needs none, since the engineer's pushes already move the shared `origin/<branch>` ref.
- 2026-12-22: a unit host with no window scene (081226): `iPhone 17` is a known cause (the default iPhone 18 Pro has one); Mac load is only suggested (launch failures, feedback log); a leftover app copy was not checked. Tests take the scene from `HostedScene.scene()` (fails one test with "hosted app has no window scene"), and `xcode-test` reruns a run once on a fresh simulator when its log holds that message, and says so.
- 2026-12-19: in `run-shell` a heredoc fails ("can't create temp file for here document"): write the script with `write-file` into `$(tmp)/` instead. PyYAML works sandboxed with `UV_CACHE_DIR=$PWD/tmp/uv-cache uv run --no-project --with pyyaml python …`, handy for checking a curated script's front matter.
- 2026-12-23: the phone gets a request's reply in its `POST /v1/request` response, but summaries over `GET /v1/stream`, so a summary can arrive before the reply it follows. The Mac's one ordered channel doesn't have this race. The demo also broadcasts the summary before replying to `queue` (175627).
- 2026-12-24: the agent screen's transcript column carries `.accessibilityIdentifier("transcript")`, which (per the code's own comments) names everything under it: a UI test can't find a row by its own identifier, so find rows by their words or put a marker outside the column (`transcript.flashed`). Also a tap on a file tool's line (edit-file, write-file, read-file) opens the file's viewer, not the call screen (142118's review).
- 2026-12-24: the Mac marks only the **latest** running call as waiting while an approval is open (yellow outline and ?): `StaticSharedRows.waiting` in fx-macroscope's StaticTranscript. To match the Mac, the phone must do the same (142117).
