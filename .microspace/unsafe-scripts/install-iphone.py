#!/usr/bin/env -S uv run --script
# ---
# description: install the release's FXIsoscope .ipa (staged by release-ipa in build-release) on the owner's home iPhone (named in `.microspace/install.local.toml`), with devicectl. never builds, and refuses when no .ipa is staged for the version, or when the phone is not in the .ipa's profile (register it by one Run from Xcode by hand, then run release-ipa again). an unsafe script, so it runs only when called with unsandboxed true, with the owner's approval each time; run it only when asked. it installs to the home iPhone alone, checked by UDID, and refuses any other device (a work iPhone, anyone else's device, any other). unzips the .ipa to a temporary folder, installs its .app, then asks the phone what it has.
# args:
#   - name: device
#     arg-type: string
#     description: "the phone's name or UDID as `xcrun devicectl list devices` shows it (default: the home iPhone); anything that isn't the home iPhone is refused."
#   - name: launch
#     arg-type: string
#     description: "`yes` to launch the app after installing (the phone must be unlocked); omit to leave it."
#   - name: version
#     arg-type: string
#     description: "the release's version, whose staged .ipa is installed (default: the newest v-tag's)."
# timeout:     1800
# stdout:      the phone it chose, the .ipa's version and build, the install receipt, then the version the phone reports; exit 1 on any failure or refusal
# ---

"""
Install the release's staged FXIsoscope .ipa on the home iPhone and verify.
"""

import argparse
import re
import subprocess
import sys
import tempfile

from pathlib import Path

type UDID = str

HERE: Path = Path(__file__).resolve().parent

# One home for finding the staged IPA: the reported scripts' helper, appended so the stdlib wins.
sys.path.append(str(HERE.parent / "reported-scripts"))

from _ipa_build import BUNDLE_ID, UDID as UDID_PATTERN, WORKSPACE_ROOT, Failure, local_setting, provisioned_devices, staged_ipa  # noqa: E402

# The home iPhone is private: `home_iphone_udid` and `home_iphone_name` in .microspace/install.local.toml, or the environment.
HOME_IPHONE:    UDID = local_setting("home_iphone_udid", "FX_HOME_IPHONE_UDID")
HOME_NAME:      str  = local_setting("home_iphone_name", "FX_HOME_IPHONE_NAME")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", default="")
    parser.add_argument("--launch", default="")
    parser.add_argument("--version", default="")
    args   = parser.parse_args()
    if not HOME_IPHONE:
        print("refused: no home iPhone is set: home_iphone_udid and home_iphone_name in .microspace/install.local.toml")
        return 1
    device = allowed_udid(args.device)
    if (refusal := refusal_for(device, args.device)) is not None:
        print(refusal)
        return 1
    print(f"device: {HOME_NAME} ({device})")

    try:
        ipa, build = staged_ipa(args.version or None)
        if device not in provisioned_devices(ipa):
            raise Failure(f"{HOME_NAME} isn't in the .ipa's profile: register it by one Run from Xcode by hand, "
                          "then run release-ipa again")
    except Failure as failure:
        print(f"ERROR: {failure}")
        return 1

    with tempfile.TemporaryDirectory() as folder:
        if (code := run("unzip", ["ditto", "-x", "-k", str(ipa), folder])) != 0:
            return code
        if (code := run("install", ["xcrun", "devicectl", "device", "install", "app",
                                    "--device", device, str(Path(folder) / "Payload" / "FXIsoscope.app")])) != 0:
            return code
    if (code := run("verify", ["xcrun", "devicectl", "device", "info", "apps",
                               "--device", device, "--bundle-id", BUNDLE_ID])) != 0:
        return code
    if args.launch.lower() in ("yes", "true", "1"):
        return run("launch", ["xcrun", "devicectl", "device", "process", "launch",
                              "--device", device, BUNDLE_ID])
    return 0


def allowed_udid(device: str) -> UDID:
    """
    The UDID the device argument names: the home iPhone's when it is empty or the home iPhone's name, else the UDID given, else the one devicectl lists under that name ("" when none).
    """
    match device.strip():
        case "":                                                 return HOME_IPHONE
        case named if named == HOME_NAME:                        return HOME_IPHONE
        case named if re.fullmatch(r"[0-9A-Fa-f-]{20,}", named): return named.upper()
        case named:                                              return udid_named(named)


def refusal_for(device: UDID, asked: str) -> str | None:
    """
    None for the home iPhone; for any other device, why it is refused.
    """
    if device == HOME_IPHONE:
        return None
    return (f"refused: {asked!r} isn't the home iPhone ({HOME_NAME}, {HOME_IPHONE}), the only device this script "
            "installs to; never the work iPhone or any other device.")


def udid_named(name: str) -> UDID:
    return next((match.group(0) for line in devices().splitlines()
                 if line.startswith(name) and (match := re.search(UDID_PATTERN, line))), "")


def devices() -> str:
    return subprocess.run(["xcrun", "devicectl", "list", "devices"], capture_output=True, text=True).stdout


def run(label: str, command: list[str]) -> int:
    proc = subprocess.run(command, cwd=WORKSPACE_ROOT, capture_output=True, text=True, errors="replace")
    print(f"{label}: exit {proc.returncode}")
    print((proc.stdout + proc.stderr).strip())
    return proc.returncode


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
