"""
FXIsoscope's .ipa: archived and exported in Release by release-ipa (in build-release), and found staged by publish-iphone and install-iphone, which never build.
"""

import os
import plistlib
import re
import shutil
import subprocess
import tomllib
import zipfile

from dataclasses import dataclass
from pathlib     import Path

BUNDLE_ID: str = "au.fjcp.fx-isoscope"
UDID:      str = r"\b[0-9A-F]{8}-[0-9A-F]{16}\b"
TAG:       str = r"v(\d+\.\d+\.\d+)"

# MICA's root first (a worktree's own), else this script's repo.
WORKSPACE_ROOT: Path = Path(os.environ.get("MICA_MICROSPACE_ROOT") or Path(__file__).resolve().parents[2])
STAGING:        Path = WORKSPACE_ROOT / "tmp" / "release"


class Failure(Exception): ...


def local_setting(key: str, env: str) -> str:
    """
    A private setting (the signing team, the home iPhone): from the environment, else from `.microspace/install.local.toml`, which git ignores; "" when neither has it.
    """
    if value := os.environ.get(env):
        return value
    file = WORKSPACE_ROOT / ".microspace" / "install.local.toml"
    return str(tomllib.loads(file.read_text(encoding="utf-8")).get(key, "")) if file.is_file() else ""


def signing_team() -> str:
    if not (team := local_setting("team", "FX_DEVELOPMENT_TEAM")):
        raise Failure("no signing team: set FX_DEVELOPMENT_TEAM, or team in .microspace/install.local.toml")
    return team


@dataclass(frozen=True)
class Build:
    ipa:     Path
    version: str
    number:  str
    icon:    bytes | None

    @property
    def asset_name(self) -> str:
        return f"FXIsoscope-{self.version}-{self.number}.ipa"


@dataclass(frozen=True)
class Builder:
    """
    Builds in `work` (the archive, the export and the log), from the project at `root`: release-ipa only.
    """
    root: Path
    work: Path

    @property
    def log(self) -> Path:
        return self.work / "xcodebuild.log"

    def export(self) -> Build:
        """
        Archive in Release, export a development-signed .ipa, and read its version.
        """
        archive = self.work / "FXIsoscope.xcarchive"
        export  = self.work / "export"
        self.work.mkdir(parents=True, exist_ok=True)
        self.log.write_text("", encoding="utf-8")
        self.run("make-project", ["scripts/make-project", "--no-open"])
        shutil.rmtree(archive, ignore_errors=True)
        self.xcodebuild("archive", ["-project", "FXIsoscope.xcodeproj", "-scheme", "FXIsoscope",
                                    "-configuration", "Release", "-destination", "generic/platform=iOS",
                                    "-archivePath", str(archive), "-allowProvisioningUpdates", "archive"])
        shutil.rmtree(export, ignore_errors=True)
        options = self.work / "ExportOptions.plist"
        options.write_bytes(plistlib.dumps({
            "method": "debugging", "teamID": signing_team(), "signingStyle": "automatic",
            "thinning": "<none>", "destination": "export", "stripSwiftSymbols": True,
        }))
        self.xcodebuild("export (debugging)", ["-exportArchive", "-archivePath", str(archive),
                                               "-exportPath", str(export),
                                               "-exportOptionsPlist", str(options),
                                               "-allowProvisioningUpdates"])
        if not (ipa := next(export.glob("*.ipa"), None)):
            raise Failure("the export produced no .ipa")
        return read_build(ipa)

    def xcodebuild(self, label: str, args: list[str]) -> None:
        proc   = subprocess.run(["xcodebuild", *args], cwd=self.root,
                                capture_output=True, text=True, errors="replace", check=False)
        output = proc.stdout + proc.stderr
        with self.log.open("a", encoding="utf-8") as log:
            log.write(f"\n==== {label}\n{output}")
        lines    = output.splitlines()
        findings = sorted({line for line in lines if re.search(r"(warning|error):", line)})
        print(f"{label}: exit {proc.returncode}")
        if findings:
            print("\n".join(findings))
        if proc.returncode != 0:
            print("\n".join(lines[-20:]))
            raise Failure(f"{label} failed; the full log is {self.log.relative_to(self.root)}")

    def run(self, label: str, command: list[str]) -> None:
        run(label, command, self.root)


def read_build(ipa: Path) -> Build:
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        info  = plistlib.loads(archive.read(next(
            n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n))))
        icons = sorted(n for n in names if re.fullmatch(r"Payload/[^/]+\.app/AppIcon[^/]*\.png", n))
        icon  = archive.read(icons[-1]) if icons else None
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise Failure(f"the .ipa is {info.get('CFBundleIdentifier')!r}, not {BUNDLE_ID}")
    build = Build(ipa, str(info["CFBundleShortVersionString"]), str(info["CFBundleVersion"]), icon)
    print(f"IPA: FXIsoscope {build.version} ({build.number}), {ipa.stat().st_size // 1_000_000} MB")
    return build


def staged_ipa(version: str | None = None, staging: Path | None = None) -> tuple[Path, Build]:
    """
    The IPA release-ipa staged in `staging` (default STAGING) for `version` (default: the newest v<version> tag's), never a build.
    """
    staging = staging or STAGING
    if version is None:
        tags    = subprocess.run(["git", "tag", "--sort=-v:refname"], cwd=WORKSPACE_ROOT,
                                 capture_output=True, text=True, check=False).stdout.split()
        version = next((m.group(1) for tag in tags if (m := re.fullmatch(TAG, tag))), None)
        if version is None:
            raise Failure("no v<version> tag to find the release's IPA by; name a version")
    ipas = sorted((staging / version).glob("*.ipa"))
    if not ipas:
        raise Failure(f"no staged release IPA for {version}; run release-ipa in build-release")
    if len(ipas) > 1:
        raise Failure(f"several staged IPAs for {version}: {', '.join(i.name for i in ipas)}")
    return ipas[0], read_build(ipas[0])


def provisioned_devices(ipa: Path) -> list[str]:
    """
    The UDIDs in the .ipa's embedded profile: the only devices that will install it.
    """
    with zipfile.ZipFile(ipa) as archive:
        found = [n for n in archive.namelist()
                 if re.fullmatch(r"Payload/[^/]+\.app/embedded\.mobileprovision", n)]
        if not found:
            raise Failure("the .ipa has no embedded provisioning profile")
        blob = archive.read(found[0])
    decoded = subprocess.run(["security", "cms", "-D"], input=blob, capture_output=True, check=False)
    return list(plistlib.loads(decoded.stdout).get("ProvisionedDevices", []))


def known_devices() -> dict[str, str]:
    """
    The devices devicectl has seen, UDID to name (connected or not).
    """
    listing = subprocess.run(["xcrun", "devicectl", "list", "devices"],
                             capture_output=True, text=True, check=False).stdout
    return {udid: line.split("   ")[0].strip()
            for line in listing.splitlines() for udid in re.findall(UDID, line)}


def run(label: str, command: list[str], root: Path) -> None:
    proc = subprocess.run(command, cwd=root, capture_output=True, text=True,
                          errors="replace", check=False)
    print(f"{label}: exit {proc.returncode}")
    if output := (proc.stdout + proc.stderr).strip():
        print(output)
    if proc.returncode != 0:
        raise Failure(f"{label} failed")
