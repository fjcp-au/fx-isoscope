"""
Tests for the xcode-results safe script (.microspace/safe-scripts/xcode-results.py).
"""

import importlib.util
import json
import subprocess

from pathlib import Path
from types   import ModuleType
from typing  import Any

import pytest

SCRIPT: Path = Path(__file__).resolve().parents[2] / ".microspace" / "safe-scripts" / "xcode-results.py"

PASSED_RUN: dict[str, Any] = {
    "devicesAndConfigurations": [{"device": {"deviceName": "iPhone 18 Pro", "osVersion": "27.0"},
                                  "expectedFailures": 0, "failedTests": 0, "passedTests": 105, "skippedTests": 0}],
    "expectedFailures": 0, "failedTests": 0, "passedTests": 84, "result": "Passed",
    "runtimeWarnings": [], "skippedTests": 0, "testFailures": [], "totalTestCount": 84,
}

FAILED_RUN: dict[str, Any] = {
    **PASSED_RUN,
    "result": "Failed", "passedTests": 83, "failedTests": 1,
    "testFailures": [{"targetName": "FXIsoscopeUITests", "testIdentifierString": "StatesUITests/testFirstRun()",
                      "failureText": " XCTAssertTrue failed \n"},
                     {"testName": "bare()", "failureText": "boom"},
                     {}],
    "runtimeWarnings": [{"text": "main thread hang"}, "plain warning"],
}


@pytest.fixture
def script() -> ModuleType:
    spec = importlib.util.spec_from_file_location("xcode_results", SCRIPT)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def fake_run(stdout: str, returncode: int = 0, stderr: str = ""):
    def run(argv: list[str], **_: Any) -> subprocess.CompletedProcess[str]:
        assert argv[:5] == ["xcrun", "xcresulttool", "get", "test-results", "summary"]
        return subprocess.CompletedProcess(argv, returncode, stdout, stderr)
    return run


def test_a_passed_run_reads_as_passed(script: ModuleType) -> None:
    summary = script.Summary.from_json(json.dumps(PASSED_RUN))
    assert summary.passed
    assert (summary.total, summary.passed_tests, summary.runs) == (84, 84, 105)
    assert summary.devices == ["iPhone 18 Pro (iOS 27.0)"]
    assert summary.to_text().splitlines() == [
        "result: Passed",
        "tests:  84 (84 passed, 0 failed, 0 skipped, 0 expected failures)",
        "runs:   105 (parameterised cases counted)",
        "device: iPhone 18 Pro (iOS 27.0)",
        "failures (0):",
        "runtime warnings (0):",
    ]


def test_a_failed_run_names_each_failure_and_warning(script: ModuleType) -> None:
    summary = script.Summary.from_json(json.dumps(FAILED_RUN))
    assert not summary.passed
    assert summary.failures == ["FXIsoscopeUITests/StatesUITests/testFirstRun(): XCTAssertTrue failed",
                                "bare(): boom",
                                "?: "]
    assert summary.runtime_warnings == ["main thread hang", "plain warning"]
    assert "  bare(): boom" in summary.to_text().splitlines()


def test_missing_fields_fall_back(script: ModuleType) -> None:
    summary = script.Summary.from_json(json.dumps({"devicesAndConfigurations": [{}, {"device": {}}]}))
    assert (summary.result, summary.total, summary.runs) == ("unknown", 0, 0)
    assert summary.devices == ["? (iOS ?)"]
    assert "device: unknown" in script.Summary.from_json("{}").to_text()


def test_main_without_a_bundle_says_so(script: ModuleType, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
                                       capsys: pytest.CaptureFixture[str]) -> None:
    monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
    monkeypatch.setattr(script, "RESULT_BUNDLE",  tmp_path / "build" / "tests.xcresult")
    assert script.main() == 1
    assert "no result bundle at build/tests.xcresult" in capsys.readouterr().out


@pytest.mark.parametrize(("run", "code"), [(PASSED_RUN, 0), (FAILED_RUN, 1)])
def test_main_exits_by_the_result(script: ModuleType, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
                                  capsys: pytest.CaptureFixture[str], run: dict[str, Any], code: int) -> None:
    (bundle := tmp_path / "tests.xcresult").mkdir()
    monkeypatch.setattr(script, "RESULT_BUNDLE", bundle)
    monkeypatch.setattr(script.subprocess, "run", fake_run(json.dumps(run)))
    assert script.main() == code
    assert capsys.readouterr().out.startswith(f"result: {run['result']}")


def test_main_passes_on_an_xcresulttool_error(script: ModuleType, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
                                              capsys: pytest.CaptureFixture[str]) -> None:
    (bundle := tmp_path / "tests.xcresult").mkdir()
    monkeypatch.setattr(script, "RESULT_BUNDLE", bundle)
    monkeypatch.setattr(script.subprocess, "run", fake_run("", returncode=64, stderr="Error: no permission"))
    assert script.main() == 64
    assert "Error: no permission" in capsys.readouterr().out
