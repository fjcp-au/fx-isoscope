"""
Tests for the GitHub run helper xcode-test uses: no gh or git runs, a fake command answers.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

import _github
from _github import GitHubRun, RunRefused


class FakeCommand:
    def __init__(self, runs: list[list[dict[str, object]]], dirty: str = "", tips: str = "origin/feat/x\n") -> None:
        self.runs   = runs
        self.dirty  = dirty
        self.tips   = tips
        self.calls: list[list[str]] = []
        self.views  = 0
        self.ends   = "success"

    def __call__(self, argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
        self.calls.append(argv)
        match argv[:3]:
            case ["git", "status", _]:
                out = self.dirty
            case ["git", "rev-parse", _]:
                out = "abcdef1234567\n"
            case ["git", "for-each-ref", *_]:
                out = self.tips
            case ["gh", "run", "list"]:
                out = json.dumps(self.runs.pop(0) if len(self.runs) > 1 else self.runs[0])
            case ["gh", "run", "view"] if "--log-failed" in argv:
                out = "\n".join(f"line {n}" for n in range(60))
            case ["gh", "run", "view"]:
                self.views += 1
                out = json.dumps({**RUNNING, "status": "completed", "conclusion": self.ends})
            case _:
                out = ""
        return subprocess.CompletedProcess(argv, 0, out, "")


RUNNING = {"databaseId": 7, "status": "in_progress", "conclusion": "", "url": "https://x/7", "displayTitle": "ci unit "}


def finished(conclusion: str, title: str = "ci unit ") -> dict[str, object]:
    return {**RUNNING, "status": "completed", "conclusion": conclusion, "displayTitle": title}


def run_of(command: FakeCommand, suite: str = "unit", filter: str = "") -> GitHubRun:
    return GitHubRun(root=Path("."), suite=suite, filter=filter, command=command, sleep=lambda seconds: None)


class TestExecute:
    def test_a_finished_run_of_the_commit_is_used_and_passes(self, capsys: pytest.CaptureFixture[str]) -> None:
        command = FakeCommand([[finished("success")]])
        assert run_of(command).execute() == _github.PASSED_EXIT
        assert not any(call[:3] == ["gh", "workflow", "run"] for call in command.calls)
        assert "run success: https://x/7" in capsys.readouterr().out

    def test_no_run_starts_one_with_the_suite_and_filter(self) -> None:
        command = FakeCommand([[], [finished("success", "ci unit FXIsoscopeTests/A")]])
        assert run_of(command, filter="FXIsoscopeTests/A").execute() == _github.PASSED_EXIT
        dispatch = next(call for call in command.calls if call[:3] == ["gh", "workflow", "run"])
        assert dispatch[4:] == ["--ref", "feat/x", "-f", "suite=unit", "-f", "filter=FXIsoscopeTests/A", "--repo", _github.REPO]

    def test_another_suites_run_is_not_taken(self) -> None:
        command = FakeCommand([[finished("success", "ci ui-1 ")], [finished("success", "ci ipad ")]])
        assert run_of(command, "ipad").execute() == _github.PASSED_EXIT
        assert any(call[:3] == ["gh", "workflow", "run"] for call in command.calls)

    def test_a_running_run_is_waited_for(self) -> None:
        command = FakeCommand([[RUNNING]])
        assert run_of(command).execute() == _github.PASSED_EXIT
        assert command.views == 1

    def test_a_failed_run_prints_the_tail_of_its_log(self, capsys: pytest.CaptureFixture[str]) -> None:
        assert run_of(FakeCommand([[finished("failure")]])).execute() == _github.FAILED_EXIT
        out = capsys.readouterr().out
        assert "the last 40 of 60 failed-step lines:" in out and "line 59" in out and "line 19" not in out

    def test_a_run_cancelled_while_waited_for_is_waiting(self, capsys: pytest.CaptureFixture[str]) -> None:
        command = FakeCommand([[RUNNING]])
        command.ends = "cancelled"
        assert run_of(command).execute() == _github.WAITING_EXIT
        assert "cancelled" in capsys.readouterr().out

    def test_only_cancelled_runs_start_a_fresh_one(self) -> None:
        command = FakeCommand([[finished("cancelled")], [finished("cancelled"), finished("success")]])
        assert run_of(command).execute() == _github.PASSED_EXIT
        assert any(call[:3] == ["gh", "workflow", "run"] for call in command.calls), "a new run was started"

    def test_a_failed_run_says_how_to_run_again(self, capsys: pytest.CaptureFixture[str]) -> None:
        run_of(FakeCommand([[finished("failure")]])).execute()
        assert "push a new commit" in capsys.readouterr().out

    def test_from_root_names_the_suite_and_filter(self) -> None:
        run = GitHubRun.from_root(Path("."), "ui-1", "A/B")
        assert run.title == ["ci", "ui-1", "A/B"]

    def test_a_live_run_beats_a_cancelled_one(self) -> None:
        command = FakeCommand([[finished("cancelled"), finished("success")]])
        assert run_of(command).find("abc")["conclusion"] == "success"

    def test_a_run_that_never_ends_is_still_going(self, monkeypatch: pytest.MonkeyPatch,
                                                  capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(_github, "WAIT_SECONDS", -1)
        assert run_of(FakeCommand([[RUNNING]])).execute() == _github.WAITING_EXIT
        assert "still running" in capsys.readouterr().out

    def test_no_run_appearing_is_a_refusal(self, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(_github, "FOUND_SECONDS", -1)
        assert run_of(FakeCommand([[]])).execute() == _github.REFUSED_EXIT
        assert "no run of ci.yml appeared" in capsys.readouterr().out

    def test_uncommitted_work_is_refused(self, capsys: pytest.CaptureFixture[str]) -> None:
        assert run_of(FakeCommand([[]], dirty=" M a.py\n")).execute() == _github.REFUSED_EXIT
        assert "uncommitted changes" in capsys.readouterr().out

    def test_an_unpushed_commit_is_refused(self, capsys: pytest.CaptureFixture[str]) -> None:
        assert run_of(FakeCommand([[]], tips="origin\norigin/HEAD\n")).execute() == _github.REFUSED_EXIT
        assert "is not pushed" in capsys.readouterr().out


class TestGh:
    @pytest.mark.parametrize("args, why", [
        (("repo", "delete"),                                  "gh repo delete is not allowed"),
        (("run", "list", "--web"),                            "gh argument --web is not allowed"),
        (("workflow", "run", "other.yml"),                    "only the workflow ci.yml may be dispatched"),
        (("run", "list", "--workflow", "other.yml"),          "only the workflow ci.yml may be read"),
    ])
    def test_only_a_runs_own_commands_are_allowed(self, args: tuple[str, ...], why: str) -> None:
        with pytest.raises(RunRefused, match=why):
            run_of(FakeCommand([[]])).gh(*args)

    def test_a_failing_command_is_a_refusal(self) -> None:
        def failing(argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
            return subprocess.CompletedProcess(argv, 1, "", "no auth")

        with pytest.raises(RunRefused, match=r"failed \(1\): no auth"):
            GitHubRun(root=Path("."), suite="unit", command=failing).git("status")

    def test_a_command_that_cannot_run_is_a_refusal(self) -> None:
        def missing(argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
            raise FileNotFoundError("gh")

        with pytest.raises(RunRefused, match="could not run"):
            GitHubRun(root=Path("."), suite="unit", command=missing).git("status")

    def test_the_host_command_runs_a_process(self, tmp_path: Path) -> None:
        done = _github.host_command(["pwd"], tmp_path)
        assert done.returncode == 0 and done.stdout.strip() == str(tmp_path.resolve())
