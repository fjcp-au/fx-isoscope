"""
Used by xcode-test: finds or starts the GitHub run of ci.yml for the pushed commit and suite, waits, prints the end of a
failure's log. It goes through `gh`, with only the commands and flags a run needs (020350).
"""

from __future__ import annotations

import json
import subprocess
import time
from datetime import datetime
from collections.abc import Callable
from dataclasses     import dataclass
from pathlib         import Path
from typing          import Self

from _sent_back import SENT_BACK_EXIT, SENT_BACK_MESSAGE, SentBack

type Seconds = float

PASSED_EXIT:   int = 0
FAILED_EXIT:   int = 1
REFUSED_EXIT:  int = 2
WAITING_EXIT:  int = 5
REPO:          str = "fjcp-au/fx-isoscope"
WORKFLOW:      str = "ci.yml"
GH_COMMANDS:   frozenset[tuple[str, str]] = frozenset({("workflow", "run"), ("run", "list"), ("run", "view"), ("run", "cancel")})
GH_FLAGS:      frozenset[str] = frozenset({"--ref", "--workflow", "--commit", "--limit", "--json", "--log-failed", "-f"})
LOG_TAIL:      int = 40
FOUND_SECONDS: Seconds = 120
WAIT_SECONDS:  Seconds = 2700
POLL_SECONDS:  Seconds = 15
RUN_FIELDS:    str = "databaseId,status,conclusion,url,headBranch,displayTitle,createdAt"

type Command = Callable[[list[str], Path], subprocess.CompletedProcess[str]]


class RunRefused(Exception): ...


class RunSentBack(Exception): ...


def host_command(argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(argv, cwd=cwd, capture_output=True, text=True, timeout=120)


@dataclass(frozen=True)
class GitHubRun:
    """
    One ci.yml run: `suite`, or the one test class or test in `filter`. The workflow's `run-name` is
    `ci <suite> <filter>`, which tells one run of a commit from another.
    """
    root:    Path
    suite:   str
    filter:  str = ""
    command: Command = host_command
    sleep:   Callable[[Seconds], None] = time.sleep
    # asked on each poll of the wait; None (the default) never cancels
    sent_back: SentBack | None = None

    @classmethod
    def from_root(cls, root: Path, suite: str, filter: str = "") -> Self:
        return cls(root=root, suite=suite, filter=filter, sent_back=SentBack.from_now())

    @property
    def title(self) -> list[str]:
        return ["ci", self.suite, *self.filter.split()]

    def execute(self) -> int:
        try:
            commit, branch = self.to_pushed_commit()
            print(f"checkout: {self.root}\ncommit: {commit} on {branch}")
            run = self.to_run(commit, branch)
            # a found run counts as this tool's own on the checkout's own branch; until build-queue names the run on the
            # claim (032439), a found run on any other branch is left running
            run = {**run, "started": bool(run.get("started")) or run.get("headBranch") == branch}
            self.to_run_start(run)
            print(f"run: {run['url']}")
            run = self.wait_for(run)
        except RunRefused as refusal:
            print(f"refused: {refusal}")
            return REFUSED_EXIT
        except RunSentBack:
            return SENT_BACK_EXIT

        if run["status"] != "completed":
            print(f"still running after {WAIT_SECONDS:.0f} s: {run['url']}\nrun the same tool again to keep waiting for it")
            return WAITING_EXIT

        print(f"run {run['conclusion']}: {run['url']}")
        if run["conclusion"] == "success":
            return PASSED_EXIT

        if run["conclusion"] == "cancelled":
            print("the run was cancelled, usually replaced by a newer run on the same branch: run the same tool again")
            return WAITING_EXIT

        print(self.to_failure_log(run))
        print("a finished run of a commit is reused: to run it again (a flaky test), push a new commit")
        return FAILED_EXIT

    def to_pushed_commit(self) -> tuple[str, str]:
        """
        The commit GitHub will build: refuses uncommitted work, and a commit that is not the tip of a pushed branch
        """
        if changes := self.git("status", "--porcelain", "--untracked-files=no").strip():
            raise RunRefused(f"uncommitted changes, commit and push them first:\n{changes}")

        commit = self.git("rev-parse", "HEAD").strip()
        tips   = [name.removeprefix("origin/")
                  for name in self.git("for-each-ref", "--points-at", "HEAD", "--format=%(refname:short)", "refs/remotes/origin").split()
                  if name not in ("origin", "origin/HEAD")]
        if not tips:
            raise RunRefused(f"{commit[:7]} is not pushed as the tip of a branch on origin: push it first")
        return commit, tips[0]

    def to_run(self, commit: str, branch: str) -> dict[str, object]:
        if found := self.find(commit):
            return found

        self.gh("workflow", "run", WORKFLOW, "--ref", branch, "-f", f"suite={self.suite}", "-f", f"filter={self.filter}")
        deadline = time.monotonic() + FOUND_SECONDS

        while time.monotonic() < deadline:
            self.sleep(POLL_SECONDS)
            if found := self.find(commit):
                return {**found, "started": True}
        raise RunRefused(f"no run of {WORKFLOW} appeared for {commit[:7]} within {FOUND_SECONDS:.0f} s")

    def find(self, commit: str) -> dict[str, object] | None:
        runs = json.loads(self.gh("run", "list", "--workflow", WORKFLOW, "--commit", commit, "--limit", "20", "--json", RUN_FIELDS))
        mine = [each for each in runs if str(each["displayTitle"]).split() == self.title]
        # a cancelled run is passed over, so only cancelled ones start a fresh run
        return next((each for each in mine if each["conclusion"] != "cancelled"), None)

    def to_run_start(self, run: dict[str, object]) -> None:
        """
        A send-back counts from the run's own start, so a rerun after the wait limit sees one made between the waits
        """
        if self.sent_back and isinstance(created := run.get("createdAt"), str):
            self.sent_back.since = datetime.fromisoformat(created).timestamp()

    def wait_for(self, run: dict[str, object]) -> dict[str, object]:
        deadline = time.monotonic() + WAIT_SECONDS
        own      = bool(run.get("started"))

        while run["status"] != "completed" and time.monotonic() < deadline:
            self.sleep(POLL_SECONDS)
            run = json.loads(self.gh("run", "view", str(run["databaseId"]), "--json", RUN_FIELDS))
            if run["status"] != "completed" and self.sent_back and self.sent_back.asked():
                self.to_cancelled(run, own)
        return run

    def to_cancelled(self, run: dict[str, object], own: bool) -> None:
        """
        The item was sent back: cancel the run this tool started, or found on the checkout's own branch, then stop. Any
        other found run may serve a candidate or another item, so it is left running. A failed cancel is said, and the run
        ends on its own, as before.
        """
        if not own:
            print(f"the run {run['url']} was not started by this tool, nor on this checkout's branch: left running")
            print(SENT_BACK_MESSAGE.replace("run cancelled", "run left running"))
            raise RunSentBack
        try:
            self.gh("run", "cancel", str(run["databaseId"]))
            print(f"cancelled {run['url']}")
        except RunRefused as failure:
            print(f"could not cancel the run, it ends on its own: {failure}")
        print(SENT_BACK_MESSAGE)
        raise RunSentBack

    def to_failure_log(self, run: dict[str, object]) -> str:
        lines = self.gh("run", "view", str(run["databaseId"]), "--log-failed", check=False).splitlines()
        return "\n".join([f"the last {min(LOG_TAIL, len(lines))} of {len(lines)} failed-step lines:", *lines[-LOG_TAIL:]])

    def git(self, *args: str) -> str:
        return self.call(["git", *args])

    def gh(self, *args: str, check: bool = True) -> str:
        self.to_checked(args)
        return self.call(["gh", *args, "--repo", REPO], check)

    def to_checked(self, args: tuple[str, ...]) -> None:
        if tuple(args[:2]) not in GH_COMMANDS:
            raise RunRefused(f"gh {' '.join(args[:2])} is not allowed: only {WORKFLOW} runs of {REPO} are dispatched and read")

        flags = [each for each in args[2:] if each.startswith("-")]
        if (bad := [each for each in flags if each not in GH_FLAGS]):
            raise RunRefused(f"gh argument {bad[0]} is not allowed")

        if args[:2] == ("workflow", "run") and args[2:3] != (WORKFLOW,):
            raise RunRefused(f"only the workflow {WORKFLOW} may be dispatched")

        if "--workflow" in args and args[args.index("--workflow") + 1] != WORKFLOW:
            raise RunRefused(f"only the workflow {WORKFLOW} may be read")

    def call(self, argv: list[str], check: bool = True) -> str:
        try:
            done = self.command(argv, self.root)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise RunRefused(f"{' '.join(argv[:3])} could not run: {error}") from error

        if check and done.returncode != 0:
            raise RunRefused(f"{' '.join(argv[:3])} failed ({done.returncode}): {(done.stderr or done.stdout).strip()}")
        return done.stdout
