"""
Load the microspace's curated reported scripts for testing: from .microspace/reported-scripts/, or REPORTED_SCRIPTS_DIR.
"""

import importlib
import importlib.util
import os
import plistlib
import sys
import zipfile

from pathlib import Path
from types   import ModuleType

import pytest

REPO:        Path = Path(__file__).resolve().parents[2]
SCRIPTS_DIR: Path = Path(os.environ.get("REPORTED_SCRIPTS_DIR") or REPO / ".microspace" / "reported-scripts").resolve()

sys.path.append(str(SCRIPTS_DIR))


def load(name: str) -> ModuleType:
    """
    A script by its tool name, imported fresh, as MICA runs it (its directory on sys.path).
    """
    spec   = importlib.util.spec_from_file_location(name.replace("-", "_"), SCRIPTS_DIR / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_ipa(path: Path, version: str = "1.13.0", number: str = "27",
             bundle: str = "au.fjcp.fx-isoscope", icon: bool = True, profile: bool = True) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/FXIsoscope.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": bundle, "CFBundleShortVersionString": version, "CFBundleVersion": number}))
        if icon:
            archive.writestr("Payload/FXIsoscope.app/AppIcon60x60@2x.png", b"png")
        if profile:
            archive.writestr("Payload/FXIsoscope.app/embedded.mobileprovision", b"signed profile")
    return path


@pytest.fixture(autouse=True)
def private_settings(monkeypatch: pytest.MonkeyPatch) -> None:
    """
    The signing team and the home iPhone are private: a test sets its own, never the machine's.
    """
    monkeypatch.setenv("FX_DEVELOPMENT_TEAM", "TEAM123456")
    monkeypatch.delenv("FX_HOME_IPHONE_UDID", raising=False)
    monkeypatch.delenv("FX_HOME_IPHONE_NAME", raising=False)


@pytest.fixture
def ipa_build() -> ModuleType:
    return importlib.import_module("_ipa_build")
