"""
Tests for the xcode-test reported script (.microspace/reported-scripts/xcode-test.py, or XCODE_TEST_SCRIPT).
"""

import dataclasses
import importlib.util
import io
import itertools
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time

from pathlib         import Path
from types           import ModuleType
from typing          import Any, Self

import pytest

from _sent_back import SentBack

SCRIPT: Path = Path(os.environ.get("XCODE_TEST_SCRIPT")
                    or Path(__file__).resolve().parents[2] / ".microspace" / "reported-scripts" / "xcode-test.py")

UI_LOG: str = """\
Test Case '-[FXIsoscopeUITests.StatesUITests testFirstRun]' started.
Test Case '-[FXIsoscopeUITests.StatesUITests testFirstRun]' passed (19.078 seconds).
Test Case '-[FXIsoscopeUITests.TreeUITests testDrill]' passed (7.500 seconds).
Test Case '-[FXIsoscopeUITests.TreeUITests testBack]' failed (61.250 seconds).
Test Case '-[FXIsoscopeUITests.IPadLayoutUITests testSplit]' skipped (0.100 seconds).
✔ Test aHelloSaysWhetherItsAnonymous() passed after 0.001 seconds.
2026-11-09 18:01:10.955 appintentsmetadataprocessor[1:2] warning: Metadata extraction skipped
2026-11-09 18:01:10.955 appintentsmetadataprocessor[1:2] warning: Metadata extraction skipped
** TEST SUCCEEDED **
"""


@pytest.fixture
def script(monkeypatch: pytest.MonkeyPatch, tmp_path_factory: pytest.TempPathFactory) -> ModuleType:
    spec = importlib.util.spec_from_file_location("xcode_test", SCRIPT)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    # dataclasses look their module up while the class is made
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    # a test run never takes the Mac's real simulator lock (another run may hold it)
    monkeypatch.setattr(module, "SIMULATOR_LOCK", tmp_path_factory.mktemp("lock") / "simulator.lock")
    # a test run never asks the real build-queue whether its item was sent back (034138); the answer is no
    monkeypatch.setattr(module, "SentBack", lambda since: SentBack(since=since, ask=lambda argv: subprocess.CompletedProcess(argv, 0, "no", "")))
    return module


class FakeSimctl:
    """
    `xcrun simctl`, with booted devices that `shutdown` turns off and `boot_on_run` turns on.
    """

    def __init__(self, booted: dict[str, str]) -> None:
        self.booted = dict(booted)
        self.calls: list[tuple[str, ...]] = []

    def __call__(self, *args: str) -> str:
        self.calls.append(args)
        match args:
            case ("list", "devices", "booted", "--json"):
                return json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
                    {"udid": udid, "name": name, "state": "Booted"} for udid, name in self.booted.items()]}})
            case ("shutdown", udid):
                self.booted.pop(udid, None)
        return ""


@pytest.fixture
def simctl(script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> FakeSimctl:
    fake = FakeSimctl({"OTHER": "iPhone 17"})
    monkeypatch.setattr(script, "simctl", fake)
    return fake


class FakeXcodebuild:
    """
    xcodebuild under `subprocess.Popen`: it ends with `output` and `code` after `waits` of the script's checks (-1 for
    never), calling `on_check` at each; `kill` ends it at once, logged in `log`, but with `pipe_held` a child keeps its
    pipe open, so reading it after the kill times out with `partial`.
    """

    def __init__(self) -> None:
        self.output:     str                = ""
        self.code:       int                = 0
        self.waits:      int                = 0
        self.on_start:   Callable[[], None] = lambda: None
        self.on_check:   Callable[[], None] = lambda: None
        self.runs:       list[list[str]]    = []
        self.kwargs:     dict[str, Any]     = {}
        self.returncode: int | None         = None
        self.pipe_held:  bool               = False
        self.partial:    str | bytes | None = None
        self.waited:     bool               = False
        self.log:        list[tuple[str, ...]] = []

    def __call__(self, argv: list[str], **kwargs: Any) -> Self:
        self.runs.append(argv)
        self.kwargs = kwargs
        self.on_start()
        return self

    def communicate(self, timeout: float | None = None) -> tuple[str, None]:
        if self.returncode == -signal.SIGKILL and self.pipe_held:
            assert timeout is not None, "a held pipe would hang an unbounded read"
            raise subprocess.TimeoutExpired("xcodebuild", timeout, output=self.partial)
        if self.returncode is None and self.waits != 0:
            self.waits -= 1
            self.on_check()
            raise subprocess.TimeoutExpired("xcodebuild", timeout or 0)
        if self.returncode is None:
            self.returncode = self.code
        return self.output, None

    @property
    def stdout(self) -> io.StringIO:
        """
        What an echoing run reads: all of the output at once, after which the build has ended.
        """
        self.returncode = self.code
        return io.StringIO(self.output)

    def kill(self) -> None:
        self.log.append(("kill",))
        self.returncode = -signal.SIGKILL

    def poll(self) -> int | None:
        return self.returncode

    def wait(self, timeout: float | None = None) -> int | None:
        if self.returncode is None and timeout is not None:
            raise subprocess.TimeoutExpired("xcodebuild", timeout)
        self.waited = True
        return self.returncode


@pytest.fixture
def xcodebuild(script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> FakeXcodebuild:
    fake = FakeXcodebuild()
    monkeypatch.setattr(script.subprocess, "Popen", fake)
    return fake


@pytest.fixture(autouse=True)
def crash_reports(script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path_factory: pytest.TempPathFactory) -> Path:
    """
    A simulator shared library cache that is there, and an empty crash reports folder, never the Mac's own.
    """
    root = tmp_path_factory.mktemp("simulator")
    (root / "dyld" / "26A434").mkdir(parents=True)
    (root / "DiagnosticReports").mkdir()
    monkeypatch.setattr(script, "DYLD_CACHE", root / "dyld")
    monkeypatch.setattr(script, "CRASH_REPORTS", root / "DiagnosticReports")
    monkeypatch.setattr(script, "DEVICES_DIR", root / "Devices")
    monkeypatch.setattr(script, "BOOTED_AT_FILE", str(root / "booted-at"))
    return root / "DiagnosticReports"


class EventLog:
    """
    The events of a run (shared with xcodebuild's start), to check their order.
    """

    def __init__(self) -> None:
        self.events: list[tuple[str, ...]] = []

    @property
    def commands(self) -> list[str]:
        return [event[0] for event in self.events]


@pytest.fixture
def log() -> EventLog:
    return EventLog()


@pytest.fixture(autouse=True)
def keep_signal_handlers() -> Any:
    """
    A stop ignores later signals for good: give the test process its own handlers back.
    """
    saved = {signum: signal.getsignal(signum) for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)}
    yield
    for signum, handler in saved.items():
        signal.signal(signum, handler)


@pytest.fixture(autouse=True)
def inside_slot(script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
    """
    The run is the copy inside `build-queue run`, which the first copy started just now.
    """
    monkeypatch.setenv(script.IN_SLOT, str(time.time()))


def argv_of(script: ModuleType, *args: str) -> list[str]:
    return script.XcodeRun.from_argv(list(args)).to_argv()


def tests_named(argv: list[str]) -> list[str]:
    return [arg for arg in argv if arg.startswith(("-only-testing:", "-skip-testing:"))]


# a helper, not a test
tests_named.__test__ = False  # type: ignore[attr-defined]


class TestArguments:
    def test_the_default_runs_the_unit_tests_one_class_at_a_time(self, script: ModuleType) -> None:
        argv = argv_of(script)
        assert argv[:2] == ["xcodebuild", "test"]
        assert "platform=iOS Simulator,name=iPhone 18 Pro" in argv
        assert tests_named(argv) == ["-only-testing:FXIsoscopeTests"]
        assert "-parallel-testing-enabled" not in argv

    @pytest.mark.parametrize("action", ["test", "test-without-building"])
    def test_a_test_run_collects_no_diagnostics(self, script: ModuleType, action: str) -> None:
        argv = argv_of(script, "--action", action)
        at = argv.index("-collect-test-diagnostics")
        assert argv[at:at + 2] == ["-collect-test-diagnostics", "never"]

    def test_a_run_without_building_takes_a_class_and_a_device(self, script: ModuleType) -> None:
        argv = argv_of(script, "--action", "test-without-building", "--only", "FXIsoscopeUITests/IPadLayoutUITests",
                       "--device", "iPad Air 11")
        assert argv[:2] == ["xcodebuild", "test-without-building"]
        assert "platform=iOS Simulator,name=iPad Air 11" in argv and "-resultBundlePath" in argv
        assert argv[-1] == "-only-testing:FXIsoscopeUITests/IPadLayoutUITests"

    def test_building_for_testing_runs_nothing(self, script: ModuleType) -> None:
        argv = argv_of(script, "--action", "build-for-testing")
        assert argv[:2] == ["xcodebuild", "build-for-testing"]
        assert not any(a.startswith("-only-testing") for a in argv)
        assert "-resultBundlePath" not in argv and "-collect-test-diagnostics" not in argv

    def test_unit_runs_its_target(self, script: ModuleType) -> None:
        assert tests_named(argv_of(script, "--suite", "unit")) == ["-only-testing:FXIsoscopeTests"]

    def test_the_first_half_runs_each_of_its_classes(self, script: ModuleType) -> None:
        assert tests_named(argv_of(script, "--suite", "ui-1")) == [
            "-only-testing:FXIsoscopeUITests/WindowListUITests",
            "-only-testing:FXIsoscopeUITests/AgentUITests",
            "-only-testing:FXIsoscopeUITests/TranscriptFollowUITests",
        ]

    def test_the_second_half_skips_the_first_and_the_ipad_class(self, script: ModuleType) -> None:
        assert tests_named(argv_of(script, "--action", "test-without-building", "--suite", "ui-2")) == [
            "-only-testing:FXIsoscopeUITests",
            "-skip-testing:FXIsoscopeUITests/WindowListUITests",
            "-skip-testing:FXIsoscopeUITests/AgentUITests",
            "-skip-testing:FXIsoscopeUITests/TranscriptFollowUITests",
            "-skip-testing:FXIsoscopeUITests/IPadLayoutUITests",
        ]

    def test_only_the_halves_are_halves(self, script: ModuleType) -> None:
        halves = {name: script.XcodeRun.from_argv(args).half for name, args in [
            ("ui-1", ["--suite", "ui-1"]), ("ui-2", ["--suite", "ui-2"]), ("unit", ["--suite", "unit"]),
            ("only", ["--only", "FXIsoscopeUITests/AgentUITests"]), ("build", ["--action", "build"])]}
        assert halves == {"ui-1": "ui-1", "ui-2": "ui-2", "unit": None, "only": None, "build": None}

    @pytest.mark.parametrize("suite", ["ui", "all"])
    def test_a_whole_suite_run_is_refused_with_the_halves_named(self, script: ModuleType, suite: str,
                                                                capsys: pytest.CaptureFixture[str]) -> None:
        with pytest.raises(SystemExit) as refused:
            script.XcodeRun.from_argv(["--suite", suite])
        assert refused.value.code == 2
        assert "the UI suite runs in two halves: `ui-1`, then `ui-2`" in capsys.readouterr().err

    def test_each_named_class_exists(self, script: ModuleType) -> None:
        # a rename would otherwise leave a half running nothing, or ui-2 running the iPad class
        sources = "\n".join(path.read_text(encoding="utf-8")
                            for path in (Path(__file__).resolve().parents[2] / "FXIsoscopeUITests").glob("*.swift"))
        for name in (*script.UI_FIRST_HALF, script.IPAD_CLASS):
            assert re.search(rf"\bclass {name}\b", sources), f"no class {name} in FXIsoscopeUITests/"

    def test_only_names_its_own_tests(self, script: ModuleType) -> None:
        argv = argv_of(script, "--only", "FXIsoscopeUITests/TreeUITests", "--device", "iPad Air 11")
        assert argv[-1] == "-only-testing:FXIsoscopeUITests/TreeUITests"
        assert "platform=iOS Simulator,name=iPad Air 11" in argv

    def test_only_takes_several_classes_split_by_commas(self, script: ModuleType) -> None:
        argv = argv_of(script, "--only", "FXIsoscopeUITests/AgentUITests,FXIsoscopeUITests/StatesUITests")
        assert argv[-2:] == ["-only-testing:FXIsoscopeUITests/AgentUITests", "-only-testing:FXIsoscopeUITests/StatesUITests"]

    def test_only_the_ipad_class_runs_on_the_ipad(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
        # a run on the iPhone skips every test of the class and reports success (run 52320550123)
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        run = script.XcodeRun.from_argv(["--runner", "--only", f"FXIsoscopeUITests/{script.IPAD_CLASS}"])
        assert run.device == script.IPAD_RUNNER_DEVICE
        assert script.XcodeRun.from_argv(["--only", f"FXIsoscopeUITests/{script.IPAD_CLASS}"]).device == script.IPAD_DEVICE
        assert script.XcodeRun.from_argv(["--runner", "--only", "FXIsoscopeUITests/AgentUITests"]).device == script.DEFAULT_DEVICE
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(["--only", f"FXIsoscopeUITests/{script.IPAD_CLASS},FXIsoscopeUITests/AgentUITests"])
        assert "run it alone" in capsys.readouterr().err

    def test_parallel_runs_on_clones(self, script: ModuleType) -> None:
        argv = argv_of(script, "--suite", "ui-2", "--parallel", "3")
        at = argv.index("-parallel-testing-enabled")
        assert argv[at:at + 4] == ["-parallel-testing-enabled", "YES", "-parallel-testing-worker-count", "3"]

    def test_the_ipad_suite_runs_the_ipad_class_on_the_ipad(self, script: ModuleType) -> None:
        run = script.XcodeRun.from_argv(["--suite", "ipad"])
        assert run.device == script.IPAD_DEVICE == "iPad Air 11"
        assert tests_named(run.to_argv()) == ["-only-testing:FXIsoscopeUITests/IPadLayoutUITests"]
        assert run.half is None

    def test_the_ipad_suite_has_its_own_name_on_the_runner(self, script: ModuleType,
                                                           monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        run = script.XcodeRun.from_argv(["--runner", "--suite", "ipad"])
        assert run.device == script.IPAD_RUNNER_DEVICE == "iPad Air 11-inch (M4)"
        assert "platform=iOS Simulator,name=iPad Air 11-inch (M4)" in run.to_argv()

    def test_a_suite_that_names_its_device_refuses_another(self, script: ModuleType,
                                                           capsys: pytest.CaptureFixture[str]) -> None:
        with pytest.raises(SystemExit) as refused:
            script.XcodeRun.from_argv(["--suite", "ipad", "--device", "iPad Pro 11"])
        assert refused.value.code == 2
        assert "--suite ipad runs on iPad Air 11: give no --device" in capsys.readouterr().err

    def test_a_runner_run_is_unsigned_and_skips_plugin_validation(self, script: ModuleType,
                                                                  monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        run = script.XcodeRun.from_argv(["--runner", "--suite", "unit"])
        assert run.runner and run.item is None
        assert all(arg in run.to_argv() for arg in script.RUNNER_ARGS)
        assert {"CODE_SIGNING_ALLOWED=NO", "-skipPackagePluginValidation", "-skipMacroValidation",
                "COMPILER_INDEX_STORE_ENABLE=NO"} <= set(script.RUNNER_ARGS)
        assert "CODE_SIGNING_ALLOWED=NO" not in argv_of(script, "--suite", "unit")

    def test_a_runner_builds_for_testing_on_its_suites_simulator(self, script: ModuleType,
                                                                 monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        run = script.XcodeRun.from_argv(["--runner", "--action", "build-for-testing", "--suite", "ipad"])
        argv = run.to_argv()
        assert argv[1] == "build-for-testing"
        assert "platform=iOS Simulator,name=iPad Air 11-inch (M4)" in argv
        assert all(arg in argv for arg in script.RUNNER_ARGS)
        assert tests_named(argv) == ["-only-testing:FXIsoscopeUITests/IPadLayoutUITests"], "only its suite's target"

    def test_a_local_build_for_testing_still_takes_no_suite(self, script: ModuleType,
                                                            capsys: pytest.CaptureFixture[str]) -> None:
        with pytest.raises(SystemExit) as refused:
            script.XcodeRun.from_argv(["--action", "build-for-testing", "--suite", "unit"])
        assert refused.value.code == 2

    def test_a_step_needs_the_runner(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                     capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        with pytest.raises(SystemExit) as refused:
            script.XcodeRun.from_argv(["--step", "project"])
        assert refused.value.code == 2
        assert "give --runner" in capsys.readouterr().err

    def test_the_project_step_generates_the_project_and_nothing_else(self, script: ModuleType,
                                                                     monkeypatch: pytest.MonkeyPatch,
                                                                     capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        made: list[Path] = []
        monkeypatch.setattr(script, "generate_project", lambda root: made.append(root) or 0)
        run = script.XcodeRun.from_argv(["--runner", "--step", "project", "--suite", "unit"])
        assert run.setup_step() == 0
        assert made == [run.root]
        assert "phase: generating the project" in capsys.readouterr().out

    def test_the_simulator_step_boots_the_suites_simulator(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                           capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        booted: list[str] = []
        monkeypatch.setattr(script, "silence_posterboard", booted.append)
        run = script.XcodeRun.from_argv(["--runner", "--step", "simulator", "--suite", "ipad"])
        assert run.setup_step() == 0
        assert booted == ["iPad Air 11-inch (M4)"]
        assert "phase: simulator ready (iPad Air 11-inch (M4))" in capsys.readouterr().out

    def test_main_runs_a_step_without_the_build_queue(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      tmp_path: Path) -> None:
        root = tmp_path / "beside" / "fx-isoscope"
        root.mkdir(parents=True)
        (root.parent / script.SCOPEKIT).mkdir()
        (root / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(script, "WORKSPACE_ROOT", root)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--runner", "--step", "project"])
        monkeypatch.setattr(script, "generate_project", lambda root: 0)
        monkeypatch.setattr(script, "through_build_queue", lambda run: pytest.fail("a step skips the queue"))
        assert script.main() == 0

    def test_runner_is_refused_outside_github_actions(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.delenv(script.RUNNER_ENV, raising=False)
        with pytest.raises(SystemExit) as refused:
            script.XcodeRun.from_argv(["--runner"])
        assert refused.value.code == 2
        assert "--runner is for GitHub Actions only" in capsys.readouterr().err

    def test_runner_builds_where_it_runs(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                         capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        with pytest.raises(SystemExit) as refused:
            script.XcodeRun.from_argv(["--runner", "--worktree", "engineer-2"])
        assert refused.value.code == 2
        assert "give no --worktree" in capsys.readouterr().err

    def test_a_runner_run_needs_no_item_and_no_build_queue(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                           tmp_path: Path) -> None:
        root = tmp_path / "beside" / "fx-isoscope"
        (root / script.PROJECT).mkdir(parents=True)
        (root.parent / script.SCOPEKIT).mkdir()
        (root / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.delenv(script.IN_SLOT, raising=False)
        monkeypatch.setattr(script, "WORKSPACE_ROOT", root)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--runner", "--suite", "unit"])
        monkeypatch.setattr(script.signal, "signal", lambda signum, handler: None)
        monkeypatch.setattr(script, "through_build_queue", lambda run: pytest.fail("the runner skips the queue"))
        monkeypatch.setattr(script.XcodeRun, "execute", lambda self: 0)
        assert script.main() == 0

    @pytest.mark.parametrize("args, on_github", [
        (["--local", "false"], True),
        (["--local", "false", "--suite", "ui-1"], True),
        (["--local", "false", "--only", "FXIsoscopeTests/A"], True),
        ([], False),
        (["--local", "true"], False),
        (["--action", "build"], False),
        (["--action", "build-for-testing"], False),
        (["--action", "test-without-building"], False),
    ])
    def test_only_a_plain_test_goes_to_github(self, script: ModuleType, args: list[str], on_github: bool) -> None:
        assert script.XcodeRun.from_argv(args).on_github is on_github

    @pytest.mark.parametrize("args", [["--device", "iPhone 17"], ["--parallel", "2"]])
    def test_a_tuned_run_needs_local(self, script: ModuleType, args: list[str]) -> None:
        run = script.XcodeRun.from_argv([*args, "--local", "false"])
        assert "leave local true" in run.github_refusal()
        assert script.XcodeRun.from_argv(args).on_github is False

    def test_an_untuned_run_has_no_refusal(self, script: ModuleType) -> None:
        assert script.XcodeRun.from_argv(["--local", "false"]).github_refusal() is None

    @pytest.mark.parametrize("args, suite, filter", [
        (["--local", "false"], "unit", ""),
        (["--local", "false", "--suite", "ipad"], "ipad", ""),
        (["--local", "false", "--only", "FXIsoscopeUITests/StatesUITests"], "unit", "FXIsoscopeUITests/StatesUITests"),
    ])
    def test_main_hands_a_test_to_the_github_run(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                  tmp_path: Path, args: list[str], suite: str, filter: str) -> None:
        (tmp_path / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
        monkeypatch.delenv(script.IN_SLOT, raising=False)
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", *args])
        seen: list[tuple[Path, str, str]] = []

        class Fake:
            @classmethod
            def from_root(cls, root: Path, suite: str, filter: str = "") -> Fake:
                seen.append((root, suite, filter))
                return cls()

            def execute(self) -> int:
                return 5

        monkeypatch.setattr(script, "GitHubRun", Fake)
        monkeypatch.setattr(script, "through_build_queue", lambda run: pytest.fail("GitHub is not the queue"))
        assert script.main() == 5
        assert seen == [(tmp_path, suite, filter)]

    def test_main_refuses_a_tuned_github_run(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                              tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        (tmp_path / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--local", "false", "--parallel", "2"])
        assert script.main() == 2
        assert "refused: " in capsys.readouterr().out

    def test_a_build_has_no_test_flags(self, script: ModuleType) -> None:
        argv = argv_of(script, "--action", "build")
        assert argv[:2] == ["xcodebuild", "build"]
        assert "-resultBundlePath" not in argv and "-test-timeouts-enabled" not in argv
        assert "-collect-test-diagnostics" not in argv

    @pytest.mark.parametrize("args", [
        ["--suite", "ui-1", "--only", "FXIsoscopeTests"],
        ["--action", "build", "--suite", "ui-1"],
        ["--action", "build", "--parallel", "2"],
        ["--action", "build-for-testing", "--suite", "ui-2"],
        ["--action", "build-for-testing", "--only", "FXIsoscopeTests"],
        ["--action", "archive"],
        ["--suite", "everything"],
        ["--suite", "ui-3"],
        ["--parallel", "0"],
        ["--parallel", "two"],
        ["--parallel", "9"],
        ["--only", "-destination"],
        ["--device", "iPad Air (M4)"],
    ])
    def test_nonsense_is_refused(self, script: ModuleType, args: list[str]) -> None:
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(args)

    def test_no_priority_is_left_to_the_build_queue(self, script: ModuleType) -> None:
        run = script.XcodeRun.from_argv(["--item", "145125"])
        assert run.priority is None
        assert "--priority" not in script.queue_argv(run, "build-queue")

    def test_a_given_priority_is_passed_to_the_build_queue(self, script: ModuleType) -> None:
        argv = script.queue_argv(script.XcodeRun.from_argv(["--item", "145125", "--priority", "high"]),
                                  "build-queue")
        assert argv[argv.index("--priority") + 1] == "high"


class TestReport:
    def test_times_come_per_class_then_slowest(self, script: ModuleType) -> None:
        text = script.Report(argv=["xcodebuild", "test"], code=0, output=UI_LOG, elapsed=754.4).to_text()
        assert "wall clock: 12m 34s" in text
        assert "test times: 4 UI tests, 1m 28s in all" in text
        lines = text.splitlines()
        tree, states = lines.index("  TreeUITests: 2 tests, 1m 09s"), lines.index("  StatesUITests: 1 tests, 19.1s")
        assert tree < states, "the slowest class first"
        slowest = lines.index("slowest 4:")
        assert lines[slowest + 1] == "    61.2s  TreeUITests.testBack"
        assert lines[slowest + 4] == "     0.1s  IPadLayoutUITests.testSplit"

    def test_a_parallel_runs_lines_are_timed_too(self, script: ModuleType) -> None:
        output = ("Test case 'StatesUITests.testFirstRun()' passed on 'Clone 1 of iPhone 18 Pro - Runner (1)' (4.113 seconds)\n"
                  "Test case 'TreeUITests.testBack()' failed on 'Clone 2 of iPhone 18 Pro - Runner (2)' (61.250 seconds)\n")
        text = script.Report(argv=["x"], code=0, output=output, elapsed=70).to_text()
        assert "test times: 2 UI tests, 1m 05s in all" in text
        assert "    61.2s  TreeUITests.testBack" in text and "     4.1s  StatesUITests.testFirstRun" in text

    def test_failures_and_each_warning_once(self, script: ModuleType) -> None:
        text = script.Report(argv=["x"], code=65, output=UI_LOG, elapsed=3).to_text()
        assert "exit code: 65" in text and "wall clock: 3.0s" in text
        assert "failures (1):" in text and "testBack]' failed (61.250" in text
        assert "warnings (1):" in text

    def test_a_unit_run_has_no_ui_times(self, script: ModuleType) -> None:
        text = script.Report(argv=["x"], code=0, output="✔ Test a() passed after 0.001 seconds.\n", elapsed=20).to_text()
        assert "test times" not in text

    @pytest.mark.parametrize("half", ["ui-1", "ui-2"])
    def test_a_half_past_twenty_minutes_ends_by_saying_to_move_a_class(self, script: ModuleType, half: str) -> None:
        text = script.Report(argv=["x"], code=0, output=UI_LOG, elapsed=1500, half=half).to_text()
        assert text.splitlines()[-1] == f"{half} took 25 min: move a class between the halves (UI_FIRST_HALF)"

    def test_just_past_twenty_minutes_rounds_up(self, script: ModuleType) -> None:
        text = script.Report(argv=["x"], code=0, output=UI_LOG, elapsed=1201, half="ui-1").to_text()
        assert text.splitlines()[-1].startswith("ui-1 took 21 min:"), "never says 20 min for a run past the limit"

    @pytest.mark.parametrize(("half", "elapsed"), [("ui-2", 1200), (None, 1700)])
    def test_no_rebalance_line_within_twenty_minutes_or_outside_a_half(self, script: ModuleType, half: str | None,
                                                                        elapsed: float) -> None:
        text = script.Report(argv=["x"], code=0, output=UI_LOG, elapsed=elapsed, half=half).to_text()
        assert "move a class" not in text

    def test_a_long_output_shows_its_tail(self, script: ModuleType) -> None:
        output = "\n".join(f"line {n}" for n in range(500))
        text = script.Report(argv=["x"], code=0, output=output, elapsed=1).to_text()
        assert f"(showing the last {script.TAIL_LINES} of 500 lines)" in text
        assert text.endswith("line 499") and "line 10\n" not in text


def git(cwd: Path, *args: str) -> None:
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args], cwd=cwd, check=True,
                   capture_output=True)


@pytest.fixture
def repo(script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Path:
    """
    A main checkout with one worktree, worktrees/engineer-2, each with its project.yml.
    """
    main = tmp_path / "repo"
    main.mkdir()
    git(main, "init", "-q", "-b", "main")
    (main / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
    git(main, "add", "project.yml")
    git(main, "commit", "-q", "-m", "one")
    git(main, "worktree", "add", "-q", "worktrees/engineer-2", "-b", "two")
    (main / "worktrees" / script.SCOPEKIT).symlink_to(tmp_path / script.SCOPEKIT)
    monkeypatch.setattr(script, "WORKSPACE_ROOT", main)
    return main


@pytest.fixture(autouse=True)
def scopekit(script: ModuleType, tmp_path: Path) -> Path:
    """
    fx-scopekit beside every checkout a test builds: tmp_path, and repo's main checkout.
    """
    for folder in (tmp_path.parent / script.SCOPEKIT, tmp_path / script.SCOPEKIT):
        folder.mkdir(exist_ok=True)
    return tmp_path / script.SCOPEKIT


class TestWorktree:
    def test_without_one_it_builds_the_main_checkout(self, script: ModuleType, repo: Path) -> None:
        assert script.XcodeRun.from_argv([]).root == repo

    def test_a_worktree_test_run_gets_its_own_simulator(self, script: ModuleType, repo: Path) -> None:
        run = script.XcodeRun.from_argv(["--worktree", "engineer-2", "--only", "FXIsoscopeTests/A"])
        assert run.device == "FX Test engineer-2"
        assert "platform=iOS Simulator,name=FX Test engineer-2" in run.to_argv()
        assert script.XcodeRun.from_argv(["--only", "FXIsoscopeTests/A"]).device == script.DEFAULT_DEVICE
        named = script.XcodeRun.from_argv(["--worktree", "engineer-2", "--device", "iPad Air 11", "--suite", "unit"])
        assert named.device == "iPad Air 11", "a named device wins"
        assert script.XcodeRun.from_argv(["--worktree", "engineer-2", "--action", "build"]).device == \
            script.DEFAULT_DEVICE

    def test_a_listed_worktree_is_built_instead(self, script: ModuleType, repo: Path) -> None:
        assert script.XcodeRun.from_argv(["--worktree", "engineer-2", "--action", "build"]).root == \
            repo / "worktrees" / "engineer-2"
        assert script.XcodeRun.from_argv(["--worktree", "engineer-2", "--only", "FXIsoscopeTests/A"]).root == \
            repo / "worktrees" / "engineer-2"

    @pytest.mark.parametrize("name", ["engineer", "engineer-", "../engineer-2", "engineer-2/..", "reviewer-2",
                                      "engineer-2x", ""])
    def test_any_other_name_is_refused(self, script: ModuleType, repo: Path, name: str) -> None:
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(["--worktree", name])

    def test_a_folder_git_doesnt_list_is_refused(self, script: ModuleType, repo: Path,
                                                 capsys: pytest.CaptureFixture[str]) -> None:
        (repo / "worktrees" / "engineer-3").mkdir()
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(["--worktree", "engineer-3"])
        assert "no git worktree of this repo at worktrees/engineer-3/" in capsys.readouterr().err

    def test_a_link_to_a_listed_worktree_is_refused(self, script: ModuleType, repo: Path) -> None:
        (repo / "worktrees" / "engineer-4").symlink_to(repo / "worktrees" / "engineer-2")
        assert script.worktree_root("engineer-4") is None

    def test_when_git_fails_nothing_is_a_worktree(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                  repo: Path) -> None:
        monkeypatch.setattr(script.subprocess, "run",
                            lambda argv, **_: subprocess.CompletedProcess(argv, 128, "", "fatal: not a git repo"))
        assert script.worktree_root("engineer-2") is None

    def test_its_build_log_and_project_follow_it(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                 repo: Path, xcodebuild: FakeXcodebuild) -> None:
        tree = repo / "worktrees" / "engineer-2"
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--action", "build", "--item", "none",
                                                 "--worktree", "engineer-2"])
        made: list[Path] = []

        def run(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
            if argv[0] == "git":
                # Popen is the fake xcodebuild here, so git's answer is given
                return subprocess.CompletedProcess(argv, 0, f"worktree {repo}\n\nworktree {tree}\n", "")
            made.append(kwargs["cwd"])
            return subprocess.CompletedProcess(argv, 0, "ok", None)

        monkeypatch.setattr(script.subprocess, "run", run)
        assert script.main() == 0
        assert made == [tree], "the worktree's project is generated"
        assert xcodebuild.kwargs["cwd"] == tree
        assert (tree / script.LOG_FILE).is_file() and not (repo / script.LOG_FILE).exists()

    def test_without_the_scopekit_link_nothing_is_built(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                         repo: Path,
                                                         capsys: pytest.CaptureFixture[str]) -> None:
        (repo / "worktrees" / script.SCOPEKIT).unlink()
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--action", "build", "--item", "none",
                                                 "--worktree", "engineer-2"])
        assert script.main() == 2
        assert "link it: worktrees/fx-scopekit -> ../../fx-scopekit" in capsys.readouterr().out


class TestFrontMatter:
    def test_bad_arguments_are_refused_before_anything_runs(self, script: ModuleType,
                                                            monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--action", "nonsense"])
        with pytest.raises(SystemExit) as refused:
            script.main()
        assert refused.value.code == 2
        assert not (tmp_path / script.PROJECT).exists()

    def test_its_front_matter_is_plain_yaml(self) -> None:
        description = next(line for line in SCRIPT.read_text(encoding="utf-8").splitlines()
                           if line.startswith("# description: "))
        # a colon and a space in a plain scalar broke it once, and MICA dropped the tool
        assert ": " not in description.removeprefix("# description: ")
        assert "reported script" in description
        # a reported script has no unsandboxed parameter, and MICA refuses one that declares it
        assert "unsandboxed" not in SCRIPT.read_text(encoding="utf-8").split("# ---")[1]
        assert "guarded" not in description

    def test_it_lives_with_the_reported_scripts(self) -> None:
        live = Path(__file__).resolve().parents[2] / ".microspace"
        assert (live / "reported-scripts" / "xcode-test.py").is_file()
        assert not (live / "unsafe-scripts" / "xcode-test.py").exists()


class TestMain:
    def test_a_kill_becomes_an_exit(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                    tmp_path: Path) -> None:
        (tmp_path / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
        (tmp_path / script.PROJECT).mkdir()
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--item", "none", "--local", "true"])
        monkeypatch.setattr(script.XcodeRun, "execute", lambda self: 0)
        installed: dict[int, Any] = {}
        monkeypatch.setattr(script.signal, "signal", lambda signum, handler: installed.setdefault(signum, handler))
        assert script.main() == 0
        assert installed == {signal.SIGTERM: script.stop, signal.SIGINT: script.stop, signal.SIGHUP: script.stop}
        with pytest.raises(SystemExit) as stopped:
            script.stop(signal.SIGTERM, None)
        assert stopped.value.code == 128 + signal.SIGTERM

    def test_it_needs_the_project_yml(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                      tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test"])
        assert script.main() == 2
        assert "no project.yml" in capsys.readouterr().out

    @pytest.mark.parametrize(("made", "expected"), [(0, 0), (1, 1)])
    def test_a_missing_project_is_generated_first(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                  tmp_path: Path, made: int, expected: int,
                                                  xcodebuild: FakeXcodebuild) -> None:
        (tmp_path / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--action", "build", "--item", "none"])
        calls: list[list[str]] = []

        def run(argv: list[str], **_: Any) -> subprocess.CompletedProcess[str]:
            calls.append(argv)
            return subprocess.CompletedProcess(argv, made, "ok", None)

        monkeypatch.setattr(script.subprocess, "run", run)
        assert script.main() == expected
        assert calls == [["scripts/make-project", "--no-open"]]
        assert len(xcodebuild.runs) == (1 if made == 0 else 0), "a failed generation builds nothing"


class TestExecute:
    def test_it_runs_xcodebuild_and_reports(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                            tmp_path: Path, capsys: pytest.CaptureFixture[str],
                                            simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        stale = tmp_path / script.RESULT_BUNDLE
        stale.mkdir(parents=True)
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output = UI_LOG
        monkeypatch.setattr(script.time, "monotonic", itertools.chain([0.0], itertools.repeat(1300.0)).__next__)
        assert script.XcodeRun.from_argv(["--suite", "ui-2"]).execute() == 0
        assert not stale.exists(), "the last result bundle is cleared"
        assert "-only-testing:FXIsoscopeUITests" in xcodebuild.runs[0]
        assert xcodebuild.kwargs["cwd"] == tmp_path
        out = capsys.readouterr().out
        assert "test times: 4 UI tests" in out and "full log: build/xcode-test.log" in out
        assert "ui-2 took 22 min: move a class between the halves" in out, "the run passes its half to the report"
        assert (tmp_path / script.LOG_FILE).read_text(encoding="utf-8") == UI_LOG, "the whole output is kept"

    def test_a_run_that_overruns_is_killed_and_said(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                    tmp_path: Path, capsys: pytest.CaptureFixture[str],
                                                    simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output, xcodebuild.waits = "partial line\n", -1
        xcodebuild.on_start = lambda: simctl.booted.update(NEW="iPhone 18 Pro")
        # one check inside the deadline, then one past it
        monkeypatch.setattr(script.time, "monotonic", itertools.chain([0.0, 1000.0], itertools.repeat(2000.0)).__next__)
        assert script.XcodeRun.from_argv([]).execute() == 124
        assert xcodebuild.returncode == -signal.SIGKILL and xcodebuild.waits == -3, "killed at the second check"
        out = capsys.readouterr().out
        assert "partial line" in out and "timed out after 29 min" in out
        assert "partial line" in (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")
        assert simctl.booted == {"OTHER": "iPhone 17"}, "a timed-out run still shuts its simulator down"


class TestSimulators:
    def test_a_run_shuts_down_its_destination_only(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str], simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        simctl.booted["LEFT"] = "iPad Air 11"
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output, xcodebuild.code = "** TEST FAILED **\n", 65
        xcodebuild.on_start = lambda: simctl.booted.update(THEIRS="iPhone 18 Pro Max")
        assert script.XcodeRun.from_argv(["--device", "iPad Air 11"]).execute() == 65
        assert simctl.booted == {"OTHER": "iPhone 17", "THEIRS": "iPhone 18 Pro Max"}, "others' simulators stay up"
        assert ("--set", "testing", "shutdown", "all") not in simctl.calls, "no clones, so no other run's are touched"
        assert "simulators shut down: iPad Air 11" in capsys.readouterr().out

    def test_a_parallel_run_shuts_down_its_clones(self, script: ModuleType, simctl: FakeSimctl) -> None:
        script.shut_down("iPhone 18 Pro", 2)
        assert ("--set", "testing", "shutdown", "all") in simctl.calls

    def test_a_run_ending_leaves_another_runs_simulator_up(self, script: ModuleType, capsys: pytest.CaptureFixture[str],
                                                           simctl: FakeSimctl) -> None:
        simctl.booted.update(MINE="iPhone 18 Pro", THEIRS="iPhone 18 Pro Max")
        script.shut_down("iPhone 18 Pro", None)
        assert simctl.booted == {"OTHER": "iPhone 17", "THEIRS": "iPhone 18 Pro Max"}
        assert "simulators shut down: iPhone 18 Pro\n" in capsys.readouterr().out

    def test_a_kill_still_shuts_down(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                     simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.waits = -1
        xcodebuild.on_start = lambda: simctl.booted.update(NEW="iPhone 18 Pro")
        xcodebuild.on_check = lambda: script.stop(signal.SIGTERM, None)
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv([]).execute()
        assert xcodebuild.log == [("kill",)], "xcodebuild goes with it, at once"
        assert "start_new_session" not in xcodebuild.kwargs, "in the script's group, which MICA ends"
        assert "NEW" not in simctl.booted

    def test_nothing_booted_is_said(self, script: ModuleType, capsys: pytest.CaptureFixture[str],
                                    simctl: FakeSimctl) -> None:
        script.shut_down("iPhone 18 Pro", None)
        assert "simulators shut down: none booted" in capsys.readouterr().out

    def test_a_build_leaves_the_simulators_alone(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                 tmp_path: Path, simctl: FakeSimctl,
                                                 xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output = "** BUILD SUCCEEDED **"
        assert script.XcodeRun.from_argv(["--action", "build"]).execute() == 0
        assert script.XcodeRun.from_argv(["--action", "build-for-testing"]).execute() == 0
        assert simctl.calls == []

    def test_a_run_without_building_shuts_down_too(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                   tmp_path: Path, simctl: FakeSimctl,
                                                   xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output = "** TEST EXECUTE SUCCEEDED **"
        xcodebuild.on_start = lambda: simctl.booted.update(NEW="iPad Air 11")
        run_ = script.XcodeRun.from_argv(["--action", "test-without-building", "--device", "iPad Air 11"])
        assert run_.execute() == 0
        assert "NEW" not in simctl.booted

    @pytest.mark.parametrize("listing", ["", "not json"])
    def test_an_unreadable_list_is_nothing_booted(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                  listing: str) -> None:
        monkeypatch.setattr(script, "simctl", lambda *args: listing)
        assert script.booted() == {}

    @pytest.mark.parametrize(("outcome", "expected"), [(0, "out"), (1, ""), (None, "")])
    def test_simctl_gives_its_output_only_on_success(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                     outcome: int | None, expected: str) -> None:
        def run(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
            assert argv == ["xcrun", "simctl", "shutdown", "X"] and kwargs["timeout"] == script.SIMCTL_TIMEOUT
            if outcome is None:
                raise subprocess.TimeoutExpired(argv, 1)
            return subprocess.CompletedProcess(argv, outcome, "out", "")

        monkeypatch.setattr(script.subprocess, "run", run)
        monkeypatch.setattr(script, "load_sample", lambda: "== load ==\n")
        assert script.simctl("shutdown", "X") == expected

    def test_a_simctl_with_no_answer_says_so_with_the_load(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                           capsys: pytest.CaptureFixture[str]) -> None:
        def run(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
            raise subprocess.TimeoutExpired(argv, 1)

        monkeypatch.setattr(script.subprocess, "run", run)
        monkeypatch.setattr(script, "load_sample", lambda: "== load ==\n")
        assert script.simctl("bootstatus", "X") == ""
        said = capsys.readouterr().out
        assert f"simctl bootstatus X: no answer within {script.SIMCTL_TIMEOUT} s" in said
        assert "== load ==" in said

    def test_simctl_checked_reports_a_stall_like_simctl(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                        capsys: pytest.CaptureFixture[str]) -> None:
        def run(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
            raise subprocess.TimeoutExpired(argv, 1)

        monkeypatch.setattr(script.subprocess, "run", run)
        monkeypatch.setattr(script, "load_sample", lambda: "== load ==\n")
        assert script.simctl_checked("create", "X") == (script.TIMED_OUT_CODE, f"no answer within {script.SIMCTL_TIMEOUT} s")
        said = capsys.readouterr().out
        assert "simctl create X: no answer" in said and "== load ==" in said

    def test_simctl_checked_says_a_slow_call(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                             capsys: pytest.CaptureFixture[str]) -> None:
        clock = iter([0.0, 11.0])
        monkeypatch.setattr(script.time, "monotonic", lambda: next(clock))
        monkeypatch.setattr(script.subprocess, "run",
                            lambda argv, **kwargs: subprocess.CompletedProcess(argv, 1, "o", "e"))
        assert script.simctl_checked("delete", "X") == (1, "oe")
        assert "simctl delete X: 11 s (exit 1)" in capsys.readouterr().out

    @pytest.mark.parametrize(("took", "says"), [(1.0, False), (11.0, True)])
    def test_only_a_slow_simctl_is_said(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                        capsys: pytest.CaptureFixture[str], took: float, says: bool) -> None:
        clock = iter([0.0, took])
        monkeypatch.setattr(script.time, "monotonic", lambda: next(clock))
        monkeypatch.setattr(script.subprocess, "run",
                            lambda argv, **kwargs: subprocess.CompletedProcess(argv, 0, "out", ""))
        assert script.simctl("boot", "X") == "out"
        assert ("simctl boot X: 11 s (exit 0)" in capsys.readouterr().out) is says


class TestSimulatorHealth:
    @pytest.mark.parametrize("cache", ["empty", "missing"])
    def test_a_gone_cache_refuses_before_booting(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                 tmp_path: Path, capsys: pytest.CaptureFixture[str],
                                                 simctl: FakeSimctl, xcodebuild: FakeXcodebuild, cache: str) -> None:
        if cache == "empty":
            (tmp_path / "dyld").mkdir()
        monkeypatch.setattr(script, "DYLD_CACHE", tmp_path / "dyld")
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        assert script.XcodeRun.from_argv([]).execute() == script.CACHE_GONE_CODE
        out = capsys.readouterr().out
        assert "shared library cache is gone" in out and "sim-repair" in out and "154028" in out
        assert simctl.calls == [] and xcodebuild.runs == [], "nothing booted, nothing run"

    def test_a_runner_run_does_not_look_for_the_macs_cache(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                          tmp_path: Path, simctl: FakeSimctl,
                                                          xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(script, "DYLD_CACHE", tmp_path / "dyld")
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        assert script.XcodeRun.from_argv(["--runner"]).execute() == 0
        assert len(xcodebuild.runs) == 1

    def test_a_build_needs_no_cache(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                    simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "DYLD_CACHE", tmp_path / "dyld")
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        assert script.XcodeRun.from_argv(["--action", "build"]).execute() == 0
        assert len(xcodebuild.runs) == 1

    def test_the_first_springboard_crash_stops_the_run(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str], simctl: FakeSimctl, xcodebuild: FakeXcodebuild,
            crash_reports: Path) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        crash = crash_reports / "SpringBoard-2026-12-06-003000.ips"

        def crashes() -> None:
            crash.write_text("{}", encoding="utf-8")
            # later than the run's start, whatever the file system's clock granularity
            os.utime(crash, (time.time() + 10, time.time() + 10))

        xcodebuild.output, xcodebuild.waits = "launching\n", -1
        xcodebuild.on_start = lambda: simctl.booted.update(NEW="iPhone 18 Pro")
        xcodebuild.on_check = crashes
        assert script.XcodeRun.from_argv(["--suite", "ui-1"]).execute() == script.CRASHED_CODE
        assert xcodebuild.returncode == -signal.SIGKILL and xcodebuild.waits == -2, "killed at the first check after the crash"
        out = capsys.readouterr().out
        assert "SpringBoard crashed in the simulator (SpringBoard-2026-12-06-003000.ips)" in out
        assert "154028" in out and "launching" in out
        assert "SpringBoard crashed" in (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")
        assert "NEW" not in simctl.booted, "a stopped run still shuts its simulator down"

    def test_older_reports_and_other_crashes_let_the_run_go_on(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, simctl: FakeSimctl,
            xcodebuild: FakeXcodebuild, crash_reports: Path) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        old = crash_reports / "SpringBoard-2026-12-05-215000.ips"
        old.write_text("{}", encoding="utf-8")
        os.utime(old, (0, 0))
        xcodebuild.output, xcodebuild.waits = "** TEST SUCCEEDED **", 2
        xcodebuild.on_check = lambda: (crash_reports / "PosterBoard-2026-12-06-003000.ips").write_text(
            "{}", encoding="utf-8")
        assert script.XcodeRun.from_argv([]).execute() == 0
        assert xcodebuild.returncode == 0 and xcodebuild.waits == 0

    @pytest.mark.parametrize(("partial", "kept"), [(b"partial \xff", "partial �"), ("partial", "partial"),
                                                   (None, "")])
    @pytest.mark.parametrize("stop", ["crash", "deadline"])
    def test_a_pipe_held_past_the_kill_does_not_hang(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, simctl: FakeSimctl,
            xcodebuild: FakeXcodebuild, crash_reports: Path, partial: str | bytes | None, kept: str,
            stop: str) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        if stop == "crash":
            crash = crash_reports / "SpringBoard-2026-12-06-003000.ips"
            crash.write_text("{}", encoding="utf-8")
            os.utime(crash, (time.time() + 10, time.time() + 10))
        else:
            monkeypatch.setattr(script, "RUN_TIMEOUT", 0)
        xcodebuild.waits, xcodebuild.pipe_held, xcodebuild.partial = -1, True, partial
        xcodebuild.on_start = lambda: simctl.booted.update(NEW="iPhone 18 Pro")
        expected = script.CRASHED_CODE if stop == "crash" else script.TIMED_OUT_CODE
        assert script.XcodeRun.from_argv(["--suite", "ui-1"]).execute() == expected
        assert xcodebuild.waited, "reaped without the pipe's end"
        log = (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")
        assert log.startswith(kept + "\n")
        assert ("SpringBoard crashed" if stop == "crash" else "timed out") in log
        assert "NEW" not in simctl.booted, "the simulators still shut down"

    def test_a_report_gone_before_it_is_read_is_old(self, script: ModuleType, tmp_path: Path) -> None:
        gone = tmp_path / "SpringBoard-gone.ips"
        gone.symlink_to(tmp_path / "nowhere")
        assert script.modified(gone) == 0.0
        assert script.CrashWatch(folder=tmp_path, since=1.0).first_crash() is None



def run_main(script: ModuleType, monkeypatch: pytest.MonkeyPatch, root: Path, *args: str) -> int:
    (root / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
    (root / script.PROJECT).mkdir(exist_ok=True)
    monkeypatch.setattr(script, "WORKSPACE_ROOT", root)
    monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--action", "build", "--local", "true", *args])
    monkeypatch.setattr(script.signal, "signal", lambda signum, handler: None)
    return script.main()


class TestBuildQueueArguments:
    def test_the_item_and_its_priority_are_kept(self, script: ModuleType) -> None:
        run = script.XcodeRun.from_argv(["--item", "051737", "--priority", "high", "--only", "X/Y"])
        assert (run.item, run.priority) == ("051737", "high")
        assert script.XcodeRun.from_argv(["--action", "build", "--item", "none"]).priority is None
        assert script.XcodeRun.from_argv(["--suite", "ui-1", "--item", "none"]).item == "none"

    def test_no_item_no_slot(self, script: ModuleType) -> None:
        assert script.XcodeRun.from_argv([]).item is None

    def test_a_build_of_several_items_lists_them_all(self, script: ModuleType) -> None:
        run = script.XcodeRun.from_argv(["--item", "014302,031111,031427,031428", "--priority", "high"])
        assert (run.item, run.priority) == ("014302,031111,031427,031428", "high")

    @pytest.mark.parametrize("args", [["--item", "51737"], ["--item", "abcdef"], ["--item", "--only"],
                                      ["--item", "051737", "--priority", "urgent"],
                                      ["--item", "014302, 031111"], ["--item", "014302,"], ["--item", ",014302"],
                                      ["--item", "014302,,031111"], ["--item", "014302,none"],
                                      ["--item", "none,014302"], ["--item", "014302;031111"],
                                      ["--item", "014302\n"]])
    def test_a_bad_item_or_priority_is_refused(self, script: ModuleType, args: list[str]) -> None:
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(args)

    def test_the_front_matter_requires_the_item(self) -> None:
        front = SCRIPT.read_text(encoding="utf-8").split("# ---")[1]
        assert "#   - name: item\n#     arg-type: string\n#     description: \"unless `local` is false" in front
        assert "#   - name: local\n" in front
        assert "#   - name: priority\n" in front


class FakeBuildQueue:
    """
    `build-queue run` as a process: it records how it was started, and ends with `code` unless a wait is cut short.
    """

    def __init__(self) -> None:
        self.argv:        list[str]            = []
        self.kwargs:      dict[str, Any]       = {}
        self.code:        int                  = 0
        self.cut_short:   BaseException | None = None
        self.stuck:       bool                 = False
        self.log:         list[str]            = []
        self.returncode:  int | None           = None

    def __call__(self, argv: list[str], **kwargs: Any) -> Self:
        self.argv, self.kwargs = argv, kwargs
        return self

    def wait(self, timeout: float | None = None) -> int:
        if self.cut_short and self.returncode is None:
            cut, self.cut_short = self.cut_short, None
            raise cut
        if self.stuck and timeout is not None:
            raise subprocess.TimeoutExpired("build-queue", timeout)
        if self.returncode is None:
            self.returncode = self.code
        return self.returncode

    def poll(self) -> int | None:
        return self.returncode

    def terminate(self) -> None:
        self.log.append("terminate")

    def kill(self) -> None:
        self.log.append("kill")
        self.returncode = -signal.SIGKILL


class TestBuildQueueRun:
    @pytest.fixture
    def outside(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                tmp_path_factory: pytest.TempPathFactory) -> FakeBuildQueue:
        """
        The first copy of the script, started by the agent: it is not yet inside `build-queue run`.
        """
        monkeypatch.delenv(script.IN_SLOT)
        installed = str(tmp_path_factory.mktemp("bin") / "build-queue")
        monkeypatch.setattr(script.shutil, "which", lambda name: installed if name == "build-queue" else None)
        fake = FakeBuildQueue()
        monkeypatch.setattr(script.subprocess, "Popen", fake)
        return fake

    def test_a_run_with_no_item_is_refused_before_anything(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                           tmp_path: Path, capsys: pytest.CaptureFixture[str],
                                                           outside: FakeBuildQueue,
                                                           xcodebuild: FakeXcodebuild) -> None:
        assert run_main(script, monkeypatch, tmp_path) == script.NO_ITEM_CODE
        assert "name the backlog item" in capsys.readouterr().out
        assert outside.argv == []

    def test_it_runs_itself_through_build_queue_run_with_a_heavy_slot_for_a_build(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            outside: FakeBuildQueue) -> None:
        assert run_main(script, monkeypatch, tmp_path, "--item", "051737", "--priority", "high") == 0
        assert outside.argv == [shutil.which("build-queue"), "--command", "run",
                                "--item", "051737", "--size", "2", "--priority", "high", "--minutes", "30",
                                "--run", "xcode-test build", "--",
                                sys.executable, "-E", "-s", str(SCRIPT.resolve()),
                                "--action", "build", "--local", "true", "--item", "051737", "--priority", "high"]
        assert abs(float(outside.kwargs["env"][script.IN_SLOT]) - time.time()) < 60, \
            "the marker is when the call began: the copy inside the slot builds, and never queues again"
        assert outside.kwargs["env"]["MICA_MICROSPACE_ROOT"]

    @pytest.mark.parametrize(("args", "label"), [
        (["--action", "test", "--suite", "unit"], "xcode-test test unit"),
        (["--action", "test", "--suite", "ui-1"], "xcode-test test ui-1"),
        (["--action", "test-without-building", "--suite", "ui-2"], "xcode-test test-without-building ui-2"),
        (["--action", "test", "--only", "FXIsoscopeUITests/StatesUITests"],
         "xcode-test test FXIsoscopeUITests/StatesUITests"),
        (["--action", "preview", "--screen", "agent"], "xcode-test preview agent"),
    ])
    def test_the_claim_records_the_command_it_runs(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                   tmp_path: Path, outside: FakeBuildQueue, args: list[str],
                                                   label: str) -> None:
        assert run_main(script, monkeypatch, tmp_path, "--item", "044548", *args) == 0
        assert outside.argv[outside.argv.index("--run") + 1] == label

    @pytest.mark.parametrize("action", ["build", "build-for-testing", "preview"])
    def test_a_build_claims_size_2(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                   outside: FakeBuildQueue, action: str) -> None:
        extra = ["--screen", "agent"] if action == "preview" else []
        assert run_main(script, monkeypatch, tmp_path, "--item", "073430", "--action", action, *extra) == 0
        assert outside.argv[outside.argv.index("--size") + 1] == "2"

    @pytest.mark.parametrize("action", ["test", "test-without-building"])
    def test_a_test_run_claims_size_1_even_when_it_builds_first(self, script: ModuleType,
                                                                monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                                                outside: FakeBuildQueue, action: str) -> None:
        assert run_main(script, monkeypatch, tmp_path, "--item", "073430", "--action", action) == 0
        assert outside.argv[outside.argv.index("--size") + 1] == "1"

    def test_a_build_of_several_items_is_queued_as_one(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                       tmp_path: Path, outside: FakeBuildQueue) -> None:
        assert run_main(script, monkeypatch, tmp_path, "--item", "014302,031111") == 0
        assert outside.argv[outside.argv.index("--item") + 1] == "014302,031111"
        assert "--priority" not in outside.argv

    @pytest.mark.parametrize("code", [1, 65, 124])
    def test_the_runs_exit_code_passes_through(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                               tmp_path: Path, outside: FakeBuildQueue, code: int) -> None:
        outside.code = code
        assert run_main(script, monkeypatch, tmp_path, "--item", "none") == code

    @pytest.mark.parametrize(("code", "shown"), [(-signal.SIGKILL, 137), (-signal.SIGTERM, 143)])
    def test_a_run_killed_by_a_signal_exits_as_the_shell_shows_it(self, script: ModuleType,
                                                                  monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                                                  outside: FakeBuildQueue, code: int,
                                                                  shown: int) -> None:
        outside.code = code
        assert run_main(script, monkeypatch, tmp_path, "--item", "none") == shown

    def test_its_own_output_is_not_captured(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                            tmp_path: Path, outside: FakeBuildQueue) -> None:
        run_main(script, monkeypatch, tmp_path, "--item", "none")
        assert "stdout" not in outside.kwargs and "stderr" not in outside.kwargs, "the output goes straight to the caller"

    def test_a_second_stop_signal_cannot_cut_off_the_shutdown(self, script: ModuleType,
                                                              monkeypatch: pytest.MonkeyPatch) -> None:
        handlers: dict[int, Any] = {}
        monkeypatch.setattr(script.signal, "signal", lambda signum, handler: handlers.update({signum: handler}))
        with pytest.raises(SystemExit):
            script.stop(signal.SIGTERM, None)
        assert handlers == {signum: signal.SIG_IGN for signum in script.STOP_SIGNALS}

    def test_the_wait_for_the_slot_counts_against_the_calls_limit(self, script: ModuleType,
                                                                  monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.IN_SLOT, str(time.time() - 600))
        left = script.run_deadline(0.0)
        assert left == pytest.approx(script.RUN_TIMEOUT - 600, abs=5)

    def test_with_no_wait_the_whole_limit_is_left(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.delenv(script.IN_SLOT)
        assert script.run_deadline(0.0) == pytest.approx(script.RUN_TIMEOUT, abs=5)

    def test_the_copy_says_how_long_it_waited(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                              tmp_path: Path, capsys: pytest.CaptureFixture[str],
                                              xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setenv(script.IN_SLOT, str(time.time() - 300))
        assert run_main(script, monkeypatch, tmp_path, "--item", "none") == 0
        assert "waited 300 s for the build slot" in capsys.readouterr().out

    def test_inside_the_slot_it_builds_and_queues_nothing(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                          tmp_path: Path, xcodebuild: FakeXcodebuild) -> None:
        assert run_main(script, monkeypatch, tmp_path, "--item", "none") == 0
        assert len(xcodebuild.runs) == 1
        assert "build-queue" not in " ".join(xcodebuild.runs[0])

    @pytest.mark.parametrize("signum", [signal.SIGTERM, signal.SIGINT, signal.SIGHUP])
    def test_a_stop_ends_the_queued_run_so_the_tool_frees_the_slot(self, script: ModuleType,
                                                                  monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                                                  outside: FakeBuildQueue, signum: int) -> None:
        outside.cut_short = SystemExit(128 + signum)
        with pytest.raises(SystemExit) as stopped:
            run_main(script, monkeypatch, tmp_path, "--item", "none")
        assert stopped.value.code == 128 + signum
        assert outside.log == ["terminate"]

    def test_a_queued_run_that_ignores_the_stop_is_killed(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                          tmp_path: Path, outside: FakeBuildQueue) -> None:
        outside.cut_short, outside.stuck = SystemExit(143), True
        with pytest.raises(SystemExit):
            run_main(script, monkeypatch, tmp_path, "--item", "none")
        assert outside.log == ["terminate", "kill"]

    def test_without_the_build_queue_nothing_is_built(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                       tmp_path: Path, capsys: pytest.CaptureFixture[str],
                                                       outside: FakeBuildQueue) -> None:
        monkeypatch.setattr(script.shutil, "which", lambda name: None)
        assert run_main(script, monkeypatch, tmp_path, "--item", "none") == script.QUEUE_ERR_CODE
        assert "is not on PATH" in capsys.readouterr().out
        assert outside.argv == []

    def test_the_build_queue_comes_from_path_not_an_installed_file(self, script: ModuleType) -> None:
        text = SCRIPT.read_text(encoding="utf-8")
        assert "build-queue.py" not in text
        assert "safe-scripts/build-queue" not in text
        assert script.BUILD_QUEUE == "build-queue"


class TestPosterBoard:
    @pytest.mark.parametrize(("disabled", "said"), [("", True), ('"com.apple.PosterBoard" => disabled', False)])
    def test_the_destination_is_booted_and_posterboard_disabled_once(self, script: ModuleType,
                                                                     monkeypatch: pytest.MonkeyPatch,
                                                                     capsys: pytest.CaptureFixture[str],
                                                                     disabled: str, said: bool) -> None:
        calls: list[tuple[str, ...]] = []

        def simctl(*args: str) -> str:
            calls.append(args)
            match args:
                case ("list", "devices", "available", "--json"):
                    return json.dumps({"devices": {"iOS": [{"udid": "U1", "name": "iPhone 18 Pro"},
                                                           {"udid": "U2", "name": "iPhone 17"}]}})
                case ("spawn", _, "launchctl", "print-disabled", "system"):
                    return disabled
            return ""

        def checked(*args: str, **kwargs: Any) -> tuple[int, str]:
            calls.append(args)
            assert script.BOOT_WAIT - 5 <= kwargs["timeout"] <= script.BOOT_WAIT
            return 0, ""

        monkeypatch.setattr(script, "simctl", simctl)
        monkeypatch.setattr(script, "simctl_checked", checked)
        script.silence_posterboard("iPhone 18 Pro")
        assert ("boot", "U1") in calls and ("bootstatus", "U1", "-b") in calls
        assert all("U2" not in call for call in calls)
        assert (("spawn", "U1", "launchctl", "disable", "system/com.apple.PosterBoard") in calls) == said
        assert ("PosterBoard disabled in iPhone 18 Pro" in capsys.readouterr().out) == said

    def test_a_name_in_the_list_twice_boots_the_first_device_only(self, script: ModuleType,
                                                                  monkeypatch: pytest.MonkeyPatch) -> None:
        calls: list[tuple[str, ...]] = []

        def simctl(*args: str) -> str:
            calls.append(args)
            if args[:3] == ("list", "devices", "available"):
                return json.dumps({"devices": {"iOS-26": [{"udid": "U1", "name": "iPhone 18 Pro"}],
                                               "iOS-27": [{"udid": "U2", "name": "iPhone 18 Pro"}]}})
            return ""

        monkeypatch.setattr(script, "simctl", simctl)
        monkeypatch.setattr(script, "simctl_checked", lambda *args, **kwargs: (calls.append(args), (0, ""))[1])
        script.silence_posterboard("iPhone 18 Pro")
        assert all("U2" not in call for call in calls)

    @pytest.mark.parametrize("code", [124, 1])
    def test_a_boot_that_does_not_finish_fails_the_wait_and_asks_nothing_more(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
            code: int) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        calls: list[tuple[str, ...]] = []

        def simctl(*args: str) -> str:
            calls.append(args)
            return json.dumps({"devices": {"iOS": [{"udid": "U1", "name": "iPhone 18 Pro"}]}}) \
                if args[:3] == ("list", "devices", "available") else ""

        monkeypatch.setattr(script, "simctl", simctl)
        monkeypatch.setattr(script, "simctl_checked", lambda *args, **kwargs: (code, "no answer"))
        run = script.XcodeRun.from_argv(["--runner", "--step", "simulator", "--suite", "unit"])
        assert run.setup_step() == script.SIMULATOR_NOT_READY_CODE
        out = capsys.readouterr().out
        assert f"error: iPhone 18 Pro (U1) had not finished booting (bootstatus exit {code}" in out
        assert "no answer" in out and "simulator ready" not in out
        assert not any("spawn" in call for call in calls)

    def test_the_wait_is_what_is_left_after_the_calls_before_it(self, script: ModuleType,
                                                                monkeypatch: pytest.MonkeyPatch) -> None:
        clock = iter([0.0, 100.0])
        monkeypatch.setattr(script.time, "perf_counter", lambda: next(clock))
        waits: list[int] = []
        monkeypatch.setattr(script, "simctl", lambda *args: json.dumps({"devices": {"iOS": [
            {"udid": "U1", "name": "iPhone 18 Pro"}]}}) if args[:3] == ("list", "devices", "available") else "")
        monkeypatch.setattr(script, "simctl_checked", lambda *args, timeout: (waits.append(timeout), (1, ""))[1])
        script.silence_posterboard("iPhone 18 Pro")
        assert waits == [script.BOOT_WAIT - 100]


    def test_the_boot_step_asks_for_the_boot_and_returns(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                         capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        calls: list[tuple[str, ...]] = []

        def simctl(*args: str) -> str:
            calls.append(args)
            if args[:3] == ("list", "devices", "available"):
                return json.dumps({"devices": {"iOS": [{"udid": "U1", "name": "iPhone 18 Pro"}]}})
            return json.dumps({"devices": {}}) if args[:3] == ("list", "devices", "booted") else ""

        monkeypatch.setattr(script, "simctl", simctl)
        monkeypatch.setattr(script, "silence_posterboard", lambda destination: pytest.fail("the boot step must not wait"))
        run = script.XcodeRun.from_argv(["--runner", "--step", "boot", "--suite", "unit"])
        assert run.setup_step() == 0
        assert ("boot", "U1") in calls and not any("bootstatus" in call for call in calls)
        assert "simulator iPhone 18 Pro (U1) is starting" in capsys.readouterr().out

    def test_the_boot_step_leaves_a_booted_simulator_alone(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        calls: list[tuple[str, ...]] = []

        def simctl(*args: str) -> str:
            calls.append(args)
            if args[:3] == ("list", "devices", "available"):
                return json.dumps({"devices": {"iOS": [{"udid": "U1", "name": "iPhone 18 Pro"}]}})
            return json.dumps({"devices": {"iOS": [{"udid": "U1", "name": "iPhone 18 Pro"}]}})

        monkeypatch.setattr(script, "simctl", simctl)
        assert script.start_boot("iPhone 18 Pro") == 0
        assert ("boot", "U1") not in calls

    def test_unused_services_are_switched_off_one_short_call_each(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                                  capsys: pytest.CaptureFixture[str]) -> None:
        calls: list[tuple[tuple[str, ...], int]] = []
        monkeypatch.setattr(script, "first_device", lambda destination: "U1")
        monkeypatch.setattr(script, "simctl_checked", lambda *args, timeout: (calls.append((args, timeout)) or (1, "no such")))
        script.quiet_services("iPhone 18 Pro", time.perf_counter() + 1000)
        assert {timeout for _, timeout in calls} == {script.QUIET_TIMEOUT}
        for label in script.QUIET_SERVICES:
            assert (("spawn", "U1", "launchctl", "disable", f"system/{label}"), script.QUIET_TIMEOUT) in calls
            assert (("spawn", "U1", "launchctl", "bootout", f"system/{label}"), script.QUIET_TIMEOUT) in calls
        out = capsys.readouterr().out
        assert "tried to switch off" in out
        assert "service disable system/com.apple.passd: exit 1" in out and "service bootout system/com.apple.passd: exit 1" in out

    def test_no_simulator_means_no_services_to_switch_off(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(script, "first_device", lambda destination: None)
        monkeypatch.setattr(script, "simctl_checked", lambda *args, **kwargs: pytest.fail("no simulator, no call"))
        script.quiet_services("iPhone 18 Pro", time.perf_counter() + 1000)

    def test_services_are_left_alone_once_the_waits_deadline_has_passed(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                                        capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "first_device", lambda destination: "U1")
        monkeypatch.setattr(script, "simctl_checked", lambda *args, **kwargs: pytest.fail("no time, no call"))
        script.quiet_services("iPhone 18 Pro", time.perf_counter() - 1)
        assert "no time left" in capsys.readouterr().out

    def test_a_call_never_outlasts_what_is_left_of_the_deadline(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        timeouts: list[int] = []
        monkeypatch.setattr(script, "first_device", lambda destination: "U1")
        monkeypatch.setattr(script, "simctl_checked", lambda *args, timeout: (timeouts.append(timeout) or (0, "")))
        script.quiet_services("iPhone 18 Pro", time.perf_counter() + 5.5)
        assert timeouts and max(timeouts) <= 5

    RT = "com.apple.CoreSimulator.SimRuntime."
    PHONE = "iPhone 18 Pro"
    PAD = "iPad Air 11-inch (M4)"

    def trim_world(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, devices: dict[str, list[dict[str, str]]],
                   runtimes: dict[str, dict[str, str]], fails: set[str] = frozenset()) -> tuple[list[tuple[str, ...]], list[int]]:
        """
        A fake simctl_checked answering the two listings, and recording each delete (and every call's limit).
        """
        deleted: list[tuple[str, ...]] = []
        limits: list[int] = []

        def checked(*args: str, timeout: int) -> tuple[int, str]:
            limits.append(timeout)
            if args[:2] == ("list", "devices"):
                return 0, json.dumps({"devices": devices})
            if args[:2] == ("runtime", "list"):
                return 0, json.dumps(runtimes)
            deleted.append(args)
            return (1, "busy") if args[-1] in fails else (0, "")

        monkeypatch.setattr(script, "simctl_checked", checked)
        return deleted, limits

    def two_runtimes(self) -> dict[str, list[dict[str, str]]]:
        return {
            f"{self.RT}iOS-26-4": [{"udid": "OLD", "name": self.PHONE}],
            f"{self.RT}iOS-27-0": [{"udid": "PHONE", "name": self.PHONE}, {"udid": "PAD", "name": self.PAD},
                                   {"udid": "MAX", "name": "iPhone 18 Pro Max"}],
            f"{self.RT}tvOS-27-0": [{"udid": "TV", "name": "Apple TV"}]}

    def test_only_the_suites_two_devices_on_the_latest_ios_are_kept(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                                    capsys: pytest.CaptureFixture[str]) -> None:
        deleted, _ = self.trim_world(script, monkeypatch, self.two_runtimes(), {})
        assert script.trim_devices() == 0
        assert sorted(args[1] for args in deleted) == ["MAX", "OLD", "TV"]
        assert "deleted 3 of 3" in capsys.readouterr().out

    def test_a_newer_runtime_with_none_of_our_devices_is_never_the_one_kept(self, script: ModuleType,
                                                                            monkeypatch: pytest.MonkeyPatch) -> None:
        devices = self.two_runtimes() | {f"{self.RT}iOS-28-0": [{"udid": "OTHER", "name": "iPhone 17"}]}
        assert set(script.kept_runtimes(devices).values()) == {f"{self.RT}iOS-27-0"}
        runtimes = {key: {"platformIdentifier": script.IOS_PLATFORM, "runtimeIdentifier": f"{self.RT}iOS-{key}"}
                    for key in ("28-0", "27-0")}
        deleted, _ = self.trim_world(script, monkeypatch, devices, runtimes)
        script.trim_runtimes()
        assert deleted == [("runtime", "delete", "28-0")], "the newer, empty one goes; ours stays"
        deleted.clear()
        script.trim_devices()
        assert "OTHER" in [args[1] for args in deleted] and "PHONE" not in [args[1] for args in deleted]

    def test_with_none_of_our_devices_on_any_runtime_nothing_is_deleted(self, script: ModuleType,
                                                                        monkeypatch: pytest.MonkeyPatch,
                                                                        capsys: pytest.CaptureFixture[str]) -> None:
        devices = {f"{self.RT}iOS-27-0": [{"udid": "A", "name": "iPhone 17"}]}
        runtimes = {"N": {"platformIdentifier": script.IOS_PLATFORM, "runtimeIdentifier": f"{self.RT}iOS-27-0"},
                    "T": {"platformIdentifier": "tv", "runtimeIdentifier": f"{self.RT}tvOS-27-0"}}
        deleted, _ = self.trim_world(script, monkeypatch, devices, runtimes)
        assert script.trim_devices() == 0 and script.trim_runtimes() == 0
        assert deleted == []
        assert capsys.readouterr().out.count("deleted") == 2, "each step says it deleted nothing"

    def test_a_device_that_will_not_delete_is_said_and_the_step_goes_on(self, script: ModuleType,
                                                                       monkeypatch: pytest.MonkeyPatch,
                                                                       capsys: pytest.CaptureFixture[str]) -> None:
        devices = {f"{self.RT}iOS-27-0": [{"udid": "K", "name": self.PHONE}, {"udid": "A", "name": "iPhone 17"},
                                          {"udid": "B", "name": "iPhone 16"}]}
        self.trim_world(script, monkeypatch, devices, {}, fails={"A"})
        assert script.trim_devices() == 0
        out = capsys.readouterr().out
        assert "not deleted: iPhone 17" in out and "deleted 1 of 2" in out

    def test_deletes_stop_when_the_budget_is_spent(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                   capsys: pytest.CaptureFixture[str]) -> None:
        devices = {f"{self.RT}iOS-27-0": [{"udid": "K", "name": self.PHONE}, {"udid": "A", "name": "iPhone 17"}]}
        deleted, _ = self.trim_world(script, monkeypatch, devices, {})
        monkeypatch.setattr(script, "TRIM_DEVICES_BUDGET", 0.0)
        assert script.trim_devices() == 0
        assert deleted == []

    def test_no_call_outlasts_what_is_left_of_a_trim_steps_budget(self, script: ModuleType,
                                                                  monkeypatch: pytest.MonkeyPatch) -> None:
        for budget in ("TRIM_DEVICES_BUDGET", "TRIM_RUNTIMES_BUDGET"):
            monkeypatch.setattr(script, budget, 5.5)
        runtimes = {"N": {"platformIdentifier": script.IOS_PLATFORM, "runtimeIdentifier": f"{self.RT}iOS-27-0"},
                    "O": {"platformIdentifier": script.IOS_PLATFORM, "runtimeIdentifier": f"{self.RT}iOS-26-4"}}
        _, limits = self.trim_world(script, monkeypatch, self.two_runtimes(), runtimes, fails={"O"})
        rooted: list[float] = []
        monkeypatch.setattr(script, "sudo_simctl", lambda *args, timeout: (rooted.append(timeout) or (1, "no")))
        script.trim_devices()
        script.trim_runtimes()
        assert limits and max(limits) <= 5 and rooted and max(rooted) <= 5

    def test_the_trim_budgets_are_under_their_steps_limits(self, script: ModuleType) -> None:
        assert script.TRIM_DEVICES_BUDGET <= 2 * 60 - 20 and script.TRIM_RUNTIMES_BUDGET <= 3 * 60 - 20

    def test_every_runtime_but_ours_is_deleted_with_sudo_when_plain_fails(self, script: ModuleType,
                                                                          monkeypatch: pytest.MonkeyPatch,
                                                                          capsys: pytest.CaptureFixture[str]) -> None:
        runtimes = {"N": {"platformIdentifier": script.IOS_PLATFORM, "runtimeIdentifier": f"{self.RT}iOS-27-0"},
                    "O": {"platformIdentifier": script.IOS_PLATFORM, "runtimeIdentifier": f"{self.RT}iOS-26-4"},
                    "T": {"platformIdentifier": "com.apple.platform.appletvsimulator", "runtimeIdentifier": f"{self.RT}tvOS-27-0"}}
        deleted, _ = self.trim_world(script, monkeypatch, self.two_runtimes(), runtimes, fails={"O", "T"})
        rooted: list[str] = []
        monkeypatch.setattr(script, "sudo_simctl", lambda *args, timeout: (rooted.append(args[2]) or (0 if args[2] == "O" else 1, "no")))
        assert script.trim_runtimes() == 0
        assert sorted(args[2] for args in deleted) == ["O", "T"] and sorted(rooted) == ["O", "T"]
        out = capsys.readouterr().out
        assert "deleted 1 of 2" in out and "not deleted: " in out

    def test_a_listing_that_will_not_parse_deletes_nothing(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(script, "simctl_checked", lambda *args, timeout: (0, "not json") if args[0] in ("list", "runtime")
                            else pytest.fail("nothing known, nothing deleted"))
        assert script.trim_devices() == 0 and script.trim_runtimes() == 0

    def test_each_kept_device_stays_on_its_own_newest_runtime(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        devices = {f"{self.RT}iOS-27-0": [{"udid": "P27", "name": self.PHONE}],
                   f"{self.RT}iOS-26-4": [{"udid": "P26", "name": self.PHONE}, {"udid": "PAD26", "name": self.PAD}]}
        assert script.kept_runtimes(devices) == {self.PHONE: f"{self.RT}iOS-27-0", self.PAD: f"{self.RT}iOS-26-4"}
        runtimes = {key: {"platformIdentifier": script.IOS_PLATFORM, "runtimeIdentifier": f"{self.RT}iOS-{key}"}
                    for key in ("27-0", "26-4", "25-0")}
        deleted, _ = self.trim_world(script, monkeypatch, devices, runtimes)
        script.trim_runtimes()
        assert deleted == [("runtime", "delete", "25-0")], "both runtimes kept"
        deleted.clear()
        script.trim_devices()
        assert deleted == [("delete", "P26")], "the iPad stays on 26.4, the iPhone on 27.0"

    def test_the_services_the_app_uses_are_never_removed(self, script: ModuleType) -> None:
        listing = "\n".join(f"-\t0\tcom.apple.{name}" for name in ("chronod", "routined", "SafariWidgetExtension", "mapsd",
                                                                   "GeneralMapsWidget", "maild"))
        assert script.quiet_labels(listing) == ["com.apple.maild"]

    def test_the_pattern_removal_is_for_every_suite(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        calls: list[bool] = []
        monkeypatch.setattr(script, "quiet_services", lambda destination, deadline, patterns: calls.append(patterns))
        monkeypatch.setattr(script, "silence_posterboard", lambda device: True)
        for suite in ("ui-1", "ipad", "unit"):
            script.XcodeRun.from_argv(["--runner", "--step", "simulator", "--suite", suite]).setup_step()
        assert calls == [True, True, True]

    def test_the_simulators_labels_that_the_tests_do_not_need_are_found(self, script: ModuleType) -> None:
        listing = "\n".join(["PID\tStatus\tLabel", "-\t0\tcom.apple.maild", "412\t0\tcom.apple.chronod",
                             "-\t0\tcom.apple.SpringBoard", "-\t0\tcom.apple.HealthMentalHealthWidgetExtension",
                             "-\t0\tcom.apple.Spotlight", "-\t0\tcom.apple.backboardd", "-\t0\tcom.apple.dasd",
                             "-\t0\tUIKitApplication:com.apple.Health[1]", "-\t0\tau.fjcp.fx-isoscope.health"])
        assert script.quiet_labels(listing) == ["com.apple.HealthMentalHealthWidgetExtension", "com.apple.Spotlight",
                                                "com.apple.maild"]

    def test_the_listed_services_are_removed_with_one_call_each(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                                capsys: pytest.CaptureFixture[str]) -> None:
        calls: list[tuple[str, ...]] = []

        def checked(*args: str, timeout: int) -> tuple[int, str]:
            calls.append(args)
            return (0, "-\t0\tcom.apple.maild\n-\t0\tcom.apple.Spotlight\n") if args[3] == "list" else (1, "no")

        monkeypatch.setattr(script, "first_device", lambda destination: "U1")
        monkeypatch.setattr(script, "simctl_checked", checked)
        script.quiet_services("iPhone 18 Pro", time.perf_counter() + 1000, patterns=True)
        assert ("spawn", "U1", "launchctl", "remove", "com.apple.maild") in calls
        assert ("spawn", "U1", "launchctl", "remove", "com.apple.Spotlight") in calls
        assert "com.apple.maild" in capsys.readouterr().out, "the log names what was removed"

    def test_the_trim_steps_run_from_the_runner_flags(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("GITHUB_ACTIONS", "true")
        monkeypatch.setattr(script, "trim_devices", lambda: 11)
        monkeypatch.setattr(script, "trim_runtimes", lambda: 12)
        assert script.XcodeRun.from_argv(["--runner", "--step", "trim-devices"]).setup_step() == 11
        assert script.XcodeRun.from_argv(["--runner", "--step", "trim-runtimes"]).setup_step() == 12

    def test_sudo_simctl_says_why_it_failed(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        def refuse(*args: Any, **kwargs: Any) -> None:
            raise OSError("no sudo")
        monkeypatch.setattr(script.subprocess, "run", refuse)
        assert script.sudo_simctl("runtime", "delete", "X") == (script.TIMED_OUT_CODE, "no sudo")

    def test_a_missing_simulator_fails_the_boot_step(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                     capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "simctl", lambda *args: "")
        assert script.start_boot("iPhone 18 Pro") == script.SIMULATOR_MISSING_CODE
        assert "error: no simulator named iPhone 18 Pro is available" in capsys.readouterr().out

    def test_an_unreadable_device_list_is_no_devices(self, script: ModuleType,
                                                     monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(script, "simctl", lambda *args: "not json")
        assert script.all_devices() == {}


# MICA's executor: on a cancel or timeout it TERMs a script's process group, waits this long, then KILLs the group
MICA_KILL_GRACE: float = 3.0


class TestStop:
    def test_a_signal_kills_the_build_then_shuts_down(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      tmp_path: Path, simctl: FakeSimctl, xcodebuild: FakeXcodebuild,
                                                      log: EventLog) -> None:
        def logged(*args: str) -> str:
            if "shutdown" in args:
                log.events.append(("shutdown",))
            return simctl(*args)

        monkeypatch.setattr(script, "simctl", logged)
        xcodebuild.log, xcodebuild.waits = log.events, -1
        xcodebuild.on_start = lambda: simctl.booted.update(NEW="iPhone 18 Pro")
        xcodebuild.on_check = lambda: script.stop(signal.SIGTERM, None)
        with pytest.raises(SystemExit):
            run_main(script, monkeypatch, tmp_path, "--item", "none", "--action", "test")
        assert log.commands[:2] == ["kill", "shutdown"]
        assert "terminate" not in log.commands, "no TERM grace: the shutdown needs MICA's 3 s"

    def test_a_build_is_killed_on_sigint_too(self, script: ModuleType, xcodebuild: FakeXcodebuild) -> None:
        xcodebuild.waits = -1
        xcodebuild.on_check = lambda: script.stop(signal.SIGINT, None)
        with pytest.raises(SystemExit):
            script.run_watched(["xcodebuild"], Path.cwd(), time.monotonic() + 60, None)
        assert xcodebuild.log == [("kill",)] and xcodebuild.waited


# a build that ignores TERM and sleeps; its process group goes in a file
BUILD_STUB: str = """\
import os, signal, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
open(sys.argv[1], "w").write(str(os.getpgid(0)))
print("building", flush=True)
time.sleep(60)
"""


class TestRealStop:
    """
    A real build that ignores TERM: a stop ends it at once, and it ran in the script's process group.
    """

    def test_a_stop_ends_the_build_at_once(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      tmp_path: Path) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script, "WATCH_EVERY", 0.1)
        (stub := tmp_path / "build.py").write_text(BUILD_STUB, encoding="utf-8")
        group = tmp_path / "group"
        started: list[subprocess.Popen[str]] = []
        popen = script.subprocess.Popen
        monkeypatch.setattr(script.subprocess, "Popen", lambda *args, **kwargs: started.append(
            popen(*args, **kwargs)) or started[-1])
        stopped_at: list[float] = []

        class Stopping:
            def first_crash(self) -> None:
                if group.is_file() and group.read_text(encoding="utf-8"):
                    stopped_at.append(time.monotonic())
                    script.stop(signal.SIGTERM, None)

        with pytest.raises(SystemExit):
            script.run_watched([sys.executable, "-I", str(stub), str(group)], Path.cwd(), time.monotonic() + 30,
                               Stopping())
        took = time.monotonic() - stopped_at[0]
        assert started[0].returncode == -signal.SIGKILL, "TERM was ignored, so it was killed"
        assert took < MICA_KILL_GRACE / 3, f"ended {took:.1f} s after the stop"
        assert int(group.read_text(encoding="utf-8")) == os.getpgid(0), "in the script's process group"


# a build that prints a passed test, other noise, a failed test and the totals, then waits to be killed (argv 1 = "hang")
ECHO_STUB: str = """\
import sys, time
print("compiling", flush=True)
print("Test Case '-[FXIsoscopeTests.A testOne]' passed (0.1 seconds).", flush=True)
print("Test Case '-[FXIsoscopeTests.A testTwo]' failed (0.2 seconds).", flush=True)
print("     Executed 2 tests, with 1 failure", flush=True)
if sys.argv[1] == "hang":
    time.sleep(60)
"""


class TestEcho:
    """
    With echo, a runner's log shows every xcodebuild line while it runs.
    """

    def run(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, mode: str, echo: bool,
            watch: Any, deadline: float = 30, runlog: Any = None) -> tuple[str, int]:
        monkeypatch.setattr(script, "WATCH_EVERY", 0.1)
        monkeypatch.setattr(script, "KILL_GRACE", 2.0)
        (stub := tmp_path / "build.py").write_text(ECHO_STUB, encoding="utf-8")
        return script.run_watched([sys.executable, "-I", str(stub), mode], Path.cwd(), time.monotonic() + deadline,
                                  watch, echo=echo, runlog=runlog)

    def test_results_appear_before_the_run_ends(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        seen: list[str] = []

        class Looking:
            def first_crash(self) -> None:
                seen.append(capsys.readouterr().out)
                if "Executed 2 tests" in "".join(seen):
                    script.stop(signal.SIGTERM, None)

        with pytest.raises(SystemExit):
            self.run(script, monkeypatch, tmp_path, "hang", True, Looking())
        shown = "".join(seen)
        assert "testOne]' passed" in shown and "testTwo]' failed" in shown and "Executed 2 tests" in shown
        assert "compiling" in shown, "every line is echoed, not only the results"

    def test_the_whole_output_is_still_returned(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        output, code = self.run(script, monkeypatch, tmp_path, "end", True, None)
        assert code == 0 and "compiling" in output and "testOne]' passed" in output
        assert "testOne]' passed" in capsys.readouterr().out

    def test_no_echo_without_the_flag(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                      capsys: pytest.CaptureFixture[str]) -> None:
        output, _ = self.run(script, monkeypatch, tmp_path, "end", False, None)
        assert "testOne]' passed" in output and capsys.readouterr().out == ""

    def test_a_deadline_kills_it_and_keeps_the_output(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      tmp_path: Path) -> None:
        output, code = self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=1)
        assert code == script.TIMED_OUT_CODE and "Executed 2 tests" in output and "timed out" in output

    def test_a_timeout_names_the_phase_it_stopped_in(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                     tmp_path: Path) -> None:
        output, _ = self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=1)
        assert "in the phase: building" in output

    def test_a_run_outside_the_queue_counts_from_the_scripts_start(self, script: ModuleType,
                                                                   monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.delenv(script.IN_SLOT, raising=False)
        monkeypatch.setattr(script, "SCRIPT_STARTED", time.time() - 600)
        assert script.run_deadline(0.0) == pytest.approx(script.RUN_TIMEOUT - 600, abs=5)

    def test_a_crash_kills_it(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        class Crashed:
            def first_crash(self) -> Path:
                return Path("SpringBoard.ips")

        output, code = self.run(script, monkeypatch, tmp_path, "hang", True, Crashed())
        assert code == script.CRASHED_CODE and "SpringBoard crashed" in output

    def test_phases_are_announced(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                  capsys: pytest.CaptureFixture[str]) -> None:
        stub = tmp_path / "phases.py"
        stub.write_text("print('** BUILD SUCCEEDED **', flush=True)\n"
                        "print(\"Test Suite 'Selected tests' started at now\", flush=True)\n", encoding="utf-8")
        script.run_watched([sys.executable, "-I", str(stub)], Path.cwd(), time.monotonic() + 30, None, echo=True)
        shown = capsys.readouterr().out
        assert shown.index("phase: build done\n") < shown.index("phase: build done, testing started")

    def test_a_silent_run_gets_a_heartbeat(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                           capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "HEARTBEAT_EVERY", 0.2)
        self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=1.5)
        assert "still running after" in capsys.readouterr().out

    def test_no_heartbeat_without_the_flag(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                           capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "HEARTBEAT_EVERY", 0.2)
        self.run(script, monkeypatch, tmp_path, "hang", False, None, deadline=1.5)
        assert "still running" not in capsys.readouterr().out

    def test_a_runner_run_writes_load_samples_to_the_log_as_it_goes(self, script: ModuleType,
                                                                    monkeypatch: pytest.MonkeyPatch,
                                                                    tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SAMPLE_EVERY", 0.2)
        monkeypatch.setattr(script, "LOAD_TIMEOUT", 0.01)
        monkeypatch.setattr(script, "load_sample", lambda: "== load ==\n")
        self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=1.5,
                 runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        log = (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")
        assert "== load ==" in log and "testOne]' passed" in log, "the sample and xcodebuild's own output"

    def test_a_killed_script_still_leaves_a_sample_in_the_log(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                              tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SAMPLE_EVERY", 0.2)
        monkeypatch.setattr(script, "LOAD_TIMEOUT", 0.01)
        monkeypatch.setattr(script, "load_sample", lambda: "== load ==\n")

        class Killed:
            def first_crash(self) -> None:
                if (tmp_path / script.LOG_FILE).is_file():
                    raise KeyboardInterrupt

        with pytest.raises(KeyboardInterrupt):
            self.run(script, monkeypatch, tmp_path, "hang", True, Killed(),
                     runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert "== load ==" in (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")

    def test_a_sample_is_skipped_when_the_deadline_is_too_near(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                              tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SAMPLE_EVERY", 0.2)
        monkeypatch.setattr(script, "load_sample", lambda: pytest.fail("the deadline was too near"))
        self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=1.5,
                 runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))

    def test_no_load_sample_without_a_runlog(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                             tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SAMPLE_EVERY", 0.2)
        monkeypatch.setattr(script, "load_sample", lambda: pytest.fail("no sampler without a log"))
        self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=1.5)

    def test_samples_stay_out_of_the_heartbeats_last_output(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                           tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "SAMPLE_EVERY", 0.2)
        monkeypatch.setattr(script, "HEARTBEAT_EVERY", 0.3)
        monkeypatch.setattr(script, "LOAD_TIMEOUT", 0.01)
        monkeypatch.setattr(script, "load_sample", lambda: "== load ==\n")
        self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=1.5,
                 runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert "last output: == load" not in capsys.readouterr().out

    def test_long_silence_takes_one_stack_sample_of_xcodebuild(self, script: ModuleType,
                                                               monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SILENCE_SAMPLE_AFTER", 0.3)
        monkeypatch.setattr(script, "WATCH_EVERY", 0.1)
        for name in ("SAMPLE_SECONDS", "SAMPLE_TIMEOUT", "LOAD_TIMEOUT"):
            monkeypatch.setattr(script, name, 1)
        taken: list[int] = []
        monkeypatch.setattr(script, "stack_sample", lambda pid, file: taken.append(pid) or "== stack ==\n")
        stub = tmp_path / "quiet.py"
        stub.write_text("import time\ntime.sleep(60)\n", encoding="utf-8")
        _, code = script.run_watched([sys.executable, "-I", str(stub)], tmp_path, time.monotonic() + 7, None,
                                     echo=True, runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert code == script.TIMED_OUT_CODE and len(taken) == 1
        assert "== stack ==" in (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")

    def test_the_heartbeat_keeps_coming_while_a_load_command_hangs(self, script: ModuleType,
                                                                   monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                                                   capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "SAMPLE_EVERY", 0.1)
        monkeypatch.setattr(script, "HEARTBEAT_EVERY", 0.3)
        monkeypatch.setattr(script, "LOAD_TIMEOUT", 0.01)
        monkeypatch.setattr(script, "load_sample", lambda: time.sleep(60) or "== load ==\n")
        self.run(script, monkeypatch, tmp_path, "hang", True, None, deadline=2.5,
                 runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert capsys.readouterr().out.count("still running") >= 3

    def test_a_short_step_limit_takes_the_stack_sample_in_time(self, script: ModuleType,
                                                               monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SILENCE_SAMPLE_AFTER", 300.0)
        monkeypatch.setattr(script, "RUN_TIMEOUT", 3)
        monkeypatch.setattr(script, "WATCH_EVERY", 0.1)
        for name in ("SAMPLE_SECONDS", "SAMPLE_TIMEOUT", "LOAD_TIMEOUT"):
            monkeypatch.setattr(script, name, 0.1)
        taken: list[int] = []
        monkeypatch.setattr(script, "stack_sample", lambda pid, file: taken.append(pid) or "== stack ==\n")
        stub = tmp_path / "quiet.py"
        stub.write_text("import time\ntime.sleep(60)\n", encoding="utf-8")
        script.run_watched([sys.executable, "-I", str(stub)], tmp_path, time.monotonic() + 3, None,
                           echo=True, runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert len(taken) == 1, "a third of the limit, not the fixed 300 s"

    def test_a_slow_sample_still_reaches_the_log_after_the_run_ends(self, script: ModuleType,
                                                                    monkeypatch: pytest.MonkeyPatch,
                                                                    tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SAMPLE_EVERY", 0.05)
        monkeypatch.setattr(script, "WATCH_EVERY", 0.1)
        monkeypatch.setattr(script, "LOAD_TIMEOUT", 0.01)
        monkeypatch.setattr(script, "load_sample", lambda: time.sleep(0.6) or "== slow sample ==\n")
        stub = tmp_path / "short.py"
        stub.write_text("import time\ntime.sleep(0.4)\n", encoding="utf-8")
        script.run_watched([sys.executable, "-I", str(stub)], tmp_path, time.monotonic() + 30, None,
                           echo=True, runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert "== slow sample ==" in (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")

    def test_a_cancel_kills_xcodebuild_and_never_waits_for_a_sample(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                                    tmp_path: Path) -> None:
        joined: list[float] = []
        monkeypatch.setattr(script.Sampler, "join", lambda self, timeout: joined.append(timeout))
        started: list[subprocess.Popen[str]] = []
        real = subprocess.Popen

        def spy(*args: Any, **kwargs: Any) -> subprocess.Popen[str]:
            started.append(real(*args, **kwargs))
            return started[-1]

        monkeypatch.setattr(script.subprocess, "Popen", spy)

        class Cancelling:
            def first_crash(self) -> None:
                script.stop(signal.SIGTERM, None)

        with pytest.raises(SystemExit):
            self.run(script, monkeypatch, tmp_path, "hang", True, Cancelling(), runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert started[0].poll() is not None, "xcodebuild is dead first"
        assert joined == [], "a cancel does not wait for a sample"

    def test_a_normal_end_waits_for_the_sample_after_the_kill(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                              tmp_path: Path) -> None:
        joined: list[float] = []
        monkeypatch.setattr(script.Sampler, "join", lambda self, timeout: joined.append(timeout))
        self.run(script, monkeypatch, tmp_path, "quick", True, None, runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))
        assert joined == [script.SAMPLER_JOIN]

    def test_output_is_not_silence(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SILENCE_SAMPLE_AFTER", 60.0)
        monkeypatch.setattr(script, "stack_sample", lambda pid, file: pytest.fail("it was not silent"))
        stub = tmp_path / "talk.py"
        stub.write_text("print('x', flush=True)\n", encoding="utf-8")
        script.run_watched([sys.executable, "-I", str(stub)], tmp_path, time.monotonic() + 30, None,
                           echo=True, runlog=script.RunLog(tmp_path, tmp_path / "s.txt"))


class TestDiagnostics:
    """
    The hang hunt's helpers (011909): what they run and what they write.
    """

    def test_capture_names_the_command_and_gives_its_output(self, script: ModuleType) -> None:
        text = script.capture((sys.executable, "-I", "-c", "print('hello')"))
        assert text.startswith("$ ") and text.endswith("hello\n")

    def test_capture_says_why_when_there_is_no_output(self, script: ModuleType) -> None:
        assert "(no output:" in script.capture(("/no/such/command",))

    def test_load_sample_runs_each_load_command_and_keeps_few_lines(self, script: ModuleType,
                                                                   monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(script, "capture", lambda argv: f"$ {argv[0]}\n" + "row\n" * 100)
        text = script.load_sample()
        assert all(f"$ {argv[0]}" in text for argv in script.LOAD_COMMANDS)
        assert text.count("row") == len(script.LOAD_COMMANDS) * script.LOAD_LINES + 1, "and the swap line"

    def test_a_load_sample_shows_the_swap_and_how_far_paging_moved(self, script: ModuleType,
                                                                  monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(script, "VM_LAST", {})
        answers = iter(("Pages free: 5.\nPageouts: 10.\nSwapouts: 4.\nSwapins: 0.\n", "Pageouts: 25.\nSwapouts: 9.\nSwapins: 0.\n"))

        def capture(argv: tuple[str, ...]) -> str:
            if argv[0] == "vm_stat":
                return f"$ vm_stat\n{next(answers)}"
            return f"$ {' '.join(argv)}\nvm.swapusage: total = 1024.00M  used = 300.00M\n"

        monkeypatch.setattr(script, "capture", capture)
        assert "first sample" in script.memory_sample()
        second = script.memory_sample()
        assert "used = 300.00M" in second and "pageouts +15" in second and "swapouts +5" in second
        assert "swapins +0" in second and "pageins" not in second

    def test_stack_sample_reads_the_file_sample_wrote(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      tmp_path: Path) -> None:
        target = tmp_path / "build" / "s.txt"

        def fake(argv: tuple[str, ...], timeout: float) -> str:
            target.write_text("the stack\n", encoding="utf-8")
            return "$ sample\n"

        monkeypatch.setattr(script, "capture", fake)
        assert "the stack" in script.stack_sample(42, target)

    def test_stack_sample_says_when_there_is_no_file(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                    tmp_path: Path) -> None:
        monkeypatch.setattr(script, "capture", lambda argv, timeout: "$ sample\n")
        assert "(no sample file)" in script.stack_sample(42, tmp_path / "gone" / "s.txt")

    def test_app_sample_reads_the_file_sample_wrote_beside_xcodebuilds(self, script: ModuleType,
                                                                       monkeypatch: pytest.MonkeyPatch,
                                                                       tmp_path: Path) -> None:
        calls: list[tuple[str, ...]] = []

        def fake(argv: tuple[str, ...], timeout: float = 1.0) -> str:
            calls.append(argv)
            if argv[0] == "pgrep":
                return "$ pgrep\n777\n"
            (tmp_path / "build" / script.APP_SAMPLE_NAME).write_text("the app stack\n", encoding="utf-8")
            return "$ sample\n"

        (tmp_path / "build").mkdir()
        monkeypatch.setattr(script, "capture", fake)
        said = script.app_sample(tmp_path / "build" / "x.sample.txt")
        assert "the app stack" in said and "pid 777" in said
        assert calls[1][:2] == ("sample", "777")

    def test_app_sample_says_when_the_test_host_is_not_running(self, script: ModuleType,
                                                               monkeypatch: pytest.MonkeyPatch,
                                                               tmp_path: Path) -> None:
        monkeypatch.setattr(script, "capture", lambda argv, timeout=1.0: "$ pgrep\n")
        assert "test host not running" in script.app_sample(tmp_path / "s.txt")

    def test_app_sample_says_when_there_is_no_file(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                   tmp_path: Path) -> None:
        monkeypatch.setattr(script, "capture",
                            lambda argv, timeout=1.0: "$ pgrep\n5\n" if argv[0] == "pgrep" else "$ sample\n")
        assert "(no sample file)" in script.app_sample(tmp_path / "s.txt")

    def test_the_machine_step_prints_and_starts_the_log(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                       tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(script, "capture", lambda argv: f"$ {' '.join(argv)}\n")
        run = script.XcodeRun.from_argv(["--runner", "--step", "machine"])
        run = dataclasses.replace(run, root=tmp_path)
        assert run.setup_step() == 0
        assert "$ sysctl hw.ncpu hw.memsize" in capsys.readouterr().out
        assert "$ df -h" in (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")
        assert ("top", "-l", "1", "-n", "15", "-o", "mem") in script.MACHINE_COMMANDS

    def test_the_generic_build_has_no_simulator_to_name(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        run = script.XcodeRun.from_argv(["--runner", "--step", "generic-build", "--action", "build-for-testing",
                                         "--only", "FXIsoscopeTests/ThermalLogTests"])
        argv = run.to_argv()
        assert argv[argv.index("-destination") + 1] == script.GENERIC_DESTINATION
        assert argv[1] == "build-for-testing" and "-only-testing:FXIsoscopeTests/ThermalLogTests" in argv

    def test_a_runner_limits_xcodebuilds_parallel_jobs(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        argv = script.XcodeRun.from_argv(["--runner", "--action", "build-for-testing"]).to_argv()
        assert argv[argv.index("-jobs") + 1] == script.RUNNER_JOBS
        assert "ARCHS=arm64" not in argv, "only the build with no simulator is arm64 only"

    @pytest.mark.parametrize(("action", "skips"), [("test-without-building", True), ("build-for-testing", True),
                                                  ("build", False)])
    def test_the_runners_test_builds_use_only_the_resolved_packages(self, script: ModuleType,
                                                                    monkeypatch: pytest.MonkeyPatch,
                                                                    action: str, skips: bool) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        argv = script.XcodeRun.from_argv(["--runner", "--action", action]).to_argv()
        assert all(arg in argv for arg in script.NO_RESOLVE_ARGS) is skips
        assert "-onlyUsePackageVersionsFromResolvedFile" in script.NO_RESOLVE_ARGS

    def test_the_build_with_no_simulator_resolves_the_packages_itself(self, script: ModuleType,
                                                                      monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        argv = script.XcodeRun.from_argv(["--runner", "--step", "generic-build"]).to_argv()
        assert not any(arg in argv for arg in script.NO_RESOLVE_ARGS), "Package.resolved is not committed"

    def test_a_runner_runs_its_tests_one_at_a_time(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        argv = script.XcodeRun.from_argv(["--runner", "--action", "test-without-building"]).to_argv()
        assert argv[argv.index("-parallel-testing-enabled") + 1] == "NO"
        assert "-parallel-testing-enabled" not in script.XcodeRun.from_argv(["--runner", "--action", "build"]).to_argv()

    def test_the_build_with_no_simulator_makes_arm64_only(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        argv = script.XcodeRun.from_argv(["--runner", "--step", "generic-build", "--action", "build-for-testing"]).to_argv()
        assert "ARCHS=arm64" in argv

    def test_a_runners_filtered_build_for_testing_builds_only_that_target(self, script: ModuleType,
                                                                       monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        run = script.XcodeRun.from_argv(["--runner", "--action", "build-for-testing", "--only",
                                         "FXIsoscopeTests/ThermalLogTests"])
        assert "-only-testing:FXIsoscopeTests/ThermalLogTests" in run.to_argv()

    def test_a_local_build_for_testing_still_builds_everything(self, script: ModuleType) -> None:
        assert not [a for a in script.XcodeRun.from_argv(["--action", "build-for-testing"]).to_argv()
                    if a.startswith("-only-testing")]

    def test_the_generic_build_runs_xcodebuild_and_logs_beside_the_machines_size(self, script: ModuleType,
                                                                               monkeypatch: pytest.MonkeyPatch,
                                                                               tmp_path: Path) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(script, "run_watched", lambda *a, **k: ("compiled\n", 0))
        run = dataclasses.replace(script.XcodeRun.from_argv(["--runner", "--step", "generic-build", "--action",
                                                              "build-for-testing"]), root=tmp_path)
        script.append_log(tmp_path, "== the runner's machine ==")
        assert run.setup_step() == 0
        log = (tmp_path / script.LOG_FILE).read_text(encoding="utf-8")
        assert log.index("the runner's machine") < log.index("== generic-build ==\ncompiled")


class TestPreview:
    def test_a_preview_builds_for_its_own_simulator(self, script: ModuleType) -> None:
        argv = argv_of(script, "--action", "preview", "--screen", "switcher", "--device", "iPad Air 11")
        assert argv[:2] == ["xcodebuild", "build"]
        assert f"platform=iOS Simulator,name={script.PREVIEW_DEVICE}" in argv
        assert "-resultBundlePath" not in argv

    @pytest.mark.parametrize("args", [
        ["--action", "preview"],
        ["--action", "preview", "--screen", "-x"],
        ["--action", "preview", "--screen", "a b"],
        ["--action", "build", "--screen", "switcher"],
        ["--device", "FX Preview"],
    ])
    def test_a_bad_preview_is_refused(self, script: ModuleType, args: list[str]) -> None:
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(args)

    def test_a_stop_needs_no_slot(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                  tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        (tmp_path / "project.yml").write_text("name: FXIsoscope\n", encoding="utf-8")
        (tmp_path.parent / script.SCOPEKIT).mkdir(exist_ok=True)
        fake = FakeSimctl({"PREVIEW": script.PREVIEW_DEVICE, "OTHER": "iPhone 17"})
        monkeypatch.setattr(script, "simctl", fake)
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script.sys, "argv", ["xcode-test", "--action", "preview-stop", "--item", "none"])
        assert script.main() == 0
        assert fake.booted == {"OTHER": "iPhone 17"}, "only the preview's simulator is shut down"
        assert "preview stopped" in capsys.readouterr().out

    def test_a_stop_with_no_preview_says_so(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                            capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "simctl", FakeSimctl({"OTHER": "iPhone 17"}))
        assert script.stop_preview() == 0
        assert "no preview open" in capsys.readouterr().out

    def test_a_launch_installs_then_starts_in_demo_mode_and_leaves_it_booted(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        fake = FakeSimctl({})
        checked: list[tuple[tuple[str, ...], dict[str, str]]] = []
        monkeypatch.setattr(script, "simctl", fake)
        monkeypatch.setattr(script, "silence_posterboard", lambda destination: None)
        monkeypatch.setattr(script, "simctl_checked",
                            lambda *args, env=None: (checked.append((args, env or {})) or (0, "")))
        opened: list[list[str]] = []
        monkeypatch.setattr(script.subprocess, "run", lambda argv, **_: opened.append(argv))
        app = tmp_path / "FXIsoscope.app"
        assert script.launch_preview("UDID", app, "terminal") == 0
        assert ("boot", "UDID") in fake.calls and not any(call[0] == "shutdown" for call in fake.calls)
        assert [args for args, _ in checked] == [("install", "UDID", str(app)),
                                                 ("launch", "--terminate-running-process", "UDID", script.BUNDLE_ID)]
        env = checked[1][1]
        assert env["SIMCTL_CHILD_FX_DEMO"] == "1" and env["SIMCTL_CHILD_FX_DEMO_SCREEN"] == "terminal"
        assert opened == [["open", "-a", "Simulator", "--args", "-CurrentDeviceUDID", "UDID"]]

    def test_a_failed_install_says_which_step(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                              tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "simctl", FakeSimctl({"UDID": script.PREVIEW_DEVICE}))
        monkeypatch.setattr(script, "silence_posterboard", lambda destination: None)
        monkeypatch.setattr(script, "simctl_checked", lambda *args, env=None: (1, "no such app"))
        assert script.launch_preview("UDID", tmp_path, "switcher") == script.PREVIEW_FAILED
        assert "simctl install failed" in capsys.readouterr().out

    def test_a_test_run_leaves_a_booted_preview_up(self, script: ModuleType) -> None:
        fake = FakeSimctl({"PREVIEW": script.PREVIEW_DEVICE, "NEW": "iPhone 18 Pro"})
        script.simctl = fake
        script.shut_down("iPhone 18 Pro", None)
        assert fake.booted == {"PREVIEW": script.PREVIEW_DEVICE}

    def test_a_test_simulator_is_made_once_and_then_found(self, script: ModuleType,
                                                         monkeypatch: pytest.MonkeyPatch) -> None:
        made: list[tuple[str, ...]] = []
        monkeypatch.setattr(script, "all_devices", lambda: {})
        monkeypatch.setattr(script, "simctl_checked", lambda *args, env=None: (made.append(args), (0, "NEW-UDID\n"))[1])
        assert script.device_udid("FX Test engineer-2", "iPhone 18 Pro") == "NEW-UDID"
        assert made == [("create", "FX Test engineer-2", "iPhone 18 Pro")]
        monkeypatch.setattr(script, "all_devices", lambda: {"FOUND": "FX Test engineer-2"})
        assert script.device_udid("FX Test engineer-2", "iPhone 18 Pro") == "FOUND"
        assert len(made) == 1

    def test_a_worktrees_test_simulator_is_deleted_when_its_run_ends(self, script: ModuleType,
                                                                     monkeypatch: pytest.MonkeyPatch) -> None:
        deleted: list[tuple[str, ...]] = []
        monkeypatch.setattr(script, "all_devices", lambda: {"MINE": "FX Test engineer-2", "OTHER": "FX Test engineer-3",
                                                            "PREVIEW": script.PREVIEW_DEVICE})
        monkeypatch.setattr(script, "simctl_checked", lambda *args, env=None: (deleted.append(args), (0, ""))[1])
        script.delete_test_device("FX Test engineer-2")
        assert deleted == [("delete", "MINE")]

    def test_a_failed_delete_is_said(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                     capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "all_devices", lambda: {"MINE": "FX Test engineer-2"})
        monkeypatch.setattr(script, "simctl_checked", lambda *args, env=None: (1, "Unable to delete\n"))
        script.delete_test_device("FX Test engineer-2")
        out = capsys.readouterr().out
        assert "simulator not deleted: FX Test engineer-2: Unable to delete" in out and "simulator deleted" not in out

    def test_nothing_to_delete_is_said(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                       capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "all_devices", lambda: {})
        script.delete_test_device("FX Test engineer-2")
        assert "no simulator to delete: FX Test engineer-2" in capsys.readouterr().out

    def test_a_run_deletes_its_worktree_simulator_at_its_end_and_on_a_kill(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, simctl: FakeSimctl,
            xcodebuild: FakeXcodebuild) -> None:
        deleted: list[tuple[str, ...]] = []

        def checked(*args: str, env: Any = None, timeout: int = 0) -> tuple[int, str]:
            if args[0] == "delete":
                deleted.append(args)
            return 0, ""

        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        monkeypatch.setattr(script, "all_devices", lambda: {"FXT": "FX Test engineer-2"})
        monkeypatch.setattr(script, "simctl_checked", checked)
        xcodebuild.output = "** TEST EXECUTE SUCCEEDED **"
        assert script.XcodeRun.from_argv(["--device", "FX Test engineer-2"]).execute() == 0
        assert deleted == [("delete", "FXT")], "deleted after a normal end"
        deleted.clear()
        xcodebuild.returncode = None
        xcodebuild.waits = -1
        xcodebuild.on_check = lambda: script.stop(signal.SIGTERM, None)
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(["--device", "FX Test engineer-2"]).execute()
        assert deleted == [("delete", "FXT")], "and after a kill"

    def test_no_other_simulator_is_deleted(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        fake = FakeSimctl({})
        script.simctl = fake
        monkeypatch.setattr(script, "all_devices", lambda: {"A": "iPhone 18 Pro", "P": script.PREVIEW_DEVICE})
        script.delete_test_device("iPhone 18 Pro")
        script.delete_test_device(script.PREVIEW_DEVICE)
        assert not any(call[0] == "delete" for call in fake.calls)

    def test_a_new_preview_simulator_takes_the_last_line_as_its_udid(self, script: ModuleType,
                                                                     monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(script, "simctl", FakeSimctl({}))
        monkeypatch.setattr(script, "simctl_checked",
                            lambda *args, env=None: (0, "No runtime specified, using 'iOS 27.0'\nNEW-UDID\n"))
        assert script.preview_udid() == "NEW-UDID"


class TestNoSceneRerun:
    LOG: str = "✘ Test itsWindowsAreDark() recorded an issue\n  ↳ hosted app has no window scene\n"

    def test_a_failed_run_with_no_scene_reruns_once_when_time_is_left(self, script: ModuleType) -> None:
        assert script.rerun_for_no_scene(1, self.LOG, took=60.0, left=600.0)

    def test_no_time_left_means_no_rerun(self, script: ModuleType) -> None:
        assert not script.rerun_for_no_scene(1, self.LOG, took=60.0, left=59.0)

    def test_other_failures_crashes_timeouts_and_passes_do_not_rerun(self, script: ModuleType) -> None:
        assert not script.rerun_for_no_scene(1, "✘ Test x() failed\n", took=1.0, left=600.0)
        assert not script.rerun_for_no_scene(script.CRASHED_CODE, self.LOG, took=1.0, left=600.0)
        assert not script.rerun_for_no_scene(script.TIMED_OUT_CODE, self.LOG, took=1.0, left=600.0)
        assert not script.rerun_for_no_scene(0, self.LOG, took=1.0, left=600.0)

    def test_the_message_matches_the_swift_helpers(self, script: ModuleType) -> None:
        swift = SCRIPT.parents[2] / "FXIsoscopeTests" / "HostedScene.swift"
        assert f'"{script.NO_SCENE}"' in swift.read_text(encoding="utf-8")

    def test_a_no_scene_run_reruns_once_on_a_fresh_simulator(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str], simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output = TestNoSceneRerun.LOG
        xcodebuild.on_start = lambda: (setattr(xcodebuild, "returncode", None),
                                       setattr(xcodebuild, "code", 1 if len(xcodebuild.runs) == 1 else 7))
        assert script.XcodeRun.from_argv([]).execute() == 7
        assert len(xcodebuild.runs) == 2
        out = capsys.readouterr().out
        assert out.count("retrying once on a fresh simulator: the hosted app had no window scene (device ") == 1
        assert "no retry" not in out

    def test_with_no_time_left_it_does_not_rerun_and_says_so(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str], simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output, xcodebuild.code = TestNoSceneRerun.LOG, 1
        clock = itertools.count(0.0, 10.0)
        monkeypatch.setattr(script.time, "monotonic", lambda: next(clock))
        deadlines = iter([1e9])
        monkeypatch.setattr(script, "run_deadline", lambda started: next(deadlines, started + 1.0))
        assert script.XcodeRun.from_argv([]).execute() == 1
        assert len(xcodebuild.runs) == 1
        assert "no retry: not enough time left" in capsys.readouterr().out


class TestRunnerHungRerun:
    LOG: str = "FXIsoscope encountered an error (The test runner hung before establishing connection.)\n"

    def test_a_hung_runner_reruns_once_when_time_is_left(self, script: ModuleType) -> None:
        assert script.rerun_for_hang(65, self.LOG, took=400.0, left=900.0)

    def test_no_time_left_means_no_rerun(self, script: ModuleType) -> None:
        assert not script.rerun_for_hang(65, self.LOG, took=400.0, left=399.0)

    def test_other_failures_crashes_timeouts_and_passes_do_not_rerun(self, script: ModuleType) -> None:
        assert not script.rerun_for_hang(1, "✘ Test x() failed\n", took=1.0, left=600.0)
        assert not script.rerun_for_hang(script.CRASHED_CODE, self.LOG, took=1.0, left=600.0)
        assert not script.rerun_for_hang(script.TIMED_OUT_CODE, self.LOG, took=1.0, left=600.0)
        assert not script.rerun_for_hang(0, self.LOG, took=1.0, left=600.0)

    def test_a_hung_run_reruns_once_on_the_same_simulator(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str], simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output = self.LOG
        xcodebuild.on_start = lambda: (setattr(xcodebuild, "returncode", None),
                                       setattr(xcodebuild, "code", 65 if len(xcodebuild.runs) == 1 else 0))
        assert script.XcodeRun.from_argv([]).execute() == 0
        assert len(xcodebuild.runs) == 2
        out = capsys.readouterr().out
        assert out.count("retrying once on the same simulator: the test runner hung before connecting (device ") == 1
        assert "no retry" not in out

    def test_with_no_time_left_it_does_not_rerun_and_says_so(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str], simctl: FakeSimctl, xcodebuild: FakeXcodebuild) -> None:
        monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
        xcodebuild.output, xcodebuild.code = self.LOG, 65
        clock = itertools.count(0.0, 10.0)
        monkeypatch.setattr(script.time, "monotonic", lambda: next(clock))
        deadlines = iter([1e9])
        monkeypatch.setattr(script, "run_deadline", lambda started: next(deadlines, started + 1.0))
        assert script.XcodeRun.from_argv([]).execute() == 65
        assert len(xcodebuild.runs) == 1
        assert "no retry: not enough time left" in capsys.readouterr().out


class TestSimulatorLock:
    def test_it_waits_while_another_run_holds_the_lock(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str]) -> None:
        import fcntl
        lock = tmp_path / "simulator.lock"
        monkeypatch.setattr(script, "SIMULATOR_LOCK", lock)
        other = open(lock, "a")
        fcntl.flock(other, fcntl.LOCK_EX)
        sleeps: list[float] = []

        def let_go(seconds: float) -> None:
            sleeps.append(seconds)
            other.close()

        monkeypatch.setattr(script.time, "sleep", let_go)
        with script.simulator_lock():
            pass
        out = capsys.readouterr().out
        assert len(sleeps) == 1
        assert "waiting for another simulator run to end" in out
        assert "s for the simulator" in out

    def test_a_free_lock_is_taken_without_a_word(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
            capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "SIMULATOR_LOCK", tmp_path / "simulator.lock")
        with script.simulator_lock():
            pass
        assert capsys.readouterr().out == ""

    @pytest.mark.parametrize(("action", "held"), [
        ("test", True), ("test-without-building", True),
        ("build", False), ("build-for-testing", False)])
    def test_only_a_test_run_holds_it(
            self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, action: str, held: bool) -> None:
        import fcntl
        lock = tmp_path / "simulator.lock"
        monkeypatch.setattr(script, "SIMULATOR_LOCK", lock)
        seen: list[bool] = []

        def probe(self: Any) -> int:
            with open(lock, "a") as handle:
                try:
                    fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    seen.append(False)
                except OSError:
                    seen.append(True)
            return 0

        monkeypatch.setattr(script.XcodeRun, "execute_locked", probe)
        assert script.XcodeRun.from_argv(["--action", action, "--item", "none"]).execute() == 0
        assert seen == [held]


class JoinedWorkflows:
    """
    ci.yml and lane.yml (022414: the lane's steps) read as one text, ci.yml first.
    """

    def __init__(self, *paths: Path) -> None:
        self.paths = paths

    def read_text(self, encoding: str) -> str:
        return "\n\n".join(path.read_text(encoding=encoding) for path in self.paths)


class TestWorkflowLimits:
    """
    ci.yml's and lane.yml's step limits sit above the script's own, so the script's timeout message and log come first.
    """

    WORKFLOWS: Path = Path(__file__).resolve().parents[2] / ".github" / "workflows"
    CI:        Path = WORKFLOWS / "ci.yml"
    LANE:      Path = WORKFLOWS / "lane.yml"
    WORKFLOW:  JoinedWorkflows = JoinedWorkflows(CI, LANE)

    def build_job(self) -> str:
        text = self.CI.read_text(encoding="utf-8")
        return text[text.index("\n  build:\n"):text.index("\n  lane:\n")]

    def lane_job(self) -> str:
        return self.LANE.read_text(encoding="utf-8")

    def call(self, name: str) -> dict[str, str]:
        """
        The limits ci.yml's job `name` (lane or tail) hands to lane.yml.
        """
        text = self.CI.read_text(encoding="utf-8")
        block = text[text.index(f"\n  {name}:\n"):].split("\n\n")[0]
        return dict(re.findall(r"^      (\w+_minutes): (.+)$", block, re.MULTILINE))

    def job_and_steps(self, body: str, name: str) -> tuple[int, int]:
        """
        A job's limit and its steps' limits added up (a lane job's from what its caller hands it).
        """
        values = self.call(name) if name != "build" else {}
        job    = re.search(r"^    timeout-minutes: (.+)$", body, re.MULTILINE)
        assert job
        def number(expression: str) -> int:
            if found := re.search(r"inputs\.(\w+_minutes)", expression):
                expression = values[found.group(1)]
            return max(map(int, re.findall(r"\d+", expression)))
        steps = sum(number(minutes) for minutes in re.findall(r"^        timeout-minutes: (.+)$", body, re.MULTILINE))
        return number(job.group(1)), steps

    def limits(self, step: str) -> tuple[int, int]:
        """
        A step's limit for one test and for a suite (the same when it has one number).
        """
        text  = self.WORKFLOW.read_text(encoding="utf-8")
        found = re.search(rf"- name: {step}\n(?:\s+#.*\n)*\s+timeout-minutes: (.+)\n", text)
        assert found, f"no timeout-minutes on the step {step}"
        expression = found.group(1)
        if named := re.search(r"inputs\.(\w+_minutes)", expression):
            expression = self.call("lane")[named.group(1)]
        numbers = [int(number) for number in re.findall(r"\d+", expression)]
        return numbers[0], numbers[-1]

    def test_a_suite_step_outlasts_the_scripts_own_limit(self, script: ModuleType) -> None:
        for step in ("Build the app and the tests", "Run the tests"):
            assert self.limits(step)[1] > script.RUN_TIMEOUT // 60

    def test_the_build_and_the_tests_name_the_same_suite_or_class(self) -> None:
        text  = self.WORKFLOW.read_text(encoding="utf-8")
        build = text[text.index("- name: Build the app and the tests"):].split("\n\n")[0]
        tests = text[text.index("- name: Run the tests"):].split("\n\n")[0]
        for step in (build, tests):
            assert 'FILTER: ${{ inputs.filter }}' in step
        assert '--only "$BUILD_ONLY"' in build
        assert 'select=(--only "$only")' in tests and 'select=(--suite "$suite")' in tests

    def test_there_is_one_build_and_the_tests_run_from_it(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        assert "- name: Build for testing" not in text and "- name: Build with no simulator" not in text
        assert text.count("--action build-for-testing") == 1, "one build for the whole run"
        assert "limit=(--limit 15)" in text
        assert "--step generic-build --action build-for-testing --only" in text
        assert "--action test-without-building" in text

    @pytest.mark.parametrize(("step", "limit"), [("Build the app and the tests", 15), ("Run the tests", 24)])
    def test_a_single_test_has_a_short_limit_and_its_step_outlasts_it(self, step: str, limit: int) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        assert f"limit=(--limit {limit})" in text
        assert self.limits(step)[0] == limit + 1

    def test_the_simulator_starts_in_the_lane_never_in_the_build_job(self) -> None:
        text  = self.lane_job()
        order = [text.index(name) for name in ("- name: Start the simulator", "- name: Wait for the simulator",
                                               "- name: Wait for the build", "- name: Run the tests")]
        assert order == sorted(order)
        assert "--step boot" in text and "--step simulator" in text
        assert "--step boot" not in self.build_job() and "--step simulator" not in self.build_job()
        assert self.limits("Start the simulator") == (3, 3)
        assert self.limits("Wait for the simulator") == (10, 10)

    def test_the_first_simulator_call_is_timed_alone_and_no_simulator_cache_is_restored(self) -> None:
        text  = self.lane_job()
        text  = text.replace(text[text.index("- name: Collect the hang and crash reports"):].split("\n\n")[0], "")
        assert "CoreSimulator/Devices" not in text and "simcache" not in text and "simkey" not in text
        order = [text.index(part) for part in ("- name: First simulator call", "- name: Show the runner's setup")]
        assert order == sorted(order)
        assert "time xcrun simctl list -j devices > /dev/null" in text
        assert self.limits("First simulator call") == (5, 5)

    def test_unused_simulators_and_runtimes_go_before_the_boot_each_in_its_own_timed_step(self) -> None:
        text  = self.lane_job()
        names = ("- name: First simulator call",
                 "- name: Delete the simulators the tests do not use",
                 "- name: Delete the simulator runtimes the tests do not use", "- name: Show the runner's setup",
                 "- name: Start the simulator")
        order = [text.index(name) for name in names]
        assert order == sorted(order)
        for name, step in ("Delete the simulators the tests do not use", "trim-devices"), \
                          ("Delete the simulator runtimes the tests do not use", "trim-runtimes"):
            block = text[text.index(f"- name: {name}"):].split("\n\n")[0]
            assert "continue-on-error: true" in block and f"--step {step}" in block
        assert self.limits("Delete the simulators the tests do not use") == (2, 2)
        assert self.limits("Delete the simulator runtimes the tests do not use") == (3, 3)

    def test_the_build_cache_is_saved_even_when_the_run_fails(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        assert "uses: actions/cache@" not in text
        assert text.count("actions/cache/restore@") == 1 and text.count("actions/cache/save@") == 1
        step = text[text.index("- name: Save the build"):].split("\n\n")[0]
        assert "if: always() && steps." in step and "cache-hit != 'true'" in step
        assert "continue-on-error: true" in step, "a failed save must not fail the job"
        assert self.limits("Save the build") == (2, 2)
        assert text.index("- name: Hand the build to the tests") < text.index("- name: Save the build"), "a save before the hand-over loads the runner"

    def test_the_simulators_are_shut_down_after_the_tests_and_none_is_saved(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        assert "- name: Save the simulators" not in text
        assert "run: xcrun simctl shutdown all\n" in text, "a failed shutdown must show"
        assert text.index("- name: Shut the simulators down") > text.index("- name: Run the tests")
        assert "if: always()" in text[text.index("- name: Shut the simulators down"):].split("\n\n")[0]

    def test_spotlight_is_stopped_early_and_its_failure_is_allowed(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        step = text[text.index("- name: Stop Spotlight indexing"):].split("\n\n")[0]
        assert "continue-on-error: true" in step and "mdutil -a -i off" in step
        assert text.index("Stop Spotlight indexing") < text.index("- name: Build the app and the tests")

    def test_background_services_go_off_in_their_own_timed_step_that_may_fail(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        step = text[text.index("- name: Switch off the runner's background services"):].split("\n\n")[0]
        assert "continue-on-error: true" in step
        assert "IgnoreFileSystemDeviceInodeChanges -bool YES" in step and "mdutil -a -d" in step
        assert all(line.endswith("|| true") for line in step.splitlines() if "sudo -n" in line and "do" not in line.split())
        assert "ReportCrash" not in step and "CrashReporter" not in step, "the SpringBoard crash watch reads its reports"
        assert self.limits("Switch off the runner's background services") == (1, 1)
        assert text.index("Switch off the runner's") < text.index("- name: Build the app and the tests")

    def test_the_heartbeat_carries_free_memory_the_compressor_and_swap(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        step = text[text.index("- name: Run the tests"):].split("\n\n")[0]
        assert "occupied by compressor" in step and "vm.swapusage" in step
        assert "free ${free}MB comp ${comp}MB swap $swap" in step

    def test_the_memory_is_shown_before_and_after_the_services_go_off(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        step = text[text.index("- name: Show what holds the memory"):].split("\n\n")[0]
        assert "continue-on-error: true" in step and "--step machine" in step
        assert text.index("- name: Show the machine's size") < text.index("- name: Switch off the runner's")
        assert text.index("- name: Switch off the runner's") < text.index("- name: Show what holds the memory")
        assert self.limits("Show what holds the memory") == (1, 1)

    def test_each_job_outlasts_its_steps_and_together_they_stay_inside_120_minutes(self) -> None:
        build = self.job_and_steps(self.build_job(), "build")
        ui    = self.job_and_steps(self.lane_job(), "lane")
        tail  = self.job_and_steps(self.lane_job(), "tail")
        for job, steps in (build, ui, tail):
            assert job > steps
        assert ui[0] <= 120, "a UI lane runs beside the build"
        assert build[0] + tail[0] <= 120, "the tail lane runs after the build"

    def test_the_audit_fixture_goes_to_the_tests_in_the_build_tar(self) -> None:
        text = self.WORKFLOW.read_text(encoding="utf-8")
        assert "Fixtures/audit-session.jsonl build/Fixtures/" in text
        assert "build/DerivedData/Build/Products build/Fixtures" in text
        swift = SCRIPT.parents[2] / "FXIsoscopeTests" / "AuditTests.swift"
        assert "build/Fixtures/audit-session.jsonl" in swift.read_text(encoding="utf-8")

    def test_the_tests_run_in_lane_jobs_from_the_build_that_job_hands_over(self) -> None:
        text  = self.WORKFLOW.read_text(encoding="utf-8")
        build = self.build_job()
        tests = self.lane_job()
        ci    = self.CI.read_text(encoding="utf-8")
        assert "needs: [plan, build]" in ci and "needs: build" not in build and "needs: build" not in tests
        assert "- name: Build the app and the tests" in build and "- name: Run the tests" in tests
        assert "- name: Build the app and the tests" not in tests and "- name: Run the tests" not in build
        assert "xcrun simctl boot" not in build and "--step boot" not in build, "no simulator is started in the build job"
        assert "--step trim-" not in build, "nothing is deleted before the build"
        assert "name: build-for-tests" in build and "name: build-for-tests" in tests
        assert build.index("tar -czf") < build.index("actions/upload-artifact"), "an artifact keeps no permissions"
        for gone in ("--step project", "XcodeGen", "fx-scopekit"):
            assert gone not in tests, f"the tests run from the .xctestrun alone, so {gone} is not needed there"
        assert "SourcePackages" not in text and "Package.resolved" not in text.replace("# ", "")
        assert "ImageVersion" in tests
        assert "- name: Save the simulators" not in text
        assert "- name: Save the build" in build and "- name: Save the build" not in tests


class TestLimit:
    """
    --limit shortens one GitHub step's own run limit.
    """

    def test_the_limit_sets_the_run_timeout(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("GITHUB_ACTIONS", "true")
        monkeypatch.setattr(script, "RUN_TIMEOUT", script.RUN_TIMEOUT)
        script.XcodeRun.from_argv(["--runner", "--limit", "15", "--action", "build-for-testing", "--only", "FXIsoscopeTests/ThermalLogTests"])
        assert script.RUN_TIMEOUT == 900

    def test_the_limit_needs_the_runner(self, script: ModuleType) -> None:
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(["--limit", "5", "--item", "none"])

    def test_the_limit_is_at_least_a_minute(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("GITHUB_ACTIONS", "true")
        with pytest.raises(SystemExit):
            script.XcodeRun.from_argv(["--runner", "--limit", "0"])


class TestBeforeTheBoot:
    """
    011909, Tech Lead's piece: services off before the boot, tests from the .xctestrun alone, sleepd and assistantd kept,
    and what the next log must show.
    """

    def test_the_services_are_written_into_the_disabled_plist_before_the_boot(self, script: ModuleType,
                                                                              monkeypatch: pytest.MonkeyPatch,
                                                                              capsys: pytest.CaptureFixture[str]) -> None:
        events: list[str] = []
        monkeypatch.setattr(script, "first_device", lambda destination: "U1")
        monkeypatch.setattr(script, "booted", lambda: {})
        monkeypatch.setattr(script, "simctl", lambda *args: events.append(" ".join(args)) or "")
        assert script.start_boot("iPhone 18 Pro") == 0
        assert script.disabled_labels("U1") == {script.POSTERBOARD, *script.QUIET_SERVICES, *script.QUIET_BEFORE_BOOT}
        assert events == ["boot U1"]
        assert "written into the device's disabled.plist before its boot" in capsys.readouterr().out

    def test_what_the_plist_already_holds_is_kept(self, script: ModuleType) -> None:
        plist = script.DEVICES_DIR / "U1" / script.DISABLED_PLIST
        plist.parent.mkdir(parents=True)
        plist.write_bytes(script.plistlib.dumps({"com.apple.other": True, "com.apple.kept": False}))
        script.disable_before_boot("U1")
        held = script.plistlib.loads(plist.read_bytes())
        assert held["com.apple.other"] is True and held["com.apple.kept"] is False and held[script.POSTERBOARD] is True

    def test_a_plist_that_cannot_be_written_is_said_and_never_fails(self, script: ModuleType,
                                                                    monkeypatch: pytest.MonkeyPatch,
                                                                    tmp_path: Path) -> None:
        blocker = tmp_path / "file"
        blocker.write_text("x", encoding="utf-8")
        monkeypatch.setattr(script, "DEVICES_DIR", blocker)
        assert "could not write" in script.disable_before_boot("U1")
        assert script.disabled_labels("U1") == set()

    def test_services_off_before_the_boot_are_not_switched_off_again(self, script: ModuleType,
                                                                     monkeypatch: pytest.MonkeyPatch,
                                                                     capsys: pytest.CaptureFixture[str]) -> None:
        calls: list[tuple[str, ...]] = []
        monkeypatch.setattr(script, "first_device", lambda destination: "U1")
        monkeypatch.setattr(script, "simctl_checked", lambda *args, timeout: (calls.append(args) or (0, "")))
        script.disable_before_boot("U1")
        script.quiet_services("iPhone 18 Pro", time.perf_counter() + 1000)
        assert calls == []
        assert f"{len(script.QUIET_SERVICES)} services were off before the boot" in capsys.readouterr().out

    def test_the_services_off_before_every_boot_never_hold_a_kept_word(self, script: ModuleType) -> None:
        assert script.QUIET_BEFORE_BOOT
        assert not [label for label in script.QUIET_BEFORE_BOOT
                    if any(word in label.lower() for word in script.QUIET_KEEP)]

    def test_sleepd_and_assistantd_are_never_removed(self, script: ModuleType) -> None:
        listing = "\n".join(f"-\t0\t{label}" for label in
                            ("com.apple.sleepd", "com.apple.assistantd", "com.apple.siriactionsd", "com.apple.maild"))
        assert script.quiet_labels(listing) == ["com.apple.maild", "com.apple.siriactionsd"]
        assert not any(word in ("sleep", "assistantd") for word in script.QUIET_PATTERNS)

    def test_a_runners_tests_run_from_the_xctestrun_alone(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                          tmp_path: Path) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        products = tmp_path / script.DERIVED_DATA / "Build/Products"
        products.mkdir(parents=True)
        (products / "FXIsoscope_iphonesimulator27.0-arm64.xctestrun").write_text("", encoding="utf-8")
        run = script.XcodeRun.from_argv(["--runner", "--action", "test-without-building", "--only", "FXIsoscopeTests/ThermalLogTests"])
        argv = dataclasses.replace(run, root=tmp_path).to_argv()
        assert argv[argv.index("-xctestrun") + 1] == str(products / "FXIsoscope_iphonesimulator27.0-arm64.xctestrun")
        for gone in ("-project", "-scheme", "-derivedDataPath", *script.NO_RESOLVE_ARGS):
            assert gone not in argv
        assert "-only-testing:FXIsoscopeTests/ThermalLogTests" in argv and "-destination" in argv
        assert dataclasses.replace(run, root=tmp_path).runner_tests

    def test_the_project_is_not_generated_for_the_tests_job(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                            tmp_path: Path) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        run = script.XcodeRun.from_argv(["--runner", "--action", "test-without-building"])
        assert run.runner_tests
        assert not script.XcodeRun.from_argv(["--runner", "--action", "build-for-testing"]).runner_tests
        assert not script.XcodeRun.from_argv(["--runner", "--step", "simulator"]).runner_tests

    def test_the_machine_step_prints_the_image_version(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setenv("ImageOS", "macos26")
        monkeypatch.setenv("ImageVersion", "20261216.1")
        monkeypatch.setattr(script, "capture", lambda argv: "")
        run = dataclasses.replace(script.XcodeRun.from_argv(["--runner", "--step", "machine"]), root=tmp_path)
        run.setup_step()
        assert "image: macos26 20261216.1" in capsys.readouterr().out

    def test_a_load_sample_counts_the_simulator_processes_and_the_time_since_the_boot(self, script: ModuleType,
                                                                                    monkeypatch: pytest.MonkeyPatch,
                                                                                    tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SAMPLE_ROOT", tmp_path)
        (tmp_path / "build").mkdir()
        (tmp_path / script.BOOTED_AT_FILE).write_text(str(time.time() - 125), encoding="utf-8")

        def capture(argv: tuple[str, ...], timeout: float = 0) -> str:
            return ("/Library/CoreSimulator/Volumes/a/launchd_sim\n/usr/bin/x\n/Users/r/CoreSimulator/Devices/U/b\n"
                    if argv[0] == "ps" and argv[-1] == "comm" else "")

        monkeypatch.setattr(script, "capture", capture)
        sample = script.memory_sample()
        assert "simulator processes: 2, 125 s after the boot" in sample

    def test_a_load_sample_before_the_boot_says_no_time(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                        tmp_path: Path) -> None:
        monkeypatch.setattr(script, "SAMPLE_ROOT", tmp_path)
        monkeypatch.setattr(script, "capture", lambda argv, timeout=0: "")
        assert "simulator processes: 0\n" in script.memory_sample()

    def test_the_wait_step_marks_the_boot_and_the_sampler_counts_every_call(self, script: ModuleType,
                                                                            monkeypatch: pytest.MonkeyPatch,
                                                                            tmp_path: Path) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(script, "silence_posterboard", lambda destination: True)
        monkeypatch.setattr(script, "quiet_services", lambda *args, **kwargs: None)
        run = dataclasses.replace(script.XcodeRun.from_argv(["--runner", "--step", "simulator"]), root=tmp_path)
        assert run.setup_step() == 0
        assert float((tmp_path / script.BOOTED_AT_FILE).read_text(encoding="utf-8")) > 0
        assert script.MEMORY_CALLS == 3

    def test_the_first_test_case_is_timed(self, script: ModuleType, capsys: pytest.CaptureFixture[str]) -> None:
        proc = subprocess.Popen(["printf", "Build ok\\nTest Case '-[A b]' started.\\nTest Case '-[A c]' started.\\n"],
                                stdout=subprocess.PIPE, text=True)
        reader = script.EchoReader.start(proc)
        reader.finished(5)
        out = capsys.readouterr().out
        assert out.count("phase: first test case after") == 1

    def test_a_runners_tests_stop_plainly_when_the_build_left_no_xctestrun(self, script: ModuleType,
                                                                          monkeypatch: pytest.MonkeyPatch,
                                                                          tmp_path: Path,
                                                                          capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(script, "SAMPLE_ROOT", script.SAMPLE_ROOT)
        run = dataclasses.replace(script.XcodeRun.from_argv(["--runner", "--action", "test-without-building"]), root=tmp_path)
        assert run.execute_locked() == script.NO_XCTESTRUN_CODE
        assert "the build left no .xctestrun" in capsys.readouterr().out
        assert script.SAMPLE_ROOT == tmp_path

    @pytest.mark.parametrize("step", ["machine", "trim-devices", "trim-runtimes", "boot", "simulator"])
    def test_the_tests_jobs_steps_generate_no_project(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                      step: str) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        assert script.XcodeRun.from_argv(["--runner", "--step", step]).projectless

    @pytest.mark.parametrize("args", [["--step", "project"], ["--step", "generic-build"], ["--action", "build-for-testing"]])
    def test_the_builds_steps_still_generate_it(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                args: list[str]) -> None:
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        assert not script.XcodeRun.from_argv(["--runner", *args]).projectless

    @pytest.mark.parametrize("args", [["--step", "boot"], ["--step", "simulator", "--suite", "unit"], ["--step", "machine"],
                                      ["--step", "trim-devices"], ["--step", "trim-runtimes"],
                                      ["--action", "test-without-building"]])
    def test_main_needs_no_scopekit_for_the_tests_jobs_steps(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch,
                                                              tmp_path: Path, capsys: pytest.CaptureFixture[str],
                                                              args: list[str]) -> None:
        checkout = tmp_path / "alone" / "fx-isoscope"
        checkout.mkdir(parents=True)
        (checkout / "project.yml").write_text("name: x\n", encoding="utf-8")
        real = script.XcodeRun.from_argv
        monkeypatch.setattr(script.XcodeRun, "from_argv", classmethod(lambda cls, argv: dataclasses.replace(real(argv), root=checkout)))
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(sys, "argv", ["xcode-test", "--runner", *args])
        monkeypatch.setattr(script.XcodeRun, "setup_step", lambda self: 0)
        monkeypatch.setattr(script.XcodeRun, "execute", lambda self: 0)
        monkeypatch.setattr(script, "generate_project", lambda root: pytest.fail("no project here"))
        assert script.main() == 0
        assert "fx-scopekit" not in capsys.readouterr().out

    def test_main_still_asks_for_scopekit_where_the_project_is_generated(self, script: ModuleType,
                                                                         monkeypatch: pytest.MonkeyPatch,
                                                                         tmp_path: Path,
                                                                         capsys: pytest.CaptureFixture[str]) -> None:
        checkout = tmp_path / "alone" / "fx-isoscope"
        checkout.mkdir(parents=True)
        (checkout / "project.yml").write_text("name: x\n", encoding="utf-8")
        real = script.XcodeRun.from_argv
        monkeypatch.setattr(script.XcodeRun, "from_argv", classmethod(lambda cls, argv: dataclasses.replace(real(argv), root=checkout)))
        monkeypatch.setenv(script.RUNNER_ENV, "true")
        monkeypatch.setattr(sys, "argv", ["xcode-test", "--runner", "--step", "project"])
        assert script.main() == 2
        assert "no fx-scopekit beside the checkout" in capsys.readouterr().out
