#!/usr/bin/env -S uv run --script
# ---
# description: "publish FXIsoscope for an over-the-air install on the user's iPhone, over Tailscale, from anywhere (devicectl reaches the phone only on the same link; use install-iphone at home). serves the development-signed .ipa that release-ipa staged in build-release (never builds; refuses with none staged), checks a registered iPhone is in its profile, writes the manifest and an install page with one Install latest build button, swaps them in for the local server, and checks end to end that the manifest is served as XML and the .ipa downloads over HTTPS. the server on 127.0.0.1 is FXMacroscope's (its harness runs it, as .microspace/services.toml declares): with FXMacroscope quit it fails after publishing, saying so. sets up, once and idempotently, the `tailscale serve` path /fxisoscope (tailnet only, never funnel; / is left alone). host operation, no app release involved."
# args:
#   - name: version
#     arg-type: string
#     description: "the release's version, whose staged .ipa is served (default: the newest v-tag's)."
# timeout:     1800
# stdout:      each step's result, then the install page's https address; exit 1 on any failure
# ---

"""
Publish FXIsoscope's staged release .ipa for an over-the-air (itms-services) install over Tailscale.
"""

import argparse
import html
import plistlib
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

from pathlib import Path

import _ipa_build

from _ipa_build import BUNDLE_ID, WORKSPACE_ROOT, Build, Failure, known_devices, provisioned_devices, staged_ipa

# The staged IPA is found under the shared root (as release-ipa stages it); the install page's folder is this repo's, where its server reads.
OTA:            Path = Path(__file__).resolve().parents[2] / "build" / "ota"
PUBLIC:         Path = OTA / "public"
TAILSCALE:      str  = "/usr/local/bin/tailscale"
PORT:           int  = 8791
SERVE_PATH:     str  = "/fxisoscope"
HEALTH:         str  = "fx-isoscope-ota\n"

# MICA hands its scripts proxy variables; the local server and the tailnet are reached directly.
DIRECT = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", default="")
    version = parser.parse_args().version or None
    try:
        host = tailnet_host()
        print(f"tailnet host: {host}")
        build = staged_ipa(version)[1]
        check_profile(build.ipa)
        base = f"https://{host}{SERVE_PATH}"
        publish(build, base)
        ensure_serve()
        ensure_server()
        check(base, build)
    except Failure as failure:
        print(f"ERROR: {failure}", file=sys.stderr)
        return 1
    print(f"\nDone. On the iPhone, with Tailscale connected, open in Safari:\n\n    {base}/\n")
    return 0


# MARK: Checking the profile

def check_profile(ipa: Path) -> None:
    """
    iOS refuses an over-the-air install on a device missing from the profile, with nothing
    but "Unable to install", so say which known devices it covers before publishing.
    """
    allowed = set(provisioned_devices(ipa))
    covered = [name for udid, name in known_devices().items() if udid in allowed]
    if not covered:
        raise Failure(f"no device this Mac knows is in the profile ({len(allowed)} devices); "
                      "register the phone by one Run from Xcode by hand, then run release-ipa again")
    print(f"profile covers: {', '.join(covered)}")


# MARK: Publishing

def publish(build: Build, base: str) -> None:
    """
    Swap the new build in: the .ipa under its own name, then the page, the manifest last,
    so the phone never reads a manifest naming a file that isn't there yet.
    """
    builds = PUBLIC / "builds"
    builds.mkdir(parents=True, exist_ok=True)
    name   = build.asset_name
    staged = builds / f".{name}.part"
    shutil.copyfile(build.ipa, staged)
    staged.replace(builds / name)
    if build.icon:
        replace(PUBLIC / "icon.png", build.icon)
    replace(PUBLIC / "index.html", page(build, base).encode())
    replace(PUBLIC / "manifest.plist", manifest(build, f"{base}/builds/{name}", base))
    for old in builds.glob("*.ipa"):
        if old.name != name:
            old.unlink()
    print(f"published: {name}")


def manifest(build: Build, ipa_url: str, base: str) -> bytes:
    assets = [{"kind": "software-package", "url": ipa_url}]
    if build.icon:
        assets += [{"kind": kind, "needs-shine": False, "url": f"{base}/icon.png"}
                   for kind in ("display-image", "full-size-image")]
    return plistlib.dumps({"items": [{
        "assets":   assets,
        "metadata": {"bundle-identifier": BUNDLE_ID, "bundle-version": build.number,
                     "kind": "software", "platform-identifier": "com.apple.platform.iphoneos",
                     "title": "FXIsoscope"},
    }]})


def page(build: Build, base: str) -> str:
    install = html.escape(f"itms-services://?action=download-manifest&url={base}/manifest.plist")
    built   = time.strftime("%d %b %Y, %H:%M")
    icon    = f'<img src="{base}/icon.png" alt="" width="96" height="96">' if build.icon else ""
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FXIsoscope</title>
<style>
  body {{ font: -apple-system-body; font-family: system-ui; text-align: center; padding: 3em 1.5em;
          color-scheme: light dark; }}
  img {{ border-radius: 22px; }}
  a.install {{ display: inline-block; margin: 1.5em 0; padding: 0.9em 1.6em; border-radius: 14px;
               background: #0a84ff; color: white; font-weight: 600; text-decoration: none; }}
  p {{ color: gray; }}
</style>
</head>
<body>
{icon}
<h1>FXIsoscope</h1>
<a class="install" href="{install}">Install latest build</a>
<p>Version {html.escape(build.version)} ({html.escape(build.number)}), published {built}</p>
<p>Open in Safari, with Tailscale connected. The app installs in the background.</p>
</body>
</html>
"""


def replace(target: Path, content: bytes) -> None:
    staged = target.with_name(f".{target.name}.part")
    staged.write_bytes(content)
    staged.replace(target)


# MARK: Serving

def ensure_server() -> None:
    """
    FXMacroscope's harness runs the server (`.microspace/services.toml`), so it lives and
    stops with the app; this only checks that it answers. It reads each file on each
    request, so a new build needs no restart.
    """
    if healthy():
        print(f"server: running on 127.0.0.1:{PORT}")
        return
    if (other := local(f"http://127.0.0.1:{PORT}/")) is not None:
        raise Failure(f"port {PORT} is taken by something else ({other})")
    raise Failure(f"the install page server isn't running on 127.0.0.1:{PORT}: open FXMacroscope, "
                  "whose harness runs it; the build is published, and the page works once it runs")


def ensure_serve() -> None:
    status = subprocess.run([TAILSCALE, "serve", "status", "--json"],
                            capture_output=True, text=True, check=False).stdout
    if f'"{SERVE_PATH}"' in status and f"127.0.0.1:{PORT}" in status:
        print(f"tailscale serve: {SERVE_PATH} → 127.0.0.1:{PORT}")
        return
    run("tailscale serve", [TAILSCALE, "serve", "--bg", f"--set-path={SERVE_PATH}",
                            f"http://127.0.0.1:{PORT}"])


def tailnet_host() -> str:
    if not Path(TAILSCALE).exists():
        raise Failure(f"no tailscale CLI at {TAILSCALE}")
    status = subprocess.run([TAILSCALE, "status", "--json"], capture_output=True, text=True, check=False)
    if not (match := re.search(r'"Self":\s*\{.*?"DNSName":\s*"([^"]+)"', status.stdout, re.S)):
        raise Failure(f"tailscale status gave no DNS name: {status.stderr.strip()}")
    return match.group(1).rstrip(".")


# MARK: Checking

def check(base: str, build: Build) -> None:
    """
    From the tailnet's side: the manifest as XML, and the .ipa's full size over HTTPS.
    A first certificate can take a minute to issue, so the manifest gets a few tries.
    """
    for _ in range(6):
        kind = curl(["-o", "/dev/null", "-w", "%{content_type}", f"{base}/manifest.plist"])
        if kind:
            break
        time.sleep(10)
    if not kind.startswith("text/xml"):
        raise Failure(f"the manifest came back as {kind or 'nothing'}, not text/xml")
    print("check: manifest served as XML")
    name    = build.asset_name
    headers = curl(["-I", f"{base}/builds/{name}"])
    size    = re.search(r"(?im)^content-length:\s*(\d+)", headers)
    if not size or int(size.group(1)) != build.ipa.stat().st_size:
        raise Failure(f"the .ipa isn't downloadable whole over HTTPS ({headers.strip()[:200]})")
    print(f"check: .ipa downloadable over HTTPS ({int(size.group(1)) // 1_000_000} MB)")


def healthy() -> bool:
    return local(f"http://127.0.0.1:{PORT}/ota-health") == HEALTH


def local(url: str) -> str | None:
    try:
        with DIRECT.open(url, timeout=2) as response:
            return response.read(200).decode(errors="replace")
    except urllib.error.HTTPError as error:
        return f"HTTP {error.code}"
    except OSError:
        return None


def curl(args: list[str]) -> str:
    """
    System curl, for its keychain trust of the tailnet's Let's Encrypt certificate.
    """
    proc = subprocess.run(["curl", "-fsS", "--noproxy", "*", "--max-time", "60", *args],
                          capture_output=True, text=True, check=False)
    return proc.stdout if proc.returncode == 0 else ""


# MARK: Running

def run(label: str, command: list[str]) -> None:
    _ipa_build.run(label, command, WORKSPACE_ROOT)


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
