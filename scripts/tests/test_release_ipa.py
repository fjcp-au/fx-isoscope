"""
Tests for release-ipa: build and stage the .ipa for the tag at HEAD.
"""

import subprocess

from pathlib import Path

import pytest

from conftest      import load
from test_ipa_build import FakeRun


@pytest.fixture
def release(monkeypatch: pytest.MonkeyPatch, tmp_path: Path):
    module = load("release-ipa")
    monkeypatch.setattr(module, "WORKSPACE_ROOT", tmp_path)
    monkeypatch.setattr(module, "WORK",           tmp_path / "build" / "release")
    monkeypatch.setattr(module, "STAGING",        tmp_path / "tmp" / "ipa")
    return module


@pytest.fixture
def fake(monkeypatch: pytest.MonkeyPatch) -> FakeRun:
    fake = GitFakeRun()
    monkeypatch.setattr(subprocess, "run", fake)
    return fake


class GitFakeRun(FakeRun):
    status: str = ""
    tags:   str = "v1.13.0\nnot-a-version\n"
    git_fails: bool = False

    def __call__(self, command, **kwargs):
        match command:
            case ["git", "status", *_]:
                return subprocess.CompletedProcess(command, 0, self.status, "")
            case ["git", "tag", *_]:
                return subprocess.CompletedProcess(command, int(self.git_fails), self.tags, "not a repo")
        return super().__call__(command, **kwargs)


def test_stages_the_ipa_for_the_tag(release, fake, tmp_path, capsys):
    stale = tmp_path / "tmp" / "ipa" / "1.13.0" / "old.ipa"
    stale.parent.mkdir(parents=True)
    stale.write_bytes(b"old")
    assert release.main() == 0
    staged = tmp_path / "tmp" / "ipa" / "1.13.0"
    assert [p.name for p in staged.iterdir()] == ["FXIsoscope-1.13.0-27.ipa"]
    out = capsys.readouterr().out
    assert "tag: v1.13.0" in out
    assert "profile covers: home-iphone" in out
    assert "next: publish-iphone" in out
    assert "tmp/ipa/1.13.0/FXIsoscope-1.13.0-27.ipa" in out
    assert f"serve it: fx-agents-install --serve-iphone {tmp_path}/tmp/ipa/1.13.0/FXIsoscope-1.13.0-27.ipa" in out
    assert "publish-release" not in out
    assert not (tmp_path / "tmp" / "release").exists()


def test_names_unknown_devices_by_udid(release, fake, capsys):
    fake.devices = ["00008140-0003AAAA0003BBBB"]
    assert release.main() == 0
    assert "profile covers: 00008140-0003AAAA0003BBBB" in capsys.readouterr().out


def test_says_when_the_profile_has_no_devices(release, fake, capsys):
    fake.devices = []
    assert release.main() == 0
    assert "profile covers: no devices" in capsys.readouterr().out


def test_refuses_changed_tracked_files(release, fake, capsys):
    fake.status = " M project.yml\n"
    assert release.main() == 1
    assert "commit them first:\n M project.yml" in capsys.readouterr().err
    assert not any(c[0] == "xcodebuild" for c in fake.commands)


def test_refuses_an_untagged_head(release, fake, capsys):
    fake.tags = "something-else\n"
    assert release.main() == 1
    assert "HEAD has no v<version> tag" in capsys.readouterr().err


def test_refuses_several_version_tags(release, fake, capsys):
    fake.tags = "v1.13.0\nv1.13.1\n"
    assert release.main() == 1
    assert "several version tags: 1.13.0, 1.13.1" in capsys.readouterr().err


def test_refuses_a_build_of_another_version(release, fake, tmp_path, capsys):
    fake.version = "1.12.0"
    assert release.main() == 1
    assert "the .ipa is version 1.12.0, but HEAD is tagged v1.13.0" in capsys.readouterr().err
    assert not (tmp_path / "tmp" / "ipa").exists()


def test_a_failing_git_is_reported(release, fake, capsys):
    fake.git_fails = True
    assert release.main() == 1
    assert "git tag failed: not a repo" in capsys.readouterr().err
