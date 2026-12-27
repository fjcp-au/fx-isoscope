"""
Tests for _ipa_build: the archive and export shared by publish-iphone and release-ipa.
"""

import plistlib
import subprocess

from dataclasses import dataclass, field
from pathlib     import Path

import pytest

from conftest import make_ipa

DEVICES = """Name               Hostname                    Identifier                           State        Model
----------------   -------------------------   ----------------------------------   ----------   ---------
home-iphone   home-iphone.local      00008150-0001AAAA0001BBBB            available    iPhone 17 Pro
Guest's iPad      guest-ipad.local          00008120-0002AAAA0002BBBB            unavailable  iPad Air
"""


@dataclass
class FakeRun:
    """
    Stands in for subprocess.run: records each command and answers by its program.
    """
    failing:  set[str]       = field(default_factory=set)
    no_ipa:   bool           = False
    version:  str            = "1.13.0"
    devices:  list[str]      = field(default_factory=lambda: ["00008150-0001AAAA0001BBBB"])
    commands: list[list[str]] = field(default_factory=list)
    labels:   list[str]       = field(default_factory=list)

    def __call__(self, command: list[str], **kwargs: object) -> subprocess.CompletedProcess:
        self.commands.append(command)
        label = self.label(command)
        self.labels.append(label)
        code  = 1 if label in self.failing else 0
        out   = ""
        match label:
            case "export-debugging" if not code and not self.no_ipa:
                make_ipa(Path(command[command.index("-exportPath") + 1]) / "FXIsoscope.ipa",
                         version=self.version)
            case "security":
                return subprocess.CompletedProcess(command, 0, plistlib.dumps(
                    {"ProvisionedDevices": self.devices}), b"")
            case "devicectl":
                out = DEVICES
            case "archive":
                out = "x.swift:1: warning: something\nnoise"
            case "make-project":
                out = "generated FXIsoscope.xcodeproj"
        return subprocess.CompletedProcess(command, code, out, "")

    @staticmethod
    def label(command: list[str]) -> str:
        match command:
            case ["xcodebuild", "-exportArchive", *rest]:
                options = plistlib.loads(Path(rest[rest.index("-exportOptionsPlist") + 1]).read_bytes())
                return f"export-{options['method']}"
            case ["xcodebuild", *_]:        return "archive"
            case ["security", *_]:          return "security"
            case ["xcrun", "devicectl", *_]: return "devicectl"
            case ["scripts/make-project", *_]: return "make-project"
            case _:                          return command[0]


@pytest.fixture
def fake(monkeypatch: pytest.MonkeyPatch) -> FakeRun:
    fake = FakeRun()
    monkeypatch.setattr(subprocess, "run", fake)
    return fake


def test_export_archives_then_exports_with_debugging(ipa_build, fake, tmp_path, capsys):
    build = ipa_build.Builder(tmp_path, tmp_path / "work").export()
    assert (build.version, build.number, build.icon) == ("1.13.0", "27", b"png")
    assert build.asset_name == "FXIsoscope-1.13.0-27.ipa"
    assert fake.labels == ["make-project", "archive", "export-debugging"]
    out = capsys.readouterr().out
    assert "make-project: exit 0\ngenerated FXIsoscope.xcodeproj" in out
    assert "x.swift:1: warning: something" in out
    assert "IPA: FXIsoscope 1.13.0 (27)" in out
    assert "==== archive" in (tmp_path / "work" / "xcodebuild.log").read_text(encoding="utf-8")


def test_a_failing_export_stops_the_build(ipa_build, fake, tmp_path, capsys):
    fake.failing = {"export-debugging"}
    with pytest.raises(ipa_build.Failure, match="export \\(debugging\\) failed; the full log is work/xcodebuild.log"):
        ipa_build.Builder(tmp_path, tmp_path / "work").export()
    assert fake.labels[-1] == "export-debugging"


def test_export_fails_without_an_ipa(ipa_build, fake, tmp_path):
    fake.no_ipa = True
    with pytest.raises(ipa_build.Failure, match="no .ipa"):
        ipa_build.Builder(tmp_path, tmp_path / "work").export()


def test_a_failing_step_stops_the_build(ipa_build, fake, tmp_path, capsys):
    fake.failing = {"make-project"}
    with pytest.raises(ipa_build.Failure, match="make-project failed"):
        ipa_build.Builder(tmp_path, tmp_path / "work").export()
    assert "make-project: exit 1" in capsys.readouterr().out


def test_read_build_refuses_another_bundle(ipa_build, tmp_path):
    with pytest.raises(ipa_build.Failure, match="not au.fjcp.fx-isoscope"):
        ipa_build.read_build(make_ipa(tmp_path / "a.ipa", bundle="com.example"))


def test_read_build_without_an_icon(ipa_build, tmp_path):
    assert ipa_build.read_build(make_ipa(tmp_path / "a.ipa", icon=False)).icon is None


def test_provisioned_devices(ipa_build, fake, tmp_path):
    assert ipa_build.provisioned_devices(make_ipa(tmp_path / "a.ipa")) == ["00008150-0001AAAA0001BBBB"]


def test_provisioned_devices_needs_a_profile(ipa_build, tmp_path):
    with pytest.raises(ipa_build.Failure, match="no embedded provisioning profile"):
        ipa_build.provisioned_devices(make_ipa(tmp_path / "a.ipa", profile=False))


def tags_fake(monkeypatch: pytest.MonkeyPatch, tags: str) -> None:
    monkeypatch.setattr(subprocess, "run", lambda command, **_: subprocess.CompletedProcess(command, 0, tags, ""))


def test_staged_ipa_defaults_to_the_newest_tags_version(ipa_build, monkeypatch, tmp_path):
    tags_fake(monkeypatch, "v1.14.0\nv1.13.0\nnotes\n")
    make_ipa(tmp_path / "tmp" / "release" / "1.14.0" / "FXIsoscope-1.14.0-28.ipa", version="1.14.0", number="28")
    make_ipa(tmp_path / "tmp" / "release" / "1.13.0" / "FXIsoscope-1.13.0-27.ipa")
    ipa, build = ipa_build.staged_ipa(staging=tmp_path / "tmp" / "release")
    assert (ipa.name, build.version, build.number) == ("FXIsoscope-1.14.0-28.ipa", "1.14.0", "28")


def test_staged_ipa_by_version(ipa_build, tmp_path):
    make_ipa(tmp_path / "tmp" / "release" / "1.13.0" / "FXIsoscope-1.13.0-27.ipa")
    assert ipa_build.staged_ipa("1.13.0", tmp_path / "tmp" / "release")[1].version == "1.13.0"


def test_staged_ipa_refuses_when_the_newest_tag_has_none(ipa_build, monkeypatch, tmp_path):
    tags_fake(monkeypatch, "v1.14.0\nv1.13.0\n")
    make_ipa(tmp_path / "tmp" / "release" / "1.13.0" / "FXIsoscope-1.13.0-27.ipa")
    with pytest.raises(ipa_build.Failure, match="no staged release IPA for 1.14.0; run release-ipa in build-release"):
        ipa_build.staged_ipa(staging=tmp_path / "tmp" / "release")


def test_staged_ipa_refuses_two_ipas(ipa_build, tmp_path):
    for name in ("a.ipa", "b.ipa"):
        make_ipa(tmp_path / "tmp" / "release" / "1.13.0" / name)
    with pytest.raises(ipa_build.Failure, match="several staged IPAs for 1.13.0"):
        ipa_build.staged_ipa("1.13.0", tmp_path / "tmp" / "release")


def test_staged_ipa_without_any_tag_needs_a_version(ipa_build, monkeypatch, tmp_path):
    tags_fake(monkeypatch, "")
    with pytest.raises(ipa_build.Failure, match="no v<version> tag"):
        ipa_build.staged_ipa(staging=tmp_path)


def local_file(monkeypatch, ipa_build, tmp_path, text):
    (tmp_path / ".microspace").mkdir()
    (tmp_path / ".microspace" / "install.local.toml").write_text(text, encoding="utf-8")
    monkeypatch.setattr(ipa_build, "WORKSPACE_ROOT", tmp_path)


def test_a_setting_comes_from_the_environment_first(ipa_build, monkeypatch, tmp_path):
    local_file(monkeypatch, ipa_build, tmp_path, 'team = "FROMFILE"\n')
    assert ipa_build.local_setting("team", "FX_DEVELOPMENT_TEAM") == "TEAM123456"


def test_a_setting_falls_back_to_the_local_file(ipa_build, monkeypatch, tmp_path):
    monkeypatch.delenv("FX_DEVELOPMENT_TEAM")
    local_file(monkeypatch, ipa_build, tmp_path, 'team = "FROMFILE"\n')
    assert ipa_build.signing_team() == "FROMFILE"


def test_no_team_anywhere_is_a_failure(ipa_build, monkeypatch, tmp_path):
    monkeypatch.delenv("FX_DEVELOPMENT_TEAM")
    monkeypatch.setattr(ipa_build, "WORKSPACE_ROOT", tmp_path)
    assert ipa_build.local_setting("team", "FX_DEVELOPMENT_TEAM") == ""
    with pytest.raises(ipa_build.Failure, match="no signing team"):
        ipa_build.signing_team()


def test_known_devices_by_udid(ipa_build, fake):
    assert ipa_build.known_devices() == {"00008150-0001AAAA0001BBBB": "home-iphone",
                                         "00008120-0002AAAA0002BBBB": "Guest's iPad"}
