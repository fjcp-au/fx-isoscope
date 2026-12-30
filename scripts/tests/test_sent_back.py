"""
Tests for 034138: a run is cancelled when its item was sent back. No gh, git or build-queue runs; fakes answer.
"""

from __future__ import annotations

import json
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path
from types   import ModuleType

import pytest

import _github
import _sent_back
from _github       import GitHubRun
from _sent_back    import SENT_BACK_EXIT, SENT_BACK_MESSAGE, SentBack
from test_github   import FakeCommand, RUNNING
from test_xcode_test import script  # noqa: F401  (the fixture that loads xcode-test with its module registered)


# a run found on the checkout's own branch (the fake's tip is origin/feat/x), and one on another branch
OWN:   dict[str, object] = {**RUNNING, "headBranch": "feat/x"}
OTHER: dict[str, object] = {**RUNNING, "headBranch": "feat/other"}


class StillRunning(FakeCommand):
    """
    A run that never completes by itself: `gh run view` keeps saying in_progress
    """

    def __call__(self, argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
        if argv[:3] == ["gh", "run", "view"] and "--log-failed" not in argv:
            self.calls.append(argv)
            return subprocess.CompletedProcess(argv, 0, json.dumps(RUNNING), "")
        return super().__call__(argv, cwd)


def answer(out: str, code: int = 0) -> _sent_back.Ask:
    return lambda argv: subprocess.CompletedProcess(argv, code, out, "")


class TestSentBack:
    def test_yes_means_sent_back(self) -> None:
        assert SentBack(since=1.0, ask=answer("yes\n")).asked()

    @pytest.mark.parametrize("out, code", [("no\n", 0), ("", 0), ("yes\n", 1), ("garbage", 0)])
    def test_anything_else_is_no(self, out: str, code: int) -> None:
        assert not SentBack(since=1.0, ask=answer(out, code)).asked()

    def test_a_failing_tool_is_no(self) -> None:
        def broken(argv: list[str]) -> subprocess.CompletedProcess[str]:
            raise OSError("no build-queue")

        assert not SentBack(since=1.0, ask=broken).asked()

    def test_it_asks_with_the_start_time(self) -> None:
        seen: list[list[str]] = []

        def ask(argv: list[str]) -> subprocess.CompletedProcess[str]:
            seen.append(argv)
            return subprocess.CompletedProcess(argv, 0, "no", "")

        SentBack(since=1234.4, ask=ask).asked()
        assert seen == [["build-queue", "--command", "sent-back", "--since", SentBack(since=1234.4).since_iso()]]

    def test_the_time_is_iso_8601_with_an_offset(self) -> None:
        parsed = datetime.fromisoformat(SentBack(since=1234.4).since_iso())
        assert parsed.utcoffset() is not None
        assert parsed.timestamp() == 1234

    def test_it_asks_once_per_interval(self) -> None:
        now   = [0.0]
        calls = []

        def ask(argv: list[str]) -> subprocess.CompletedProcess[str]:
            calls.append(argv)
            return subprocess.CompletedProcess(argv, 0, "no", "")

        check = SentBack(since=1.0, ask=ask, clock=lambda: now[0], every=15)
        check.asked()
        now[0] = 5
        check.asked()
        now[0] = 16
        check.asked()
        assert len(calls) == 2

    def test_from_now_starts_now(self) -> None:
        assert abs(SentBack.from_now().since - time.time()) < 5


class TestGitHubWait:
    def run_of(self, command: FakeCommand, check: SentBack | None) -> GitHubRun:
        return GitHubRun(root=Path("."), suite="unit", command=command, sleep=lambda seconds: None, sent_back=check)

    def test_a_send_back_cancels_the_run_and_ends_with_its_own_code(self, capsys: pytest.CaptureFixture[str]) -> None:
        command = StillRunning([[OWN]])
        run     = self.run_of(command, SentBack(since=1.0, ask=answer("yes")))
        assert run.execute() == SENT_BACK_EXIT == _github.SENT_BACK_EXIT
        cancel = [call for call in command.calls if call[:3] == ["gh", "run", "cancel"]]
        assert cancel == [["gh", "run", "cancel", "7", "--repo", _github.REPO]]
        out = capsys.readouterr().out
        assert SENT_BACK_MESSAGE in out
        assert "run the same tool again" not in out

    def test_no_send_back_waits_as_before(self) -> None:
        class InProgressOnce(FakeCommand):
            def __call__(self, argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
                if argv[:3] == ["gh", "run", "view"] and "--log-failed" not in argv and self.views == 0:
                    self.views += 1
                    self.calls.append(argv)
                    return subprocess.CompletedProcess(argv, 0, json.dumps(RUNNING), "")
                return super().__call__(argv, cwd)

        asks: list[list[str]] = []

        def ask(argv: list[str]) -> subprocess.CompletedProcess[str]:
            asks.append(argv)
            return subprocess.CompletedProcess(argv, 0, "no", "")

        command = InProgressOnce([[OWN]])
        assert self.run_of(command, SentBack(since=1.0, ask=ask, every=0)).execute() == _github.PASSED_EXIT
        assert len(asks) >= 1
        assert not any(call[:3] == ["gh", "run", "cancel"] for call in command.calls)

    def test_a_found_run_on_another_branch_is_left_running(self, capsys: pytest.CaptureFixture[str]) -> None:
        command = StillRunning([[OTHER]])
        assert self.run_of(command, SentBack(since=1.0, ask=answer("yes"))).execute() == SENT_BACK_EXIT
        assert not any(call[:3] == ["gh", "run", "cancel"] for call in command.calls)
        assert "left running" in capsys.readouterr().out

    def test_a_run_this_tool_started_is_cancelled_on_any_branch(self) -> None:
        command = StillRunning([[], [OTHER]])
        assert self.run_of(command, SentBack(since=1.0, ask=answer("yes"))).execute() == SENT_BACK_EXIT
        assert any(call[:3] == ["gh", "run", "cancel"] for call in command.calls)

    def test_the_check_counts_from_the_runs_own_start(self) -> None:
        seen: list[list[str]] = []

        def ask(argv: list[str]) -> subprocess.CompletedProcess[str]:
            seen.append(argv)
            return subprocess.CompletedProcess(argv, 0, "yes", "")

        found   = {**OWN, "createdAt": "2026-12-30T01:00:00Z"}
        command = StillRunning([[found]])
        assert self.run_of(command, SentBack(since=time.time(), ask=ask)).execute() == SENT_BACK_EXIT
        assert datetime.fromisoformat(seen[0][-1]).timestamp() == datetime.fromisoformat("2026-12-30T01:00:00+00:00").timestamp()

    def test_no_check_never_cancels(self) -> None:
        command = FakeCommand([[RUNNING]])
        assert self.run_of(command, None).execute() == _github.PASSED_EXIT

    def test_a_failed_cancel_is_said_and_the_run_still_stops_waiting(self, capsys: pytest.CaptureFixture[str]) -> None:
        class Failing(StillRunning):
            def __call__(self, argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
                if argv[:3] == ["gh", "run", "cancel"]:
                    return subprocess.CompletedProcess(argv, 1, "", "network")
                return super().__call__(argv, cwd)

        run = self.run_of(Failing([[OWN]]), SentBack(since=1.0, ask=answer("yes")))
        assert run.execute() == SENT_BACK_EXIT
        assert "could not cancel the run" in capsys.readouterr().out

    def test_from_root_checks_by_default(self) -> None:
        assert GitHubRun.from_root(Path("."), "unit").sent_back is not None


class TestLocalRun:
    def test_a_send_back_kills_xcodebuild(self, script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        monkeypatch.setattr(script, "WATCH_EVERY", 0.1)
        monkeypatch.setattr(script, "KILL_GRACE", 2.0)
        (stub := tmp_path / "build.py").write_text("import time\ntime.sleep(60)\n", encoding="utf-8")
        output, code = script.run_watched([sys.executable, "-I", str(stub)], Path.cwd(), time.monotonic() + 30, None,
                                          sent_back=SentBack(since=1.0, ask=answer("yes")))
        assert code == SENT_BACK_EXIT
        assert SENT_BACK_MESSAGE in output
