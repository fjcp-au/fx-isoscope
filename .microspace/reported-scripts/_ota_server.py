"""
The over-the-air install's web server: serves one directory, read-only, on 127.0.0.1.

fx-macroharness runs it, as `.microspace/services.toml` declares, so it lives and stops with
FXMacroscope; never a tool (the leading `_` keeps MICA from loading it). `tailscale serve`
proxies the tailnet's HTTPS path to it, so it's reachable only from this Mac and the tailnet.

Usage: python3 -I _ota_server.py <directory> <port>
"""

import os
import subprocess
import sys
import time

from functools   import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib     import Path

HEALTH:        str   = "/ota-health"
SIGNATURE:     bytes = b"fx-isoscope-ota\n"
LABEL:         str   = "au.fjcp.fx-isoscope.ota"
LAUNCH_AGENTS: Path  = Path.home() / "Library" / "LaunchAgents"
UNDER_HARNESS: str   = "FX_MACROHARNESS_PROCESS"
BOOTOUT_WAIT:  float = 10.0


def main() -> int:
    directory, port = Path(sys.argv[1]), int(sys.argv[2])
    if os.environ.get(UNDER_HARNESS):
        retire_launch_agent()
    directory.mkdir(parents=True, exist_ok=True)
    ThreadingHTTPServer(("127.0.0.1", port), partial(Handler, directory=str(directory))).serve_forever()
    return 0


def retire_launch_agent() -> None:
    """
    The LaunchAgent that ran this server before fx-macroharness did: booted out, then waited
    for before the bind, since bootout returns before the old server lets go of the port.
    Only under the harness, so a copy launchd starts never boots out its own job.
    """
    plist = LAUNCH_AGENTS / f"{LABEL}.plist"
    if not plist.exists():
        return
    job = f"gui/{os.getuid()}/{LABEL}"
    subprocess.run(["launchctl", "bootout", job], capture_output=True, check=False)
    deadline = time.monotonic() + BOOTOUT_WAIT
    while loaded(job) and time.monotonic() < deadline:
        time.sleep(0.2)
    plist.unlink(missing_ok=True)
    print(f"retired the LaunchAgent {LABEL}", flush=True)


def loaded(job: str) -> bool:
    return subprocess.run(["launchctl", "print", job], capture_output=True, check=False).returncode == 0


class Handler(SimpleHTTPRequestHandler):
    """
    Static files with the types iOS insists on (a manifest must be text/xml), no caching,
    no directory listings, and a health line that `publish-iphone` uses to tell this
    server from anything else on the port.
    """

    extensions_map = {
        ".plist": "text/xml; charset=utf-8",
        ".ipa":   "application/octet-stream",
        ".html":  "text/html; charset=utf-8",
        ".png":   "image/png",
        "":       "application/octet-stream",
    }

    def do_GET(self) -> None:
        if self.path.split("?")[0] == HEALTH:
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(SIGNATURE)))
            self.end_headers()
            self.wfile.write(SIGNATURE)
            return
        super().do_GET()

    def list_directory(self, path):  # the base class's signature
        self.send_error(404)
        return None

    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store, must-revalidate")
        super().end_headers()


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
