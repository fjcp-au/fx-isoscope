# ---
# description: summarise the last xcode-test run's result bundle (build/tests.xcresult) with xcresulttool, which cannot run in the sandbox (it writes into the bundle even to read it). read-only, local, no network.
# args:        []
# timeout:     120
# stdout:      the result, the test and run counts, the device, then each failure and runtime warning; exit 1 when the run did not pass or there is no bundle
# ---

"""
Summarise the last xcode-test run's result bundle, on the host.
"""

import json
import subprocess
import sys

from dataclasses import dataclass, field
from pathlib     import Path
from typing      import Any, Self

type Count = int

WORKSPACE_ROOT: Path = Path(__file__).resolve().parents[2]
RESULT_BUNDLE:  Path = WORKSPACE_ROOT / "build" / "tests.xcresult"


def main() -> int:
    if not RESULT_BUNDLE.is_dir():
        print(f"error: no result bundle at {RESULT_BUNDLE.relative_to(WORKSPACE_ROOT)}; run xcode-test with action=test first")
        return 1
    proc = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary",
                           "--path", str(RESULT_BUNDLE), "--compact"],
                          capture_output=True, text=True, errors="replace")
    if proc.returncode != 0:
        print(proc.stdout + proc.stderr)
        return proc.returncode
    summary = Summary.from_json(proc.stdout)
    print(summary.to_text())
    return 0 if summary.passed else 1


@dataclass
class Summary:
    result:            str
    total:             Count
    passed_tests:      Count
    failed_tests:      Count
    skipped_tests:     Count
    expected_failures: Count
    runs:              Count
    devices:           list[str]
    failures:          list[str] = field(default_factory=list)
    runtime_warnings:  list[str] = field(default_factory=list)

    @classmethod
    def from_json(cls, text: str) -> Self:
        data:    dict[str, Any]       = json.loads(text)
        configs: list[dict[str, Any]] = data.get("devicesAndConfigurations", [])
        return cls(result            = data.get("result", "unknown"),
                   total             = data.get("totalTestCount", 0),
                   passed_tests      = data.get("passedTests", 0),
                   failed_tests      = data.get("failedTests", 0),
                   skipped_tests     = data.get("skippedTests", 0),
                   expected_failures = data.get("expectedFailures", 0),
                   runs              = sum(config.get(key, 0) for config in configs for key in RUN_KEYS),
                   devices           = [device_name(config["device"]) for config in configs if "device" in config],
                   failures          = [failure_line(failure) for failure in data.get("testFailures", [])],
                   runtime_warnings  = [warning_line(warning) for warning in data.get("runtimeWarnings", [])])

    @property
    def passed(self) -> bool:
        return self.result == "Passed"

    def to_text(self) -> str:
        lines = [f"result: {self.result}",
                 f"tests:  {self.total} ({self.passed_tests} passed, {self.failed_tests} failed, "
                 f"{self.skipped_tests} skipped, {self.expected_failures} expected failures)",
                 f"runs:   {self.runs} (parameterised cases counted)",
                 f"device: {', '.join(self.devices) or 'unknown'}"]
        for title, items in (("failures", self.failures), ("runtime warnings", self.runtime_warnings)):
            lines.append(f"{title} ({len(items)}):")
            lines.extend(f"  {item}" for item in items)
        return "\n".join(lines)


RUN_KEYS: tuple[str, ...] = ("passedTests", "failedTests", "skippedTests", "expectedFailures")


def device_name(device: dict[str, Any]) -> str:
    return f"{device.get('deviceName', '?')} (iOS {device.get('osVersion', '?')})"


def failure_line(failure: dict[str, Any]) -> str:
    test  = failure.get("testIdentifierString") or failure.get("testName")
    where = "/".join(part for part in (failure.get("targetName"), test) if part)
    return f"{where or '?'}: {failure.get('failureText', '').strip()}"


def warning_line(warning: Any) -> str:
    return str(warning.get("text", warning)) if isinstance(warning, dict) else str(warning)


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
