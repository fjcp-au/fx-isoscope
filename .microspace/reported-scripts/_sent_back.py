"""
Used by xcode-test and _github: asks `build-queue` whether the item this run is for was sent back since the run began (034138).
The mark's path, format and the item parse live in build-queue; this only calls it. Any doubt answers no.
"""

from __future__ import annotations

import subprocess
import time
from datetime import datetime
from collections.abc import Callable
from dataclasses     import dataclass, field

type Seconds = float

BUILD_QUEUE:       str     = "build-queue"
QUERY_SECONDS:     Seconds = 30
POLL_SECONDS:      Seconds = 15
SENT_BACK_EXIT:    int     = 6
SENT_BACK_MESSAGE: str     = "item was sent back: run cancelled, nothing to rerun"

type Ask = Callable[[list[str]], subprocess.CompletedProcess[str]]


def host_ask(argv: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(argv, capture_output=True, text=True, timeout=QUERY_SECONDS)


@dataclass
class SentBack:
    """
    `since` is the wall-clock time (time.time()) the run began. `asked` answers at most once per `every` seconds,
    so a loop that polls fast does not run build-queue each time.
    """
    since: float
    ask:   Ask                  = host_ask
    clock: Callable[[], float]  = time.monotonic
    every: Seconds              = POLL_SECONDS
    last:  float | None         = field(default=None, init=False)

    @classmethod
    def from_now(cls) -> SentBack:
        return cls(since=time.time())

    def argv(self) -> list[str]:
        return [BUILD_QUEUE, "--command", "sent-back", "--since", self.since_iso()]

    def since_iso(self) -> str:
        return datetime.fromtimestamp(self.since).astimezone().isoformat(timespec="seconds")

    def asked(self) -> bool:
        now = self.clock()
        if self.last is not None and now - self.last < self.every:
            return False
        self.last = now
        try:
            done = self.ask(self.argv())
        except (OSError, subprocess.TimeoutExpired):
            return False
        return done.returncode == 0 and done.stdout.split()[:1] == ["yes"]
