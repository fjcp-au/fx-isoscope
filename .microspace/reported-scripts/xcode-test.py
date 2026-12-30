#!/usr/bin/env -S uv run --script
# ---
# description: build or test fx-isoscope with xcodebuild on the iPhone simulator, on the host (xcodebuild cannot run in the sandbox), as a reported script, so it runs with no prompt and every run goes into the audit trail. a test run's build can be reused by `test-without-building` (e.g. each UI half and the iPad class after one `build-for-testing`). the UI suite runs in two halves, `ui-1` then `ui-2`, each well inside the tool call's 30 minutes; a whole-suite run (`ui`, `all`) is refused. generates FXIsoscope.xcodeproj first when it is missing (scripts/make-project), clears the previous result bundle (a stale one makes xcodebuild exit 64), and builds into build/. with `worktree` it builds and tests that engineer's git worktree (worktrees/<name>/) instead of the main checkout, with its own build/, log and project. test runs skip xcodebuild's diagnostics collection after a failure (it timed out at 600 s here). a test run first checks the simulator's shared library cache (/Library/Developer/CoreSimulator/Caches/dyld/ not empty) and refuses, booting nothing, when it is gone (SpringBoard would crash again and again); during the run it stops xcodebuild at the first SpringBoard crash report. both name the repair, backlog item 154028. a test run from a worktree, with no `device`, runs on its own simulator `FX Test <worktree>` (made on first use), and when it ends it shuts down only its own destination (and any parallel clones) and deletes `FX Test <worktree>` with its data, pass, fail, timeout, crash or kill. a stop (SIGTERM, SIGINT, SIGHUP) kills xcodebuild at once and shuts down the simulators; xcodebuild stays in this script's process group, which MICA kills when it ends the script. returns the exit code, the run's wall-clock time, every failure and compile-error line, every distinct warning line, the tests' times (per class, then the slowest tests), then the tail of the output, and, after a UI half that took over 20 min, a last line saying to move a class between the halves; the whole output is kept in build/xcode-test.log. `preview` (with `screen`) builds the app and leaves it running in demo mode on that `FX_DEMO_SCREEN` in its own simulator, `FX Preview`, with the Simulator window open, for the user to look at on his Mac (backlog item 110446). the simulator is left running when the script ends, no test run ever boots or shuts it down, and `preview-stop` shuts it down. every run goes through the build tool, as the script runs itself inside `build-queue run` (the `build-queue` executable on PATH), which waits for a slot (size 2 for a build, `build`, `build-for-testing` and `preview`; size 1 for a test run, even one that builds first) for the run's `item` and `priority`, passes the output and exit code through, and frees the slot when the run ends, pass, fail, timeout or kill.
# args:
#   - name: action
#     arg-type: string
#     description: "`preview` (build the app, install it in the simulator `FX Preview`, launch it in demo mode on `screen`, open the Simulator window, and leave it running), `preview-stop` (shut `FX Preview` down; touches no slot, pass `item` `none`), `test` (default: build, then run the tests), `build` (compile only, for a quick check), `build-for-testing` (build the app and the tests, run nothing) or `test-without-building` (run the tests from the last `test` or `build-for-testing` build: the halves and the iPad class need no rebuild; rebuild after any source change)."
#   - name: suite
#     arg-type: string
#     description: "which tests: `unit` (FXIsoscopeTests, the default), `ui-1` (the biggest UI classes: WindowListUITests, AgentUITests, TranscriptFollowUITests) or `ui-2` (every other UI class but IPadLayoutUITests, which runs alone on the iPad) or `ipad` (IPadLayoutUITests on iPad Air 11; it names its own device, so give no `device`). the whole UI suite is `ui-1`, then `ui-2`; `ui` and `all` are refused. AGENTS.md says which to run when."
#   - name: only
#     arg-type: string
#     description: optional `-only-testing:` target instead of a suite, e.g. `FXIsoscopeUITests/StatesUITests` or `FXIsoscopeUITests/AgentUITests/testApprovingRunsTheCommand`.
#   - name: screen
#     arg-type: string
#     description: "for `preview`: the `FX_DEMO_SCREEN` value to open (`switcher`, `session`, `terminal`, or the screen a rework added)."
#   - name: parallel
#     arg-type: string
#     description: optional number of simulator clones to run test classes on at once (e.g. `2`); omit to run them one at a time.
#   - name: device
#     arg-type: string
#     description: optional simulator name (default `iPhone 18 Pro`).
#   - name: item
#     arg-type: string
#     description: "unless `local` is false (required then): the backlog item the run is for, its 6-digit id (e.g. `051737`), or every item the build covers, comma separated with no spaces (`014302,031111`), or `none` (a pin move, a regression run): the build tool queues the run for them."
#   - name: priority
#     arg-type: string
#     description: "the item's priority, for the build queue's order: `immediate`, `top`, `high`, `medium`, `low` or `none`. default: the item's own priority from the backlog, which the build queue looks up."
#   - name: worktree
#     arg-type: string
#     description: "optional: an extra engineer's git worktree to build instead of the main checkout, by name (`engineer-2`, or an item's `bli-093928-engineer`): it must be a worktree of this repo at worktrees/<name>/."
#   - name: local
#     arg-type: string
#     description: "default `true`: run on this Mac, in a build-queue slot, as before. `false`: a `test` runs on GitHub instead (the ci.yml run for the pushed commit, started if none; it waits, then reports; commit and push first; only once the repo is public, and `gh` is approved). `device` and `parallel` need `true`; `build`, `build-for-testing`, `test-without-building` and `preview` always run here."
# timeout: 3000
# ---

"""
Build or test fx-isoscope on the iPhone simulator with xcodebuild, on the host (a reported script).
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
import math
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

from collections.abc import Callable
from dataclasses     import dataclass, field
from pathlib         import Path
from typing      import Any, Iterator, Self

from _github    import GitHubRun, REFUSED_EXIT
from _sent_back import SENT_BACK_EXIT, SENT_BACK_MESSAGE, SentBack

type AgentName = str
type ItemID    = str
type LineCount = int
type Priority  = str
type Seconds   = float
type TestName  = str
type UDID      = str

# the main checkout; a run with --worktree builds worktrees/<name>/ under it instead
WORKSPACE_ROOT:  Path                = Path(__file__).resolve().parents[2]
WORKTREES:       str                 = "worktrees"
WORKTREE_NAME:   re.Pattern[str]     = re.compile(r"^(engineer-[0-9]+|bli-[0-9]+-engineer)$")
# project.yml reaches scopekit by ../fx-scopekit, so a worktree needs a link to it in worktrees/
SCOPEKIT:        str                 = "fx-scopekit"
PROJECT:         str                 = "FXIsoscope.xcodeproj"
SCHEME:          str                 = "FXIsoscope"
DEFAULT_DEVICE:  str                 = "iPhone 18 Pro"
RESULT_BUNDLE:   str                 = "build/tests.xcresult"
DERIVED_DATA:    str                 = "build/DerivedData"
# the whole output, for what the tail and the summaries leave out
LOG_FILE:        str                 = "build/xcode-test.log"
TAIL_LINES:      LineCount           = 60
SLOWEST:         int                 = 15
ACTIONS:         tuple[str, ...]     = ("test", "build", "build-for-testing", "test-without-building", "preview",
                                        "preview-stop")
PREVIEW:         str                 = "preview"
PREVIEW_STOP:    str                 = "preview-stop"
# the simulator a preview runs in: made on first use, left running when the script ends, never touched by a test run
PREVIEW_DEVICE:  str                 = "FX Preview"
PREVIEW_TYPE:    str                 = "iPhone 18 Pro"
# a test run from a worktree gets its own simulator, `FX Test <worktree>`, made on first use, so worktrees' runs never
# share one (082716); a run deletes it, with its data, when it ends (101820)
TEST_DEVICE:     str                 = "FX Test "
TEST_TYPE:       str                 = "iPhone 18 Pro"
TEST_DEVICE_FAILED: int              = 6
SIMULATOR_MISSING_CODE: int          = 7
SIMULATOR_NOT_READY_CODE: int        = 8
BUNDLE_ID:       str                 = "au.fjcp.fx-isoscope"
APP_GLOB:        str                 = "Build/Products/*-iphonesimulator/FXIsoscope.app"
SCREEN_NAME:     re.Pattern[str]     = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]*$")
PREVIEW_FAILED:  int                 = 5
# the actions that run tests, and so take a suite and touch the simulators
TESTING:         frozenset[str]      = frozenset({"test", "test-without-building"})
# a stuck UI test fails after this many seconds instead of hanging the run
TEST_ALLOWANCE:  int                 = 120
# the whole run is killed after this many seconds (a runner that never launches, a simulator gone bad):
# under the 30 minutes MICA's tool call waits in silence, so a long run still reports
RUN_TIMEOUT:     int                 = 1740
SCRIPT_STARTED:  float               = time.time()
# a UI half that takes longer has grown past a fair share of RUN_TIMEOUT: its report says to move a class
REBALANCE_AFTER: int                 = 1200
SIMCTL_TIMEOUT:  int                 = 120
# waiting for a boot to finish: under the workflow step's 10 min, so the script's own message comes first
BOOT_WAIT:       int                 = 540
SLOW_SIMCTL:     Seconds             = 10.0
# with the simulator's shared library cache gone, SpringBoard crash-loops, each crash a dialog on the user's screen (5 Dec)
DYLD_CACHE:      Path                = Path("/Library/Developer/CoreSimulator/Caches/dyld")
REPAIR:          str                 = "repair it with the `sim-repair` script (backlog item 154028), then run again"
CACHE_GONE_CODE: int                 = 3
# the simulators' crash reports land in the Mac's own folder
CRASH_REPORTS:   Path                = Path.home() / "Library" / "Logs" / "DiagnosticReports"
SPRINGBOARD:     str                 = "SpringBoard*.ips"
CRASHED_CODE:    int                 = 125
TIMED_OUT_CODE:  int                 = 124
# the message FXIsoscopeTests/HostedScene.swift fails a test with when the hosted app has no window scene (a test checks the two match)
NO_SCENE:        str                 = "hosted app has no window scene"
# what xcodebuild says when the app's launch was lost and the test runner never connected (125700, runner-images #15553)
RUNNER_HUNG:     str                 = "test runner hung before establishing connection"
# how often a running xcodebuild is checked for a crash and the deadline
WATCH_EVERY:     Seconds             = 5.0
KILL_GRACE:      Seconds             = 10.0
# a GitHub run prints a line after this long with no output from xcodebuild
HEARTBEAT_EVERY: Seconds             = 60.0
# a test action prints no BUILD SUCCEEDED: its first suite line ("All tests", or "Selected tests" with -only-testing) ends the build
PHASE_LINES:     tuple[tuple[re.Pattern[str], str], ...] = (
    (re.compile(r"^\*\* (TEST )?BUILD SUCCEEDED \*\*"),            "build done"),
    (re.compile(r"^\*\* (TEST )?BUILD FAILED \*\*"),               "build failed"),
    (re.compile(r"^Test Suite '(All|Selected) tests' started"),   "build done, testing started"),
)
FIRST_CASE:      re.Pattern[str]     = re.compile(r"^Test [Cc]ase '.*' started")
SAFE_NAME:       re.Pattern[str]     = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_/ .,-]*$")
FAILURE_MARKERS: tuple[str, ...]     = (" error: ", "** BUILD FAILED **", "** TEST FAILED **", "✘", "' failed (")
WARNING_MARKER:  str                 = " warning: "
# XCTest: Test Case '-[FXIsoscopeUITests.StatesUITests testFirstRun]' passed (19.078 seconds).
# in parallel: Test case 'StatesUITests.testFirstRun()' passed on 'Clone 1 of iPhone 18 Pro - …' (4.113 seconds)
XCTEST_CASE:     re.Pattern[str]     = re.compile(
    r"Test [Cc]ase '(?:-\[(?:\w+\.)?(\w+) (\w+)\]|(\w+)\.(\w+)\(\))' (?:passed|failed|skipped)"
    r"(?: on '[^']*')? \((\d+(?:\.\d+)?) seconds\)")
UNIT_TARGET:     str                 = "FXIsoscopeTests"
UI_TARGET:       str                 = "FXIsoscopeUITests"
# the biggest UI classes, about half the UI tests; ui-2 is every other class, so a new one is never missed
UI_FIRST_HALF:   tuple[str, ...]     = ("WindowListUITests", "AgentUITests", "TranscriptFollowUITests")
# runs alone on the iPad (it skips itself on the iPhone), so neither half runs it
IPAD_CLASS:      str                 = "IPadLayoutUITests"
IPAD_DEVICE:     str                 = "iPad Air 11"
# the xcode-27 runner image's name for the same iPad
IPAD_RUNNER_DEVICE: str              = "iPad Air 11-inch (M4)"
# a GitHub Actions run: the runner is the only build tool, so it skips the build queue; the runs are unsigned
RUNNER_ENV:      str                 = "GITHUB_ACTIONS"
# the steps a GitHub run's own workflow steps do one by one (--step), so each shows its own time and output
RUNNER_STEPS:    tuple[str, ...]     = ("project", "boot", "simulator", "machine", "generic-build", "trim-devices",
                                          "trim-runtimes")
# the simulators the runner keeps (011909): the suites' iPhone and the ipad class's iPad, on the latest iOS runtime
TRIM_KEEP_DEVICES: tuple[str, ...]   = (DEFAULT_DEVICE, IPAD_RUNNER_DEVICE)
IOS_PLATFORM:    str                 = "com.apple.platform.iphonesimulator"
# each delete's limit, and the step's budget for starting more
TRIM_CALL_TIMEOUT: int               = 60
# each trim step's budget, under its own step limit (2 and 3 min) so no delete is cut off partway
TRIM_DEVICES_BUDGET:  Seconds        = 100.0
TRIM_RUNTIMES_BUDGET: Seconds        = 150.0
# the runner's hang hunt (011909): a sample of the machine's load every SAMPLE_EVERY, and after SILENCE_SAMPLE_AFTER of no
# xcodebuild output one `sample` of its stack for SAMPLE_SECONDS; the generic build has no simulator to boot
SAMPLE_EVERY:        Seconds         = 30.0
SILENCE_SAMPLE_AFTER: Seconds        = 120.0
SAMPLE_SECONDS:  int                 = 5
# each load command's limit, and the stack sample's (SAMPLE_SECONDS of sampling, then its write); a sample is skipped when the
# deadline is nearer than its worst case, so the script's own timeout message and log always come first
LOAD_TIMEOUT:    Seconds             = 10.0
SAMPLE_TIMEOUT:  Seconds             = 15.0
SAMPLE_FILE:     str                 = "build/xcodebuild.sample.txt"
# 125700: the test host's own stack, sampled beside xcodebuild's (a blocked app also shows 0 % CPU)
APP_SAMPLE_NAME: str                 = "FXIsoscope.sample.txt"
APP_PGREP:       tuple[str, ...]     = ("pgrep", "-f", "FXIsoscope.app/FXIsoscope")
GENERIC_DESTINATION: str             = "generic/platform=iOS Simulator"
MACHINE_COMMANDS: tuple[tuple[str, ...], ...] = (
    ("sysctl", "hw.ncpu", "hw.memsize"),
    ("vm_stat",),
    ("sysctl", "vm.swapusage"),
    ("top", "-l", "1", "-n", "15", "-o", "mem"),
    ("df", "-h"),
)
# vm_stat's paging counters: a rise in the swap or the page-outs between two samples shows memory starvation
# (free memory alone proves nothing on macOS, where spare memory holds the file cache)
VM_COUNTERS:     tuple[str, ...]     = ("Pageins", "Pageouts", "Swapins", "Swapouts")
VM_LAST:         dict[str, int]      = {}
LOAD_COMMANDS:   tuple[tuple[str, ...], ...] = (
    ("top", "-l", "1", "-n", "10", "-o", "mem"),
    ("memory_pressure",),
    ("ps", "-Ao", "pid,pcpu,rss,etime,comm", "-r"),
    ("ps", "-Ao", "pid,pcpu,rss,etime,comm", "-m"),
)
# services of the simulator's iOS that unit tests never use: on the 7 GB runner the run 52238001904 had no memory left
# and a load of 500 with the tests step silent, so a runner run switches these off once the simulator has booted
QUIET_SERVICES:  tuple[str, ...]     = ("com.apple.amsengagementd", "com.apple.promotedcontentd",
                                        "com.apple.amsondevicestoraged", "com.apple.passd",
                                        "com.apple.mediaanalysisd", "com.apple.photoanalysisd")
QUIET_TIMEOUT:   int                 = 20
# 022421: services no isoscope suite uses (none of them the app's Live Activities, widget, maps, location or geocoding),
# written into the disabled.plist before the boot for every suite, UI and iPad too; a label the runtime lacks is harmless.
# The first run's `phase:` line and process count show whether one was needed after all.
QUIET_BEFORE_BOOT: tuple[str, ...]   = ("com.apple.maild", "com.apple.mobilemail", "com.apple.healthd",
                                        "com.apple.siriactionsd", "com.apple.siriinferenced",
                                        "com.apple.ScreenTimeAgent", "com.apple.calaccessd", "com.apple.parsecd",
                                        "com.apple.spotlightknowledged", "com.apple.passbook.PassbookUIService",
                                        "com.apple.familycircled", "com.apple.BackgroundShortcutRunner")
# the runner's kept log of run 52258386690 (011909) shows about 100 iOS simulator processes of 100 to 380 MB each: the
# calendar, health, fitness, mail, widget, Siri, Screen Time, maps and location services, and the simulator's Spotlight.
# The unit tests host the app alone, so for the unit suite every launchd job of the simulator whose label holds one of
# these is removed. Not chronod, widget, maps or routined: the app has Live Activities, a widget extension, location and
# geocoding, which those serve. The UI and iPad suites get the same removal: on the runner they ran at a load of 561 with 218
# simulator processes (run 52314123182, each tap 3 to 8 s), and none of these jobs is one the app's screens use (020350)
QUIET_PATTERNS:  tuple[str, ...]     = ("maild", "icloudmail", "health", "fitness",
                                        "siriactionsd", "siriinference", "screentime",
                                        "calaccessd", "mobilecal", "parsecd", "spotlight", "passbook", "familycircle",
                                        "backgroundshortcutrunner", "mediaanalysisd", "photoanalysisd", "amsengagementd",
                                        "promotedcontentd", "amsondevicestoraged", "reminders", "mirrored")
# a label with one of these is never removed: the springboard and the test host need them
# sleepd and assistantd too: SpringBoard spins without them (Tech Lead, 011909)
QUIET_KEEP:      tuple[str, ...]     = ("springboard", "backboard", "testmanager", "xctest", "au.fjcp", "runningboard",
                                        "sleepd", "assistantd")
# item 1: these go into the device's disabled.plist before its boot, so launchd never starts them
DEVICES_DIR:     Path                = Path.home() / "Library/Developer/CoreSimulator/Devices"
DISABLED_PLIST:  str                 = "data/var/db/com.apple.xpc.launchd/disabled.plist"
POSTERBOARD:     str                 = "com.apple.PosterBoard"
# written by the wait step when the boot has finished, so each load sample says how long after the boot it is
BOOTED_AT_FILE:  str                 = "build/booted-at"
PROJECTLESS_STEPS: tuple[str, ...]   = ("machine", "trim-devices", "trim-runtimes", "boot", "simulator")
# the run's root, which the samples read BOOTED_AT_FILE under: set by the run, so the sample and the wait step agree
SAMPLE_ROOT:     Path                = Path()
NO_XCTESTRUN_CODE: int               = 74
LOAD_LINES:      int                 = 25
# vm_stat, sysctl and ps: the calls memory_sample makes besides LOAD_COMMANDS
MEMORY_CALLS:    int                 = 3
# the runner has 3 CPUs and 7 GB: its first diagnostic run (011909) showed a load of 77 and no memory left, so xcodebuild
# runs fewer jobs at once, and the build with no simulator makes arm64 only (a generic destination builds every arch)
RUNNER_JOBS:     str                 = "2"
# no index store (nothing reads it on a runner), no macro prompt, and the plugin check skipped
RUNNER_ARGS:     tuple[str, ...]     = ("-jobs", RUNNER_JOBS, "CODE_SIGNING_ALLOWED=NO", "-skipPackagePluginValidation",
                                          "-skipMacroValidation", "COMPILER_INDEX_STORE_ENABLE=NO")
GENERIC_ARGS:    tuple[str, ...]     = ("ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO")
# the tests step only printed "Resolve Package Graph" for 5 min on the loaded runner (run 52231111130); the build for
# testing has resolved the packages already, so the tests step neither resolves nor looks for updates
# (-onlyUsePackageVersionsFromResolvedFile needs a Package.resolved, which the repo does not commit, so the generic build,
# which makes it, never gets these)
NO_RESOLVE_ARGS: tuple[str, ...]     = ("-disableAutomaticPackageResolution", "-skipPackageUpdates",
                                          "-onlyUsePackageVersionsFromResolvedFile")
RESOLVED_ACTIONS: tuple[str, ...]    = ("build-for-testing", "test-without-building")
# how long run_watched waits for a sample still being taken when the run ends, so its output still reaches the log
SAMPLER_JOIN:    Seconds             = 5.0
# the whole UI suite outlives the tool call's 30-minute wait, so these are refused
WHOLE_SUITES:    tuple[str, ...]     = ("ui", "all")
WHOLE_REFUSAL:   str                 = "the UI suite runs in two halves: `ui-1`, then `ui-2`"
# the ways-of-working release's build queue, an executable on PATH; a build takes a heavy slot (size 2), a test run a light one (size 1)
BUILD_QUEUE:     str                 = "build-queue"
HEAVY:           int                 = 2
LIGHT:           int                 = 1
# builds take the heavy slot; every test run takes one light slot, even when it builds first (070616)
BUILD_ACTIONS:   tuple[str, ...]     = ("build", "build-for-testing", PREVIEW)
PRIORITIES:      tuple[str, ...]     = ("immediate", "top", "high", "medium", "low", "none")
# one simulator run at a time on the Mac: runs of every worktree share the simulators and load the Mac (a load average of
# 700-880 with two runs, 150927). A fixed path, because each agent's TMPDIR differs.
SIMULATOR_LOCK:  Path                = Path("/tmp/fx-isoscope-simulator.lock")
LOCK_POLL:       float               = 5.0
# one item, or every item a build covers (the queue board lists them all), or none
ITEM_ID:         re.Pattern[str]     = re.compile(r"\d{6}(?:,\d{6})*|none")
# set in the copy of this script that `build-queue run` starts: that copy holds the slot
IN_SLOT:         str                 = "XCODE_TEST_IN_SLOT"
# under MICA the group's KILL comes 3 s after its TERM
QUEUE_STOP_GRACE: int                = 2
STOP_SIGNALS:    tuple[signal.Signals, ...] = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)
QUEUE_ERR_CODE:  int                 = 4
NO_ITEM_CODE:    int                 = 2


@dataclass(frozen=True)
class Suite:
    targets: tuple[str, ...]
    skips:   tuple[str, ...] = ()
    half:    bool            = False
    # the simulator a suite that needs its own runs on: here, and on the runner image (which names it differently)
    device:        str | None = None
    runner_device: str | None = None


SUITES: dict[str, Suite] = {
    "unit": Suite(targets=(UNIT_TARGET,)),
    "ui-1": Suite(targets=tuple(f"{UI_TARGET}/{name}" for name in UI_FIRST_HALF), half=True),
    "ui-2": Suite(targets=(UI_TARGET,), skips=tuple(f"{UI_TARGET}/{name}" for name in (*UI_FIRST_HALF, IPAD_CLASS)),
                  half=True),
    "ipad": Suite(targets=(f"{UI_TARGET}/{IPAD_CLASS}",), device=IPAD_DEVICE,
                  runner_device=IPAD_RUNNER_DEVICE),
}
DEFAULT_SUITE: str = "unit"


def main() -> int:
    run = XcodeRun.from_argv(sys.argv[1:])
    if not (run.root / "project.yml").is_file():
        print(f"error: no project.yml in {run.root}")
        return 2
    if run.on_github:
        if refusal := run.github_refusal():
            print(f"refused: {refusal}")
            return REFUSED_EXIT
        return GitHubRun.from_root(run.root, run.suite or DEFAULT_SUITE, run.targets[0] if run.suite is None else "").execute()
    if not run.projectless and not (scopekit := run.root.parent / SCOPEKIT).is_dir():
        print(f"error: no {SCOPEKIT} beside the checkout ({scopekit}), which project.yml reaches by ../{SCOPEKIT}; "
              f"for a worktree, link it: {WORKTREES}/{SCOPEKIT} -> ../../{SCOPEKIT}; nothing was built")
        return 2
    if run.action == PREVIEW_STOP:
        return stop_preview()
    if run.step:
        return run.setup_step()
    if run.item is None and not run.runner:
        print("error: name the backlog item the run is for (`item`: its 6-digit id, a comma-separated list, or "
              "`none`), so the build tool can queue it; nothing was built")
        return NO_ITEM_CODE
    if IN_SLOT not in os.environ and not run.runner:
        return through_build_queue(run)
    if (queued := queued_since()) is not None:
        print(f"waited {max(0, round(time.time() - queued))} s for the build slot (it counts against the tool call's "
              f"{RUN_TIMEOUT // 60} min)")
    for signum in STOP_SIGNALS:
        signal.signal(signum, stop)
    if not run.projectless and not (run.root / PROJECT).is_dir() and (code := generate_project(run.root)) != 0:
        return code
    return run.execute()


def stop(signum: int, _frame: object) -> None:
    """
    A kill becomes an exit, so xcodebuild is killed with us and the simulators are still shut down.

    Later signals are ignored: MICA TERMs the whole group, and a second exit would cut off the shutdown.
    """
    for ignored in STOP_SIGNALS:
        signal.signal(ignored, signal.SIG_IGN)
    raise SystemExit(128 + signum)


def queued_since() -> float | None:
    """
    When the first copy of the script began (the marker's value), or None outside a queued run.
    """
    try:
        return float(os.environ[IN_SLOT])
    except (KeyError, ValueError):
        return None


def no_scene_failure(code: int, log: str) -> bool:
    """
    True when a test run failed because the hosted app had no window scene (not a crash, not a timeout).
    """
    return code not in (0, CRASHED_CODE, TIMED_OUT_CODE) and NO_SCENE in log


def rerun_for_no_scene(code: int, log: str, took: Seconds, left: Seconds) -> bool:
    """
    True when a no-scene failure is worth one rerun on a fresh simulator: `left` seconds hold another run as long as
    the first (`took`).
    """
    return no_scene_failure(code, log) and left >= took


def runner_hung_failure(code: int, log: str) -> bool:
    """
    True when a test run failed because the test runner never connected (not a crash, not a timeout).
    """
    return code not in (0, CRASHED_CODE, TIMED_OUT_CODE) and RUNNER_HUNG in log


def rerun_for_hang(code: int, log: str, took: Seconds, left: Seconds) -> bool:
    """
    True when a hung test runner is worth one rerun on the same simulator: `left` seconds hold another run as long as
    the first (`took`).
    """
    return runner_hung_failure(code, log) and left >= took


def run_deadline(started: Seconds) -> Seconds:
    """
    The monotonic time the tool call's limit comes, for a run that started at `started` (monotonic): a wait for the
    slot counts against it.
    """
    # a run outside the queue (GitHub) counts from the script's own start, so the setup before xcodebuild counts too
    began = queued_since() or SCRIPT_STARTED
    return started + (began + RUN_TIMEOUT - time.time())


def queue_argv(run: XcodeRun, queue: str) -> list[str]:
    """
    The `build-queue run` command line for `run`. The priority is passed only when the caller gave one; otherwise the
    build queue takes the item's own priority from the backlog.
    """
    priority = ["--priority", run.priority] if run.priority else []
    size = HEAVY if run.action in BUILD_ACTIONS else LIGHT
    return [queue, "--command", "run", "--item", str(run.item),
            "--size", str(size), *priority, "--minutes", str(RUN_TIMEOUT // 60 + 1),
            "--run", run.label, "--",
            sys.executable, "-E", "-s", str(Path(__file__).resolve()), *sys.argv[1:]]


def through_build_queue(run: XcodeRun) -> int:
    """
    Only the build tool builds: run this script again inside `build-queue run`, which waits for its slot, passes
    the output and exit code through, and frees the slot when the run ends.
    """
    if (queue := shutil.which(BUILD_QUEUE)) is None:
        print(f"error: the build queue (`{BUILD_QUEUE}`) is not on PATH, so the run cannot be queued; "
              f"nothing was built")
        return QUEUE_ERR_CODE
    for signum in STOP_SIGNALS:
        signal.signal(signum, stop)
    # build-queue finds the macrospace and the caller's address from these; MICA sets them for every script
    env  = {**os.environ, IN_SLOT: str(time.time()),
            "MICA_MICROSPACE_ROOT": os.environ.get("MICA_MICROSPACE_ROOT") or str(WORKSPACE_ROOT)}
    argv = queue_argv(run, queue)
    proc = subprocess.Popen(argv, cwd=WORKSPACE_ROOT, env=env)
    try:
        code = proc.wait()
        # killed by a signal, a code the shell would show as 128 + n
        return 128 - code if code < 0 else code
    finally:
        # a kill of this script ends the run inside the tool, which frees the slot
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=QUEUE_STOP_GRACE)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


def generate_project(root: Path) -> int:
    proc = subprocess.run(["scripts/make-project", "--no-open"], cwd=root,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    print(proc.stdout)
    return proc.returncode


@dataclass
class XcodeRun:
    action:   str
    targets:  tuple[str, ...]
    device:   str
    # a preview's FX_DEMO_SCREEN
    screen:   str | None       = None
    parallel: int | None       = None
    skips:    tuple[str, ...]  = ()
    # the UI half this run is, for the rebalance line
    half:     str | None       = None
    # the suite's name (unit, ui-1, ui-2), for the claim's label; None for --only
    suite:    str | None       = None
    # None when no item was given: main refuses the run
    item:     ItemID | None    = None
    priority: Priority | None  = None
    # a GitHub Actions run: no build queue, unsigned
    runner:   bool             = False
    # a runner's setup step (project, simulator) instead of an xcodebuild run
    step:     str | None       = None
    # a test run goes to GitHub only when `local` is false; true (the default until the switch to the public repo) is the old path, in a build-queue slot on this Mac
    local:    bool             = False
    # --device or --parallel was given, which only a local run can honour
    tuned:    bool             = False
    # the checkout built: the main one, or a worktree's
    root:     Path             = field(default_factory=lambda: WORKSPACE_ROOT)
    # how long the last xcodebuild took, for the no-scene rerun's time check
    took:     Seconds          = field(default=0.0, init=False)

    @property
    def label(self) -> str:
        """
        The short command label the build tool records beside the item (it cuts it at 80 characters).
        """
        return " ".join(["xcode-test", self.action, *filter(None, [self.screen or self.suite or ",".join(self.targets)])])

    @classmethod
    def from_argv(cls, argv: list[str]) -> Self:
        parser = argparse.ArgumentParser(description="build or test fx-isoscope on the simulator")
        parser.add_argument("--action",   default="test", choices=ACTIONS)
        # ui and all are accepted only to be refused with the halves named
        parser.add_argument("--suite",    default=None, choices=[*SUITES, *WHOLE_SUITES])
        parser.add_argument("--only",     default=None)
        parser.add_argument("--parallel", default=None)
        parser.add_argument("--device",   default=None)
        parser.add_argument("--screen",   default=None)
        parser.add_argument("--item",     default=None)
        parser.add_argument("--priority", default=None, choices=PRIORITIES)
        parser.add_argument("--worktree", default=None)
        parser.add_argument("--runner",   action="store_true")
        parser.add_argument("--step",     default=None, choices=RUNNER_STEPS)
        parser.add_argument("--limit",    default=None, type=int)
        parser.add_argument("--local",    default="true", choices=["true", "false"])
        args = parser.parse_args(argv)
        if args.runner and os.environ.get(RUNNER_ENV) != "true":
            parser.error(f"--runner is for GitHub Actions only ({RUNNER_ENV} is not true): a local run goes through the build queue")
        if args.step and not args.runner:
            parser.error("--step is for a GitHub run's own workflow steps: give --runner")
        if args.limit is not None:
            if not args.runner:
                parser.error("--limit is for a GitHub run's own workflow steps: give --runner")
            if args.limit < 1:
                parser.error("--limit is a number of minutes, 1 or more")
            # a shorter run limit for this script's run: the kill message and the heartbeat's log come before the step's own
            global RUN_TIMEOUT
            RUN_TIMEOUT = args.limit * 60
        if args.runner and args.worktree:
            parser.error("--runner builds the checkout it runs in: give no --worktree")
        root = WORKSPACE_ROOT
        if args.worktree is not None:
            if not WORKTREE_NAME.match(args.worktree):
                parser.error("--worktree is an extra engineer's worktree, by name: engineer-2, …, or an item's, bli-093928-engineer")
            if (found := worktree_root(args.worktree)) is None:
                parser.error(f"--worktree {args.worktree}: no git worktree of this repo at {WORKTREES}/{args.worktree}/")
            root = found
        if args.item is not None and not ITEM_ID.fullmatch(args.item):
            parser.error("--item is a backlog item's 6-digit id, several comma separated with no spaces, or none")
        item = args.item
        for name, value in (("--only", args.only), ("--device", args.device)):
            if value and not SAFE_NAME.match(value):
                parser.error(f"{name} must be a plain name, not another flag")
        # a runner's build-for-testing takes --suite or --only only to name its simulator
        if (args.only or args.suite or args.parallel) and args.action not in TESTING and not (
                args.runner and args.action == "build-for-testing"):
            parser.error("--suite, --only and --parallel apply to the actions that run tests")
        if args.action == PREVIEW and not (args.screen and SCREEN_NAME.match(args.screen)):
            parser.error("--screen is required for preview: an FX_DEMO_SCREEN value, a plain name")
        if args.screen and args.action != PREVIEW:
            parser.error("--screen applies to the preview action")
        if args.device and args.device == PREVIEW_DEVICE:
            parser.error(f"--device {PREVIEW_DEVICE} is the preview's simulator, which no test run touches")
        if args.suite in WHOLE_SUITES:
            parser.error(WHOLE_REFUSAL)
        if args.only and args.suite:
            parser.error("--only names its own tests: give it or --suite, not both")
        if args.parallel and not (args.parallel.isdigit() and 1 <= int(args.parallel) <= 8):
            parser.error("--parallel must be a number of simulators from 1 to 8")
        suite_device = None
        if args.suite in SUITES:
            named = SUITES[args.suite]
            suite_device = (named.runner_device if args.runner else named.device)
            if suite_device and args.device:
                parser.error(f"--suite {args.suite} runs on {suite_device}: give no --device")
        if args.only:
            # the iPad class skips itself on an iPhone (a green run that tested nothing, 020350): it gets the iPad's simulator
            on_ipad = [target.split("/")[1:2] == [IPAD_CLASS] for target in args.only.split(",")]
            if any(on_ipad) and not all(on_ipad):
                parser.error(f"--only names {IPAD_CLASS} with other classes: they need different simulators, so run it alone")
            if all(on_ipad):
                suite_device = SUITES["ipad"].runner_device if args.runner else SUITES["ipad"].device
        device   = args.device or suite_device or (f"{TEST_DEVICE}{args.worktree}" if args.worktree and args.action in TESTING
                                                    else DEFAULT_DEVICE)
        parallel = int(args.parallel) if args.parallel else None
        local    = args.local == "true"
        tuned    = bool(args.device or args.parallel)
        if args.action == PREVIEW:
            return cls(action=args.action, targets=(), device=PREVIEW_DEVICE, screen=args.screen, item=item, priority=args.priority,
                       root=root)
        # a runner's build-for-testing builds only the targets its --only or suite names (-only-testing), like its test run
        if args.action not in TESTING and not (args.runner and args.action == "build-for-testing"):
            return cls(action=args.action, targets=(), device=device, item=item, priority=args.priority, root=root,
                       runner=args.runner, step=args.step)
        if args.only:
            return cls(action=args.action, targets=tuple(args.only.split(",")), device=device, parallel=parallel, item=item, priority=args.priority,
                       root=root, runner=args.runner, local=local, tuned=tuned, step=args.step)
        name  = args.suite or DEFAULT_SUITE
        suite = SUITES[name]
        return cls(action=args.action, targets=suite.targets, skips=suite.skips, device=device, parallel=parallel,
                   half=name if suite.half else None, suite=name, item=item, priority=args.priority, root=root,
                   runner=args.runner, local=local, tuned=tuned, step=args.step)

    @property
    def testing(self) -> bool:
        return self.action in TESTING

    @property
    def on_github(self) -> bool:
        return self.action == "test" and not (self.local or self.runner)

    def github_refusal(self) -> str | None:
        if self.tuned:
            return "the GitHub run takes the suite's own simulator and runs one at a time: for --device or --parallel leave local true"
        return None

    @property
    def xctestrun(self) -> Path | None:
        """
        The `.xctestrun` the build for testing left, which a runner's tests run from alone: no project is opened and no
        package resolved. None for any other run, and when the build left none.
        """
        if not (self.runner and self.action == "test-without-building"):
            return None
        return next(iter(sorted((self.root / DERIVED_DATA / "Build/Products").glob("*.xctestrun"))), None)

    def to_argv(self) -> list[str]:
        testing = self.testing
        xctestrun = self.xctestrun
        return ["xcodebuild", "build" if self.action == PREVIEW else self.action,
                *(["-xctestrun", str(xctestrun)] if xctestrun else ["-project", PROJECT, "-scheme", SCHEME]),
                "-destination",     GENERIC_DESTINATION if self.step == "generic-build" else f"platform=iOS Simulator,name={self.device}",
                *([] if xctestrun else ["-derivedDataPath", DERIVED_DATA]),
                *(["-resultBundlePath", RESULT_BUNDLE] if testing else []),
                *(["-test-timeouts-enabled", "YES",
                   "-default-test-execution-time-allowance", str(TEST_ALLOWANCE)] if testing else []),
                # after a failure its sysdiagnose timed out at 600 s, so one failing run took 15 min
                *(["-collect-test-diagnostics", "never"] if testing else []),
                *(["-parallel-testing-enabled", "YES",
                   "-parallel-testing-worker-count", str(self.parallel)] if testing and self.parallel else []),
                *(f"-only-testing:{target}" for target in self.targets),
                *(f"-skip-testing:{skip}" for skip in self.skips),
                *(GENERIC_ARGS if self.step == "generic-build" else ()),
                *(RUNNER_ARGS if self.runner else ()),
                *(NO_RESOLVE_ARGS if self.runner and not xctestrun and self.step != "generic-build" and self.action in RESOLVED_ACTIONS else ()),
                *(["-parallel-testing-enabled", "NO"] if self.runner and testing and not self.parallel else [])]

    def setup_step(self) -> int:
        """
        One setup part of a GitHub run, as its own workflow step: the project, the machine's size, a build with no
        simulator, or the simulator booted and ready.
        """
        if self.step == "project":
            print("phase: generating the project", flush=True)
            return generate_project(self.root)
        if self.step == "machine":
            return self.machine_size()
        if self.step == "trim-devices":
            return trim_devices()
        if self.step == "trim-runtimes":
            return trim_runtimes()
        if self.step == "generic-build":
            print("phase: building with no simulator", flush=True)
            return self.run_xcodebuild()
        if self.step == "boot":
            print(f"phase: starting the simulator {self.device}, to finish booting while the next step builds", flush=True)
            return start_boot(self.device)
        started = time.perf_counter()
        print(f"phase: waiting for the simulator {self.device} to finish booting", flush=True)
        if silence_posterboard(self.device) is False:
            return SIMULATOR_NOT_READY_CODE
        booted_at = time.perf_counter()
        mark = self.root / BOOTED_AT_FILE
        mark.parent.mkdir(parents=True, exist_ok=True)
        mark.write_text(str(time.time()), encoding="utf-8")
        print(f"phase: booted in {round(booted_at - started)} s", flush=True)
        quiet_services(self.device, started + BOOT_WAIT, patterns=True)
        print(f"phase: services took {round(time.perf_counter() - booted_at)} s", flush=True)
        print(f"phase: simulator ready ({self.device}) after {round(time.perf_counter() - started)} s", flush=True)
        return 0

    @property
    def projectless(self) -> bool:
        """
        Whether the step needs no project: the tests job has none (no XcodeGen, no scopekit beside it), so its machine,
        trim, boot and wait steps and its tests must not generate one (run 52273095057 died at the boot step on that).
        """
        return self.runner_tests or (self.runner and self.step in PROJECTLESS_STEPS)

    @property
    def runner_tests(self) -> bool:
        """
        Whether this is a runner's tests from the build's files alone (no project is needed).
        """
        return self.runner and self.action == "test-without-building" and not self.step

    def machine_size(self) -> int:
        """
        Print the runner's CPUs, memory and disk, and start the log with them: GitHub's set-up names only the image.
        """
        image = f"image: {os.environ.get('ImageOS', '?')} {os.environ.get('ImageVersion', '?')}\n"
        text = "== the runner's machine ==\n" + image + "".join(capture(argv) for argv in MACHINE_COMMANDS)
        print(text, flush=True)
        append_log(self.root, text)
        return 0

    def execute(self) -> int:
        if self.testing:
            with simulator_lock():
                return self.execute_locked()
        return self.execute_locked()

    def execute_locked(self) -> int:
        global SAMPLE_ROOT
        SAMPLE_ROOT = self.root
        if self.action == PREVIEW:
            return self.preview()
        if not self.testing:
            return self.run_xcodebuild()
        if self.runner_tests and self.xctestrun is None:
            print(f"error: the build left no .xctestrun under {DERIVED_DATA}/Build/Products, so the tests have nothing to run from")
            return NO_XCTESTRUN_CODE
        if not self.runner and not dyld_cache_present():
            print(f"error: the simulator's shared library cache is gone ({DYLD_CACHE}/ is empty), so SpringBoard "
                  f"would crash again and again; no simulator was booted: {REPAIR}")
            return CACHE_GONE_CODE
        # from before the boot, so a crash while it boots counts too
        watch = CrashWatch.from_now()
        # each booted simulator keeps ~80 iOS processes runnable: one left on for hours took the load to 245
        if self.device.startswith(TEST_DEVICE) and device_udid(self.device, TEST_TYPE) is None:
            print(f"error: could not make the simulator {self.device} ({TEST_TYPE}); nothing was run")
            return TEST_DEVICE_FAILED
        if silence_posterboard(self.device) is False:
            shut_down(self.device, self.parallel)
            delete_test_device(self.device)
            return SIMULATOR_NOT_READY_CODE
        if self.runner:
            print(f"phase: simulator ready ({self.device})", flush=True)
        try:
            code = self.run_xcodebuild(watch)
            log = (self.root / LOG_FILE).read_text(encoding="utf-8", errors="replace")
            if no_scene_failure(code, log):
                left = run_deadline(time.monotonic()) - time.monotonic()
                if not rerun_for_no_scene(code, log, self.took, left):
                    print("no retry: not enough time left")
                    return code
                print(f"retrying once on a fresh simulator: the hosted app had no window scene (device {self.device})")
                shut_down(self.device, self.parallel)
                silence_posterboard(self.device)
                return self.run_xcodebuild(CrashWatch.from_now())
            if runner_hung_failure(code, log):
                left = run_deadline(time.monotonic()) - time.monotonic()
                if not rerun_for_hang(code, log, self.took, left):
                    print("no retry: not enough time left")
                    return code
                print(f"retrying once on the same simulator: the test runner hung before connecting (device {self.device})")
                return self.run_xcodebuild(CrashWatch.from_now())
            return code
        finally:
            shut_down(self.device, self.parallel)
            delete_test_device(self.device)

    def preview(self) -> int:
        """
        Build, then install and launch in FX Preview and leave it booted: the one run that keeps a simulator up.
        """
        if not dyld_cache_present():
            print(f"error: the simulator's shared library cache is gone ({DYLD_CACHE}/ is empty), so SpringBoard "
                  f"would crash again and again; no simulator was booted: {REPAIR}")
            return CACHE_GONE_CODE
        if (udid := preview_udid()) is None:
            print(f"error: could not make the simulator {PREVIEW_DEVICE} ({PREVIEW_TYPE}); nothing was built")
            return PREVIEW_FAILED
        if (code := self.run_xcodebuild()) != 0:
            return code
        apps = sorted((self.root / DERIVED_DATA).glob(APP_GLOB))
        if not apps:
            print(f"error: the build left no app at {DERIVED_DATA}/{APP_GLOB}")
            return PREVIEW_FAILED
        return launch_preview(udid, apps[0], self.screen or "")

    def run_xcodebuild(self, watch: CrashWatch | None = None) -> int:
        # a failed run still leaves its result bundle, and the next run refuses to overwrite it
        shutil.rmtree(self.root / RESULT_BUNDLE, ignore_errors=True)
        started = time.monotonic()
        if self.runner:
            print(f"phase: xcodebuild {self.action} started", flush=True)
        runlog = RunLog(self.root, self.root / SAMPLE_FILE)
        if self.runner:
            # one log for the run's steps, so the machine's size and an earlier build stay beside this one
            append_log(self.root, f"== {self.step or self.action} ==")
        # a send-back of the item stops the run (034138); a run outside a queued slot counts from now
        sent_back = SentBack(since=queued_since() or time.time())
        output, code = run_watched(self.to_argv(), self.root, run_deadline(started), watch, echo=self.runner,
                                   runlog=runlog if self.runner else None, sent_back=sent_back)
        if self.runner:
            runlog.finish(output)
        else:
            log = self.root / LOG_FILE
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text(output, encoding="utf-8")
        self.took = time.monotonic() - started
        print(Report(argv=self.to_argv(), code=code, output=output, elapsed=self.took, half=self.half).to_text())
        return code


def worktree_root(name: str) -> Path | None:
    """
    The worktree's checkout when git lists it as a worktree of this repo at worktrees/<name>/, else None.
    """
    path = WORKSPACE_ROOT / WORKTREES / name
    if path.is_symlink():
        return None
    proc = subprocess.run(["git", "worktree", "list", "--porcelain"], cwd=WORKSPACE_ROOT, capture_output=True,
                          text=True, errors="replace")
    if proc.returncode != 0:
        return None
    listed = {Path(line.removeprefix("worktree ")).resolve()
              for line in proc.stdout.splitlines() if line.startswith("worktree ")}
    return path if path.resolve() in listed else None


def preview_udid() -> UDID | None:
    return device_udid(PREVIEW_DEVICE, PREVIEW_TYPE)


def device_udid(device: str, device_type: str) -> UDID | None:
    """
    The simulator's UDID by name, made with simctl create on first use.
    """
    for udid, name in all_devices().items():
        if name == device:
            return udid
    code, out = simctl_checked("create", device, device_type)
    # simctl says "No runtime specified, using ..." on stderr; the UDID is the last line
    lines = out.strip().splitlines()
    return lines[-1].strip() if code == 0 and lines else None


def launch_preview(udid: UDID, app: Path, screen: str) -> int:
    """
    Boot (if down), install over any earlier build, launch in demo mode on the screen, open the Simulator window.
    A relaunch replaces the running app; the simulator stays up when this script ends.
    """
    if udid not in booted():
        simctl("boot", udid)
        simctl("bootstatus", udid, "-b")
    silence_posterboard(PREVIEW_DEVICE)
    env = {**os.environ, "SIMCTL_CHILD_FX_DEMO": "1", "SIMCTL_CHILD_FX_DEMO_SCREEN": screen}
    steps: list[tuple[str, ...]] = [("install", udid, str(app)),
                                    ("launch", "--terminate-running-process", udid, BUNDLE_ID)]
    for step in steps:
        code, out = simctl_checked(*step, env=env)
        if code != 0:
            print(f"error: simctl {step[0]} failed (exit {code}): {' '.join(out.split())}")
            return PREVIEW_FAILED
    subprocess.run(["open", "-a", "Simulator", "--args", "-CurrentDeviceUDID", udid], capture_output=True)
    print(f"preview open: {BUNDLE_ID} on the screen {screen}, in the simulator {PREVIEW_DEVICE} ({udid}); it keeps "
          f"running until `preview-stop` or the next preview")
    return 0


def stop_preview() -> int:
    """
    Shut FX Preview down, and nothing else.
    """
    ours = [udid for udid, name in booted().items() if name == PREVIEW_DEVICE]
    for udid in ours:
        simctl("shutdown", udid)
    print(f"preview stopped: {PREVIEW_DEVICE} shut down" if ours else f"no preview open: {PREVIEW_DEVICE} is not booted")
    return 0


def dyld_cache_present() -> bool:
    try:
        return any(DYLD_CACHE.iterdir())
    except OSError:
        return False


def capture(argv: tuple[str, ...], timeout: Seconds = LOAD_TIMEOUT) -> str:
    """
    The output of one diagnostic command, or a line saying why there is none.
    """
    try:
        done = subprocess.run(argv, capture_output=True, text=True, errors="replace", timeout=timeout, check=False)
    except (OSError, subprocess.SubprocessError) as why:
        return f"$ {' '.join(argv)}\n(no output: {why})\n"
    return f"$ {' '.join(argv)}\n{done.stdout}{done.stderr}"


def append_log(root: Path, text: str) -> None:
    if not text:
        return
    log = root / LOG_FILE
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("a", encoding="utf-8") as out:
        out.write(text if text.endswith("\n") else text + "\n")


def vm_counts(vm_stat: str) -> dict[str, int]:
    """
    The paging counters in a `vm_stat` listing (`Swapouts:   123.`).
    """
    found: dict[str, int] = {}
    for line in vm_stat.splitlines():
        name, _, value = line.partition(":")
        if name.strip() in VM_COUNTERS and (digits := value.strip().rstrip(".")).isdigit():
            found[name.strip()] = int(digits)
    return found


def memory_sample() -> str:
    """
    The swap in use, and how far each paging counter has moved since the last sample.
    """
    counts = vm_counts(capture(("vm_stat",)))
    swap   = capture(("sysctl", "vm.swapusage")).splitlines()[1:2]
    moved  = " ".join(f"{name.lower()} +{value - VM_LAST[name]}" for name, value in counts.items() if name in VM_LAST)
    VM_LAST.update(counts)
    procs  = sum("/CoreSimulator/" in line for line in capture(("ps", "-Ao", "comm")).splitlines())
    return ("== memory ==\n" + "\n".join(swap) + f"\nsince the last sample: {moved or 'first sample'}"
            f"\nsimulator processes: {procs}{since_boot()}\n")


def since_boot() -> str:
    """
    How long ago the wait step saw the simulator booted, as text for a load sample; empty before that.
    """
    try:
        return f", {round(time.time() - float((SAMPLE_ROOT / BOOTED_AT_FILE).read_text(encoding='utf-8')))} s after the boot"
    except (OSError, ValueError):
        return ""


def load_sample() -> str:
    """
    The machine's load now: the memory's swap and paging, the top memory users, the memory pressure and the busiest processes.
    """
    parts = (capture(argv).splitlines()[: LOAD_LINES + 1] for argv in LOAD_COMMANDS)
    return memory_sample() + "== load ==\n" + "\n".join("\n".join(lines) for lines in parts) + "\n"


def stack_sample(pid: int, sample_file: Path) -> str:
    """
    What xcodebuild is doing, from macOS's `sample` over SAMPLE_SECONDS.
    """
    sample_file.parent.mkdir(parents=True, exist_ok=True)
    said = capture(("sample", str(pid), str(SAMPLE_SECONDS), "-file", str(sample_file)), SAMPLE_TIMEOUT)
    body = sample_file.read_text(encoding="utf-8", errors="replace") if sample_file.is_file() else "(no sample file)"
    return f"== xcodebuild silent: stack sample ==\n{said}{body}\n"


def app_sample(sample_file: Path) -> str:
    """
    What the test host is doing, from `sample`, in a file beside xcodebuild's; a missing process is itself a finding.
    """
    found = capture(APP_PGREP).splitlines()[1:]
    if not found or not found[0].strip().isdigit():
        return "== test host silent: test host not running ==\n"
    pid = found[0].strip()
    target = sample_file.with_name(APP_SAMPLE_NAME)
    said = capture(("sample", pid, str(SAMPLE_SECONDS), "-file", str(target)), SAMPLE_TIMEOUT)
    body = target.read_text(encoding="utf-8", errors="replace") if target.is_file() else "(no sample file)"
    return f"== test host (pid {pid}) silent: stack sample ==\n{said}{body}\n"


@dataclass
class RunLog:
    """
    Where a runner run's diagnostics go as they are taken: the log file, written in step with the run.
    """
    root:        Path
    sample_file: Path
    # how many characters of xcodebuild's output are in the log file already
    written:     int = 0
    lock:        threading.Lock = field(default_factory=threading.Lock)

    def add(self, reader: EchoReader, sample: str) -> None:
        with self.lock:
            text = reader.text()
            append_log(self.root, text[self.written:] + sample)
            self.written = len(text)

    def finish(self, output: str) -> None:
        with self.lock:
            append_log(self.root, output[self.written:])
            self.written = len(output)


@dataclass
class Sampler:
    """
    Takes a run's samples on a thread of their own, one at a time, so a command that hangs on a starved runner never holds
    up the watch loop's heartbeat, crash check and deadline.
    """
    runlog: RunLog
    reader: EchoReader
    thread: threading.Thread | None = None

    def busy(self) -> bool:
        return self.thread is not None and self.thread.is_alive()

    def start(self, take: Callable[[], str]) -> None:
        self.thread = threading.Thread(target=lambda: self.runlog.add(self.reader, take()), daemon=True)
        self.thread.start()

    def join(self, timeout: Seconds) -> None:
        if self.thread is not None:
            self.thread.join(timeout)


def run_watched(argv: list[str], root: Path, deadline: Seconds, watch: CrashWatch | None,
                echo: bool = False, runlog: RunLog | None = None, sent_back: SentBack | None = None) -> tuple[str, int]:
    """
    Run xcodebuild to its end, unless a SpringBoard crash or the deadline comes first: either kills it.
    With echo, every line xcodebuild writes is printed as it comes, with a line for each phase change (PHASE_LINES), and a
    heartbeat line every HEARTBEAT_EVERY of silence, for a log read while the run goes.
    With echo and a runlog, the log file gets xcodebuild's output at each sample, a load sample every SAMPLE_EVERY and
    one stack sample of xcodebuild after SILENCE_SAMPLE_AFTER of no output from it, each written as it is taken, so a
    kill of the script leaves them on disk.
    """
    # in this script's process group, never a session of its own: MICA ends the group when it ends the script
    proc = subprocess.Popen(argv, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                            errors="replace")
    reader = EchoReader.start(proc) if echo else None
    next_sample = time.monotonic() + SAMPLE_EVERY if runlog else 0.0
    stack_taken = False
    sampler = Sampler(runlog, reader) if reader and runlog else None
    # a short step limit takes its stack sample sooner, so the sample ends before the step's own limit cancels it
    stack_after = min(SILENCE_SAMPLE_AFTER, RUN_TIMEOUT / 3)
    try:
        while True:
            if reader:
                if reader.finished(WATCH_EVERY):
                    proc.wait()
                    return reader.text(), proc.returncode
            else:
                try:
                    # a communicate() that times out keeps what it has read for the next
                    output, _ = proc.communicate(timeout=WATCH_EVERY)
                    return output, proc.returncode
                except subprocess.TimeoutExpired:
                    pass
            if reader and reader.quiet_for() >= HEARTBEAT_EVERY:
                reader.beat()
            if sampler and not sampler.busy():
                if (not stack_taken and reader.silent_for() >= stack_after
                        and deadline - time.monotonic() > 2 * (SAMPLE_SECONDS + SAMPLE_TIMEOUT) + 2 * LOAD_TIMEOUT):
                    stack_taken = True
                    sampler.start(lambda: stack_sample(proc.pid, runlog.sample_file) + app_sample(runlog.sample_file))
                elif time.monotonic() >= next_sample:
                    if deadline - time.monotonic() > LOAD_TIMEOUT * (len(LOAD_COMMANDS) + MEMORY_CALLS):
                        sampler.start(load_sample)
                    next_sample = time.monotonic() + SAMPLE_EVERY
            if watch and (crash := watch.first_crash()):
                return killed(proc, f"error: SpringBoard crashed in the simulator ({crash.name}), so the run was "
                                    f"stopped at its first crash; the shared library cache may be gone: {REPAIR}",
                              CRASHED_CODE, reader)
            if sent_back and sent_back.asked():
                return killed(proc, SENT_BACK_MESSAGE, SENT_BACK_EXIT, reader)
            if time.monotonic() >= deadline:
                return killed(proc, f"error: xcodebuild timed out after {RUN_TIMEOUT // 60} min and was killed",
                              TIMED_OUT_CODE, reader)
    finally:
        # a kill of this script (SIGTERM, SIGINT, SIGHUP) takes the build with it
        if proc.poll() is None:
            # MICA KILLs this script's process group 3 s after its TERM (spawn.rs's KILL_GRACE), xcodebuild's children
            # included, but not the simulators, which launchd runs: so no grace for xcodebuild, and the shutdown that
            # follows gets the time
            proc.kill()
            proc.wait()
        # after the kill, and never on a cancel (an exception out of the loop): the shutdown needs that time
        if sampler and sys.exc_info()[0] is None:
            sampler.join(SAMPLER_JOIN)


@dataclass
class EchoReader:
    """
    A thread that reads xcodebuild's output line by line, printing every line as it comes.
    """
    thread:  threading.Thread
    lines:   list[str]
    started: Seconds = field(default_factory=time.monotonic)
    spoke:   Seconds = field(default_factory=time.monotonic)
    # when xcodebuild last wrote a line (a heartbeat moves `spoke`, never this)
    heard:   Seconds = field(default_factory=time.monotonic)
    phase:   str     = "building"
    born:    float   = field(default_factory=time.perf_counter)
    first_case: bool = False

    @classmethod
    def start(cls, proc: subprocess.Popen[str]) -> Self:
        lines: list[str] = []
        assert proc.stdout is not None
        stream = proc.stdout
        reader = cls(threading.Thread(), lines)

        def read() -> None:
            for line in stream:
                lines.append(line)
                reader.heard = time.monotonic()
                reader.say(line.rstrip())
                if not reader.first_case and FIRST_CASE.match(line):
                    reader.first_case = True
                    reader.say(f"phase: first test case after {round(time.perf_counter() - reader.born)} s")
                if phase := next((said for pattern, said in PHASE_LINES if pattern.match(line)), None):
                    reader.phase = phase
                    reader.say(f"phase: {phase}")

        reader.thread = threading.Thread(target=read, daemon=True)
        reader.thread.start()
        return reader

    def say(self, text: str) -> None:
        print(text, flush=True)
        self.spoke = time.monotonic()

    def quiet_for(self) -> Seconds:
        return time.monotonic() - self.spoke

    def silent_for(self) -> Seconds:
        return time.monotonic() - self.heard

    def beat(self) -> None:
        last = self.lines[-1].strip()[:100] if self.lines else "nothing yet"
        self.say(f"still running after {round((time.monotonic() - self.started) / 60)} min, phase {self.phase}; "
                 f"last output: {last}")

    def finished(self, timeout: Seconds) -> bool:
        self.thread.join(timeout)
        return not self.thread.is_alive()

    def text(self) -> str:
        return "".join(self.lines)


def killed(proc: subprocess.Popen[str], why: str, code: int, reader: EchoReader | None = None) -> tuple[str, int]:
    proc.kill()
    if reader:
        # a child holding the pipe open past the kill leaves the thread reading: take what it has
        reader.finished(KILL_GRACE)
        proc.wait()
        return f"{reader.text()}\n{why} (in the phase: {reader.phase})", code
    try:
        output, _ = proc.communicate(timeout=KILL_GRACE)
    except subprocess.TimeoutExpired as gone:
        # a child of xcodebuild (a compiler, the build service, a test runner) can hold the pipe open past the kill
        output = as_text(gone.stdout)
    proc.wait()
    return f"{output}\n{why}", code


def as_text(data: str | bytes | None) -> str:
    match data:
        case bytes(): return data.decode("utf-8", errors="replace")
        case str():   return data
        case _:       return ""


@dataclass(frozen=True)
class CrashWatch:
    """
    SpringBoard's crash reports written since the run began.
    """
    folder: Path
    since:  float

    @classmethod
    def from_now(cls) -> Self:
        return cls(folder=CRASH_REPORTS, since=time.time())

    def first_crash(self) -> Path | None:
        return next((report for report in sorted(self.folder.glob(SPRINGBOARD)) if modified(report) >= self.since),
                    None)


def modified(path: Path) -> float:
    try:
        return path.stat().st_mtime
    except OSError:
        return 0.0


@contextlib.contextmanager
def simulator_lock() -> Iterator[None]:
    """
    Hold the Mac-wide simulator lock, waiting for another run's end; the lock goes with the process, so a killed run
    never leaves it held.
    """
    with open(SIMULATOR_LOCK, "a") as handle:
        # the clock is read only when it has to wait: a run's own timing reads it, and so do its tests' fakes
        waited = 0.0
        noted = False
        while True:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if not noted:
                    waited = time.monotonic()
                    print("waiting for another simulator run to end (one at a time on this Mac; the wait counts against the tool call's limit)", flush=True)
                    noted = True
                time.sleep(LOCK_POLL)
        if noted:
            print(f"waited {round(time.monotonic() - waited)} s for the simulator", flush=True)
        yield


def booted() -> dict[UDID, str]:
    try:
        listing = json.loads(simctl("list", "devices", "booted", "--json") or "{}")
    except json.JSONDecodeError:
        return {}
    return {device["udid"]: device["name"] for devices in listing.get("devices", {}).values() for device in devices}


def silence_posterboard(destination: str) -> bool:
    """
    The simulator's PosterBoard crash-loops (macOS crash dialogs, a PosterBoard-*.ips per crash) when the runtime has
    no default wallpaper, and an erased or new simulator brings it back. Disabling its launchd job in the
    destination persists across boots. The destination is booted (and left booted for xcodebuild) so the check works;
    the run's `finally` shuts it down. False when the boot did not finish: nothing more is asked of it then.
    """
    started = time.perf_counter()
    if (udid := first_device(destination)) is None:
        return True
    if udid not in booted():
        simctl("boot", udid)
    # on the one UDID, never the name, and until the boot has finished (-b), not until the call returns; the calls
    # before it count against BOOT_WAIT, so the wait ends before the step's own limit
    left = max(1, int(BOOT_WAIT - (time.perf_counter() - started)))
    code, out = simctl_checked("bootstatus", udid, "-b", timeout=left)
    if code != 0:
        print(f"error: {destination} ({udid}) had not finished booting (bootstatus exit {code} after at most {left} s): "
              f"{' '.join(out.split())}")
        return False
    if 'com.apple.PosterBoard" => disabled' in simctl("spawn", udid, "launchctl", "print-disabled", "system"):
        return True
    simctl("spawn", udid, "launchctl", "disable", "system/com.apple.PosterBoard")
    simctl("spawn", udid, "launchctl", "bootout", "system/com.apple.PosterBoard")
    print(f"PosterBoard disabled in {destination}")
    return True


def quiet_services(destination: str, deadline: float, patterns: bool = False) -> None:
    """
    Switch off the services in QUIET_SERVICES in the booted destination (and with `patterns`, the unit suite's, every job
    QUIET_PATTERNS match), none able to fail the run: a service that is
    not there answers with an error, which is no matter. Each call has its own short limit and none outlasts the
    deadline (a perf_counter time, the wait's end), so the step's own limit still comes after it.
    """
    if (udid := first_device(destination)) is None:
        print(f"phase: no simulator named {destination}, no services to switch off", flush=True)
        return
    if (left := int(deadline - time.perf_counter())) < 1:
        print("phase: no time left, the service calls skipped", flush=True)
        return
    found: list[str] = []
    if patterns:
        code, listing = simctl_checked("spawn", udid, "launchctl", "list", timeout=min(QUIET_TIMEOUT, left))
        found = quiet_labels(listing) if code == 0 else []
        print(f"phase: {len(found)} of the simulator's services match; listing: {'ok' if code == 0 else 'failed'}", flush=True)
    early = disabled_labels(udid)
    calls = [("remove", label) for label in found] + \
            [(verb, f"system/{label}") for label in QUIET_SERVICES if label not in early for verb in ("disable", "bootout")]
    for done, (verb, label) in enumerate(calls):
        left = int(deadline - time.perf_counter())
        if left < 1:
            print(f"phase: no time left, {len(calls) - done} of {len(calls)} service calls skipped", flush=True)
            return
        code, _ = simctl_checked("spawn", udid, "launchctl", verb, label, timeout=min(QUIET_TIMEOUT, left))
        print(f"service {verb} {label}: exit {code}", flush=True)
    print(f"phase: {len(early & set(QUIET_SERVICES))} services were off before the boot; tried to switch off "
          f"{len(calls)} more the tests do not use: "
          f"{' '.join(found)}", flush=True)


def quiet_labels(listing: str) -> list[str]:
    """
    The labels in a `launchctl list` whose names hold a QUIET_PATTERNS word and no QUIET_KEEP word, apple's own only.
    """
    labels = (line.split()[-1] for line in listing.splitlines() if len(line.split()) == 3)
    return sorted({label for label in labels if label.startswith("com.apple.")
                   and any(word in label.lower() for word in QUIET_PATTERNS)
                   and not any(word in label.lower() for word in QUIET_KEEP)})


def start_boot(destination: str) -> int:
    """
    Ask for the destination's boot and return at once: the boot goes on in CoreSimulator's own service while the
    build with no simulator runs, and silence_posterboard waits for it later (011909).
    """
    if (udid := first_device(destination)) is None:
        print(f"error: no simulator named {destination} is available")
        return SIMULATOR_MISSING_CODE
    if udid not in booted():
        print(f"phase: {disable_before_boot(udid)}", flush=True)
        simctl("boot", udid)
    print(f"simulator {destination} ({udid}) is starting", flush=True)
    return 0


def disable_before_boot(udid: UDID) -> str:
    """
    Put PosterBoard and QUIET_SERVICES into the shut-down device's disabled.plist, so launchd never starts them: that costs
    no process, where a switch-off after the boot comes after each one has started. Nothing here may fail the run.
    """
    plist = DEVICES_DIR / udid / DISABLED_PLIST
    labels = (POSTERBOARD, *QUIET_SERVICES, *QUIET_BEFORE_BOOT)
    try:
        current = plistlib.loads(plist.read_bytes()) if plist.is_file() else {}
        plist.parent.mkdir(parents=True, exist_ok=True)
        plist.write_bytes(plistlib.dumps({**current, **dict.fromkeys(labels, True)}))
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        return f"could not write the device's disabled.plist, the services are switched off after the boot instead: {error}"
    return f"{len(labels)} services written into the device's disabled.plist before its boot"


def disabled_labels(udid: UDID) -> set[str]:
    """
    The labels the device's disabled.plist holds as disabled.
    """
    try:
        return {label for label, off in plistlib.loads((DEVICES_DIR / udid / DISABLED_PLIST).read_bytes()).items() if off is True}
    except (OSError, ValueError, plistlib.InvalidFileException):
        return set()


def ios_version(runtime: str) -> tuple[int, ...] | None:
    """
    The iOS version in a runtime identifier (`...SimRuntime.iOS-27-0` is (27, 0)); None for tvOS, watchOS and the rest.
    """
    found = re.search(r"\.iOS-(\d+(?:-\d+)*)$", runtime)
    return tuple(int(part) for part in found.group(1).split("-")) if found else None


def kept_runtimes(devices: dict[str, list[dict[str, str]]]) -> dict[str, str]:
    """
    Each of TRIM_KEEP_DEVICES with the newest iOS runtime that holds it: what both trim steps keep, so a device kept and
    its runtime kept are never apart, even when the iPhone and the iPad are on different runtimes. A device on no runtime
    is left out; with none found both steps delete nothing.
    """
    kept: dict[str, str] = {}
    for name in TRIM_KEEP_DEVICES:
        versions = {runtime: version for runtime, found in devices.items() if (version := ios_version(runtime))
                    and any(device.get("name") == name for device in found)}
        if versions:
            kept[name] = max(versions, key=versions.__getitem__)
    return kept


def trim_listing(*args: str, started: Seconds, budget: Seconds) -> dict[str, Any] | None:
    """
    A simctl listing as JSON, with the call's limit cut to what is left of the step's budget; None when it gives none.
    """
    left = int(budget - (time.perf_counter() - started))
    if left < 1:
        return None
    code, out = simctl_checked(*args, timeout=min(TRIM_CALL_TIMEOUT, left))
    try:
        return json.loads(out) if code == 0 else None
    except json.JSONDecodeError:
        return None


def trim_devices() -> int:
    """
    Delete every simulator device but the suites' two (TRIM_KEEP_DEVICES) on the runtime kept_runtimes names: on the
    runner image CoreSimulator walks each device's runtime tree, and the load of that walk starved the tests (011909).
    Every call is limited to what is left of the step's budget, which is under the step's own limit; a failure is said,
    never fatal.
    """
    started = time.perf_counter()
    listing = (trim_listing("list", "devices", "available", "--json", started=started, budget=TRIM_DEVICES_BUDGET) or {}).get("devices", {})
    keep = kept_runtimes(listing)
    if not keep:
        print(f"phase: no runtime holds {' or '.join(TRIM_KEEP_DEVICES)}; no simulator device deleted", flush=True)
        return 0
    doomed = [(device["udid"], device["name"], runtime) for runtime, devices in listing.items() for device in devices
              if keep.get(device["name"]) != runtime]
    print(f"phase: {len(doomed)} simulator devices to delete; keeping {keep}", flush=True)
    deleted = 0
    for udid, name, runtime in doomed:
        left = int(TRIM_DEVICES_BUDGET - (time.perf_counter() - started))
        if left < 1:
            print("phase: no time left for the other deletes", flush=True)
            break
        code, out = simctl_checked("delete", udid, timeout=min(TRIM_CALL_TIMEOUT, left))
        deleted += code == 0
        if code != 0:
            print(f"not deleted: {name} ({runtime}): {' '.join(out.split())[:120]}", flush=True)
    print(f"phase: deleted {deleted} of {len(doomed)} simulator devices in {time.perf_counter() - started:.0f} s", flush=True)
    return 0


def trim_runtimes() -> int:
    """
    Delete every simulator runtime but the ones kept_runtimes names: the tvOS, watchOS and visionOS runtimes and the other
    iOS ones are not used and add to the walk (011909). Tried plainly, then with `sudo -n`; every call is limited to what
    is left of the step's budget; a failure is said, never fatal.
    """
    started = time.perf_counter()
    devices = (trim_listing("list", "devices", "available", "--json", started=started, budget=TRIM_RUNTIMES_BUDGET) or {}).get("devices", {})
    keep = set(kept_runtimes(devices).values())
    runtimes = trim_listing("runtime", "list", "-j", started=started, budget=TRIM_RUNTIMES_BUDGET) or {}
    if not keep or not keep <= {found.get("runtimeIdentifier") for found in runtimes.values()}:
        print(f"phase: no installed runtime is the one holding {' or '.join(TRIM_KEEP_DEVICES)}; no simulator runtime deleted", flush=True)
        return 0
    doomed = [(key, found.get("runtimeIdentifier", "?")) for key, found in runtimes.items() if found.get("runtimeIdentifier") not in keep]
    print(f"phase: {len(doomed)} simulator runtimes to delete; keeping {', '.join(sorted(keep))}", flush=True)
    deleted = 0
    for key, name in doomed:
        left = int(TRIM_RUNTIMES_BUDGET - (time.perf_counter() - started))
        if left < 1:
            print("phase: no time left for the other deletes", flush=True)
            break
        code, out = simctl_checked("runtime", "delete", key, timeout=min(TRIM_CALL_TIMEOUT, left))
        if code != 0 and (left := int(TRIM_RUNTIMES_BUDGET - (time.perf_counter() - started))) >= 1:
            code, out = sudo_simctl("runtime", "delete", key, timeout=min(TRIM_CALL_TIMEOUT, left))
        deleted += code == 0
        if code != 0:
            print(f"not deleted: {name}: {' '.join(out.split())[:120]}", flush=True)
    print(f"phase: deleted {deleted} of {len(doomed)} simulator runtimes in {time.perf_counter() - started:.0f} s", flush=True)
    return 0


def sudo_simctl(*args: str, timeout: Seconds = TRIM_CALL_TIMEOUT) -> tuple[int, str]:
    """
    simctl as root, without a password prompt; the runner allows it, anywhere else it fails and says so.
    """
    try:
        proc = subprocess.run(["sudo", "-n", "xcrun", "simctl", *args], capture_output=True, text=True, errors="replace",
                              timeout=timeout)
    except (subprocess.TimeoutExpired, OSError) as error:
        return TIMED_OUT_CODE, str(error)
    return proc.returncode, proc.stdout + proc.stderr


def first_device(name: str) -> UDID | None:
    """
    The UDID of the first available simulator of that name: one device for every call, even if the name is twice in
    the list.
    """
    return next((udid for udid, found in all_devices().items() if found == name), None)


def all_devices() -> dict[UDID, str]:
    try:
        listing = json.loads(simctl("list", "devices", "available", "--json") or "{}")
    except json.JSONDecodeError:
        return {}
    return {device["udid"]: device["name"] for devices in listing.get("devices", {}).values() for device in devices}


def shut_down(destination: str, parallel: int | None) -> None:
    """
    Shut down the destination, found by name, and nothing else: another run's simulator stays up (082716). A run
    with `parallel` also shuts down its clones, which live in the `testing` device set.
    """
    ours = {udid: name for udid, name in booted().items() if name == destination}
    for udid in ours:
        simctl("shutdown", udid)
    if parallel:
        simctl("--set", "testing", "shutdown", "all")
    print(f"simulators shut down: {', '.join(sorted(ours.values())) or 'none booted'}")


def delete_test_device(destination: str) -> None:
    """
    Delete a worktree's own simulator, `FX Test <worktree>`, once its run has ended and it is shut down: each keeps
    gigabytes of data, and nothing else removes it (101820). Any other device is left alone. The next run makes it
    again on first use.
    """
    if not destination.startswith(TEST_DEVICE):
        return
    gone = [udid for udid, name in all_devices().items() if name == destination]
    if not gone:
        print(f"no simulator to delete: {destination}")
    for udid in gone:
        code, out = simctl_checked("delete", udid)
        print(f"simulator deleted: {destination}" if code == 0
              else f"simulator not deleted: {destination}: {' '.join(out.split())}")


def simctl_checked(*args: str, env: dict[str, str] | None = None, timeout: int = SIMCTL_TIMEOUT) -> tuple[int, str]:
    """
    simctl's exit code and output, for the steps whose failure must be said.
    """
    proc = run_simctl(args, env, timeout)
    if proc is None:
        return TIMED_OUT_CODE, f"no answer within {timeout} s"
    return proc.returncode, proc.stdout + proc.stderr


def simctl(*args: str) -> str:
    """
    simctl's output when it succeeds.
    """
    proc = run_simctl(args, None, SIMCTL_TIMEOUT)
    return proc.stdout if proc is not None and proc.returncode == 0 else ""


def run_simctl(args: tuple[str, ...], env: dict[str, str] | None,
               timeout: int) -> subprocess.CompletedProcess[str] | None:
    """
    One simctl call, or None when it gets no answer. A call that takes SLOW_SIMCTL or more, or gets no answer, says so,
    with the machine's load after a silent one: on a starved runner each call can stall for its whole limit (011909).
    """
    started = time.monotonic()
    try:
        proc = subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True, errors="replace",
                              timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        print(f"simctl {' '.join(args[:2])}: no answer within {timeout} s\n{load_sample()}", flush=True)
        return None
    took = time.monotonic() - started
    if took >= SLOW_SIMCTL:
        print(f"simctl {' '.join(args[:2])}: {took:.0f} s (exit {proc.returncode})", flush=True)
    return proc


@dataclass
class TestTime:
    suite:   str
    test:    TestName
    seconds: Seconds


@dataclass
class Report:
    argv:    list[str]
    code:    int
    output:  str
    elapsed: Seconds
    half:    str | None = None

    def to_text(self) -> str:
        lines = self.output.splitlines()
        # the harness truncates long results from the end, and test summaries come last
        parts = [f"$ {' '.join(self.argv)}", f"exit code: {self.code}", f"wall clock: {minutes(self.elapsed)}",
                 f"full log: {LOG_FILE}"]
        # a failure deep in a long run must name itself even when the tail scrolls past it
        if failures := [line for line in lines if any(marker in line for marker in FAILURE_MARKERS)]:
            parts += [f"failures ({len(failures)}):", *failures, ""]
        # every warning is a finding (AGENTS.md); xcodebuild repeats them, so show each once
        if warnings := list(dict.fromkeys(line for line in lines if WARNING_MARKER in line)):
            parts += [f"warnings ({len(warnings)}):", *warnings, ""]
        parts += timings(lines)
        if len(lines) > TAIL_LINES:
            parts.append(f"(showing the last {TAIL_LINES} of {len(lines)} lines)")
        parts += lines[-TAIL_LINES:]
        if rebalance := self.rebalance_line():
            parts.append(rebalance)
        return "\n".join(parts)

    def rebalance_line(self) -> str | None:
        if self.half is None or self.elapsed <= REBALANCE_AFTER:
            return None
        return f"{self.half} took {math.ceil(self.elapsed / 60)} min: move a class between the halves (UI_FIRST_HALF)"


def timings(lines: list[str]) -> list[str]:
    """
    The UI tests' times (XCTest's lines; the unit tests take milliseconds): per class, then the slowest.
    """
    times = [TestTime(match[1] or match[3], match[2] or match[4], float(match[5]))
             for line in lines if (match := XCTEST_CASE.search(line))]
    if not times:
        return []
    by_suite: dict[str, list[TestTime]] = {}
    for time_ in times:
        by_suite.setdefault(time_.suite, []).append(time_)
    total = sum(time_.seconds for time_ in times)
    return [f"test times: {len(times)} UI tests, {minutes(total)} in all",
            *(f"  {suite}: {len(group)} tests, {minutes(sum(t.seconds for t in group))}"
              for suite, group in sorted(by_suite.items(), key=lambda item: -sum(t.seconds for t in item[1]))),
            f"slowest {min(SLOWEST, len(times))}:",
            *(f"  {t.seconds:6.1f}s  {t.suite}.{t.test}" for t in sorted(times, key=lambda t: -t.seconds)[:SLOWEST]),
            ""]


def minutes(seconds: Seconds) -> str:
    whole = round(seconds)
    return f"{whole // 60}m {whole % 60:02d}s" if whole >= 60 else f"{seconds:.1f}s"


if __name__ == "__main__":
    sys.exit(main())
