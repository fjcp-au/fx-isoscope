#!/usr/bin/env -S uv run --script
# ---
# description: "build FXIsoscope's release .ipa for the tag at HEAD and stage it locally: archives in Release and exports the development-signed .ipa (as publish-iphone does, but needing no Tailscale and serving nothing), checks its version is the tag's, says which devices its profile covers, and stages it alone as tmp/ipa/<version>/FXIsoscope-<version>-<build>.ipa (that directory is emptied first). refuses unless HEAD is tagged v<version> and the tracked files are clean. host operation (xcodebuild, signing), local only: the .ipa's profile lists private device ids, so it stays on this laptop (never a GitHub release); tmp/ipa is outside tmp/release, where a release step would look."
# args: []
# timeout:     1800
# stdout:      the tag, the build steps and any warning lines, the devices the profile covers, then the staged asset and the install command to use; exit 1 on any failure
# ---

"""
Build FXIsoscope's .ipa for the tag at HEAD and stage it on this laptop only.
"""

import re
import shutil
import subprocess
import sys

from pathlib import Path

from _ipa_build import STAGING, TAG, WORKSPACE_ROOT, Build, Builder, Failure, known_devices, provisioned_devices

WORK: Path = WORKSPACE_ROOT / "build" / "release"


def main() -> int:
    try:
        version = tagged_version()
        print(f"tag: v{version}")
        build = Builder(WORKSPACE_ROOT, WORK).export()
        if build.version != version:
            raise Failure(f"the .ipa is version {build.version}, but HEAD is tagged v{version}")
        report_profile(build)
        staged = stage(build)
    except Failure as failure:
        print(f"ERROR: {failure}", file=sys.stderr)
        return 1
    print(f"\nstaged: {staged.relative_to(WORKSPACE_ROOT)}")
    print("next: publish-iphone, then (on the user's word) install-iphone; the .ipa stays local")
    print(f"serve it: fx-agents-install --serve-iphone {staged}")
    return 0


def tagged_version() -> str:
    """
    The version of the one v<version> tag at HEAD, with the tracked files clean, so the build is the tag's.
    """
    dirty = git(["status", "--porcelain", "--untracked-files=no"])
    if dirty.strip():
        raise Failure(f"the tracked files have changes; commit them first:\n{dirty.rstrip()}")
    versions = [match.group(1) for tag in git(["tag", "--points-at", "HEAD"]).split()
                if (match := re.fullmatch(TAG, tag))]
    match versions:
        case [version]: return version
        case []:        raise Failure("HEAD has no v<version> tag; tag the release first")
        case _:         raise Failure(f"HEAD has several version tags: {', '.join(versions)}")


def report_profile(build: Build) -> None:
    """
    Only the profile's devices will install the .ipa; a phone missing here needs registering, then a new build.
    """
    allowed = provisioned_devices(build.ipa)
    known   = known_devices()
    names   = [known.get(udid, udid) for udid in allowed]
    print(f"profile covers: {', '.join(names) if names else 'no devices'}")


def stage(build: Build) -> Path:
    directory = STAGING / build.version
    shutil.rmtree(directory, ignore_errors=True)
    directory.mkdir(parents=True)
    target = directory / build.asset_name
    shutil.copyfile(build.ipa, target)
    return target


def git(args: list[str]) -> str:
    proc = subprocess.run(["git", *args], cwd=WORKSPACE_ROOT, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise Failure(f"git {args[0]} failed: {proc.stderr.strip()}")
    return proc.stdout


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
