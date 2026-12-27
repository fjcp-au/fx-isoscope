"""
Tests for the install-iphone unsafe script (.microspace/unsafe-scripts/install-iphone.py, or INSTALL_IPHONE_SCRIPT): it installs to the home iPhone alone.
"""

import importlib.util
import os
import subprocess
import sys

from dataclasses import dataclass

from pathlib import Path
from types   import ModuleType, SimpleNamespace

import pytest

SCRIPT: Path = Path(os.environ.get("INSTALL_IPHONE_SCRIPT")
                    or Path(__file__).resolve().parents[2] / ".microspace" / "unsafe-scripts" / "install-iphone.py")

HOME: str = "00008150-0001AAAA0001BBBB"
WORK: str = "00008140-000A0B0C0D0E0F10"  # a stand-in: the work iPhone's real UDID isn't recorded here
IPAD: str = "00008120-0002AAAA0002BBBB"  # Guest's iPad, in the profile too

LISTING: str = f"""\
Name                 Hostname                    Identifier                             State                Model
------------------   -------------------------   ------------------------------------   ------------------   -----
home-iphone     home-iphone.local      {HOME}              available (paired)   iPhone 17 Pro
work-iphone    work-iphone.local     {WORK}              available (paired)   iPhone 16e
Guest’s iPad        Guest-iPad.local          {IPAD}              available (paired)   iPad (A16)
spare-iphone         spare-iphone.local          00008110-000A1B2C3D4E5F60              available (paired)   iPhone 15
"""


@pytest.fixture
def script(monkeypatch: pytest.MonkeyPatch) -> ModuleType:
    spec   = importlib.util.spec_from_file_location("install_iphone", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    monkeypatch.setattr(module, "HOME_IPHONE", HOME)
    monkeypatch.setattr(module, "HOME_NAME", "home-iphone")
    monkeypatch.setattr(module, "devices", lambda: LISTING)
    return module


@pytest.fixture
def failing() -> set[str]:
    """
    The first words of the commands that should fail (e.g. "xcodebuild").
    """
    return set()


@pytest.fixture
def commands(script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, failing: set[str]) -> list[list[str]]:
    ran: list[list[str]] = []

    def fake_run(command: list[str], **_: object) -> subprocess.CompletedProcess[str]:
        ran.append(command)
        code = 65 if command[0] in failing else 0
        return subprocess.CompletedProcess(command, code, "error: it failed" if code else "", "")

    monkeypatch.setattr(script.subprocess, "run", fake_run)
    monkeypatch.setattr(script, "WORKSPACE_ROOT", tmp_path)
    return ran


@dataclass
class Staged:
    profile: list[str]
    asked:   list[str | None]


@pytest.fixture
def staged(script: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Staged:
    """
    A staged release .ipa that the home iPhone's profile covers.
    """
    state = Staged(profile=[HOME], asked=[])

    def staged_ipa(version: str | None = None) -> tuple[Path, object]:
        state.asked.append(version)
        return tmp_path / "x.ipa", SimpleNamespace(asset_name="FXIsoscope-1.13.0-27.ipa")

    monkeypatch.setattr(script, "staged_ipa", staged_ipa)
    monkeypatch.setattr(script, "provisioned_devices", lambda ipa: state.profile)
    return state


class TestTheDevice:
    def test_no_device_means_the_home_iphone(self, script: ModuleType) -> None:
        assert script.allowed_udid("") == HOME

    def test_the_home_iphones_name_means_its_udid(self, script: ModuleType) -> None:
        assert script.allowed_udid("home-iphone") == HOME

    def test_a_udid_is_taken_as_given_in_upper_case(self, script: ModuleType) -> None:
        assert script.allowed_udid(HOME.lower()) == HOME

    def test_another_name_is_looked_up(self, script: ModuleType) -> None:
        assert script.allowed_udid("work-iphone") == WORK

    def test_an_unknown_name_has_no_udid(self, script: ModuleType) -> None:
        assert script.allowed_udid("nobody") == ""


class TestTheRefusal:
    def test_the_home_iphone_is_allowed(self, script: ModuleType) -> None:
        assert script.refusal_for(HOME, "") is None

    @pytest.mark.parametrize("asked", [WORK, WORK.lower(), "work-iphone", IPAD, "Guest’s iPad",
                                       "spare-iphone", "00008110-000A1B2C3D4E5F60", "nobody"])
    def test_any_other_device_is_refused_by_name_or_udid(self, script: ModuleType, asked: str) -> None:
        refusal = script.refusal_for(script.allowed_udid(asked), asked)
        assert refusal is not None and "isn't the home iPhone" in refusal


class TestMain:
    def test_no_home_iphone_set_runs_nothing(self, script: ModuleType, commands: list[list[str]],
                                            monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
        monkeypatch.setattr(script, "HOME_IPHONE", "")
        monkeypatch.setattr(sys, "argv", ["install-iphone"])
        assert script.main() == 1
        assert commands == []
        assert "no home iPhone is set" in capsys.readouterr().out

    @pytest.mark.parametrize("asked", [WORK, "work-iphone", IPAD, "spare-iphone", "nobody"])
    def test_a_refused_device_runs_nothing(self, script: ModuleType, commands: list[list[str]],
                                           monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
                                           asked: str) -> None:
        monkeypatch.setattr(sys, "argv", ["install-iphone", "--device", asked])
        assert script.main() == 1
        assert commands == []
        assert "refused" in capsys.readouterr().out

    def test_the_home_iphone_installs_the_unzipped_app_by_udid(self, script: ModuleType, commands: list[list[str]],
                                                               staged: Staged,
                                                               monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(sys, "argv", ["install-iphone"])
        assert script.main() == 0
        assert commands[0][:3] == ["ditto", "-x", "-k"]
        assert commands[1][:5] == ["xcrun", "devicectl", "device", "install", "app"]
        assert commands[1][-1].endswith("/Payload/FXIsoscope.app")
        assert commands[1][-1].startswith(commands[0][-1])
        assert all(command[command.index("--device") + 1] == HOME for command in commands[1:])
        assert len(commands) == 3
        assert staged.asked == [None]

    def test_the_version_argument_names_the_ipa(self, script: ModuleType, commands: list[list[str]],
                                                staged: Staged, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(sys, "argv", ["install-iphone", "--version", "1.2.3"])
        assert script.main() == 0
        assert staged.asked == ["1.2.3"]

    def test_no_staged_ipa_refuses_and_runs_nothing(self, script: ModuleType, commands: list[list[str]],
                                                    monkeypatch: pytest.MonkeyPatch,
                                                    capsys: pytest.CaptureFixture[str]) -> None:
        def none_staged(version: str | None = None) -> None:
            raise script.Failure("no staged release IPA for 1.13.0; run release-ipa in build-release")

        monkeypatch.setattr(script, "staged_ipa", none_staged)
        monkeypatch.setattr(sys, "argv", ["install-iphone"])
        assert script.main() == 1
        assert commands == []
        assert "run release-ipa" in capsys.readouterr().out

    def test_a_phone_outside_the_profile_refuses(self, script: ModuleType, commands: list[list[str]], staged: Staged,
                                                 monkeypatch: pytest.MonkeyPatch,
                                                 capsys: pytest.CaptureFixture[str]) -> None:
        staged.profile = [WORK]
        monkeypatch.setattr(sys, "argv", ["install-iphone"])
        assert script.main() == 1
        assert commands == []
        assert "isn't in the .ipa's profile" in capsys.readouterr().out

    def test_it_never_builds(self, script: ModuleType, commands: list[list[str]], staged: Staged,
                             monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(sys, "argv", ["install-iphone", "--launch", "yes"])
        assert script.main() == 0
        assert not any("xcodebuild" in command or "make-project" in " ".join(command) for command in commands)

    def test_the_script_finds_the_helper_by_its_own_path(self, monkeypatch: pytest.MonkeyPatch) -> None:
        helper_dir = str(SCRIPT.resolve().parent.parent / "reported-scripts")
        monkeypatch.setattr(sys, "path", [p for p in sys.path if p != helper_dir])
        monkeypatch.delitem(sys.modules, "_ipa_build", raising=False)
        spec   = importlib.util.spec_from_file_location("install_iphone_fresh", SCRIPT)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        assert module.staged_ipa.__module__ == "_ipa_build"
        assert helper_dir in sys.path

    def test_launch_yes_launches_on_the_home_iphone(self, script: ModuleType, commands: list[list[str]],
                                                    staged: Staged, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(sys, "argv", ["install-iphone", "--device", "home-iphone", "--launch", "yes"])
        assert script.main() == 0
        assert commands[-1][:5] == ["xcrun", "devicectl", "device", "process", "launch"]
        assert HOME in commands[-1]

    def test_a_failed_unzip_stops_there(self, script: ModuleType, commands: list[list[str]], staged: Staged,
                                        monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
                                        failing: set[str]) -> None:
        failing.add("ditto")
        monkeypatch.setattr(sys, "argv", ["install-iphone"])
        assert script.main() == 65
        assert len(commands) == 1
        assert "error: it failed" in capsys.readouterr().out

    def test_a_failed_install_stops_before_the_check(self, script: ModuleType, commands: list[list[str]],
                                                     staged: Staged, monkeypatch: pytest.MonkeyPatch,
                                                     failing: set[str]) -> None:
        failing.add("xcrun")
        monkeypatch.setattr(sys, "argv", ["install-iphone"])
        assert script.main() == 65
        assert len(commands) == 2
