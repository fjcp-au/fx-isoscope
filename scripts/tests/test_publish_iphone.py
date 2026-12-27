"""
Tests for publish-iphone: the profile check, the shared steps, and the check that FXMacroscope's server answers.
"""

import subprocess
import sys

from types import SimpleNamespace

import pytest

import _ipa_build

from conftest       import load, make_ipa
from test_ipa_build import FakeRun


@pytest.fixture
def publish():
    return load("publish-iphone")


@pytest.fixture
def fake(monkeypatch: pytest.MonkeyPatch) -> FakeRun:
    fake = FakeRun()
    monkeypatch.setattr(subprocess, "run", fake)
    return fake


def test_it_refuses_without_a_staged_ipa_and_never_builds(publish, fake, monkeypatch, tmp_path, capsys):
    monkeypatch.setattr(publish, "tailnet_host", lambda: "mac.tailnet.ts.net")
    monkeypatch.setattr(_ipa_build, "STAGING", tmp_path / "tmp" / "release")
    monkeypatch.setattr(sys, "argv", ["publish-iphone", "--version", "1.13.0"])
    assert publish.main() == 1
    assert "no staged release IPA for 1.13.0; run release-ipa" in capsys.readouterr().err
    assert not any("xcodebuild" in command for command in fake.commands)


def test_it_publishes_the_staged_ipa(publish, fake, monkeypatch, tmp_path):
    make_ipa(tmp_path / "tmp" / "release" / "1.13.0" / "FXIsoscope-1.13.0-27.ipa")
    monkeypatch.setattr(_ipa_build, "STAGING", tmp_path / "tmp" / "release")
    monkeypatch.setattr(publish, "PUBLIC", tmp_path / "public")
    monkeypatch.setattr(publish, "tailnet_host", lambda: "mac.tailnet.ts.net")
    monkeypatch.setattr(publish, "ensure_serve", lambda: None)
    monkeypatch.setattr(publish, "ensure_server", lambda: None)
    monkeypatch.setattr(publish, "check", lambda base, build: None)
    monkeypatch.setattr(sys, "argv", ["publish-iphone", "--version", "1.13.0"])
    assert publish.main() == 0
    assert (tmp_path / "public" / "builds" / "FXIsoscope-1.13.0-27.ipa").exists()
    assert not any("xcodebuild" in command for command in fake.commands)


def test_the_profile_covers_a_known_device(publish, fake, tmp_path, capsys):
    fake.devices = ["00008120-0002AAAA0002BBBB", "00008140-0003AAAA0003BBBB"]
    publish.check_profile(make_ipa(tmp_path / "a.ipa"))
    assert "profile covers: Guest's iPad" in capsys.readouterr().out


def test_the_profile_must_cover_a_known_device(publish, fake, tmp_path):
    fake.devices = ["00008140-0003AAAA0003BBBB"]
    with pytest.raises(publish.Failure, match="no device this Mac knows is in the profile \\(1 devices\\)"):
        publish.check_profile(make_ipa(tmp_path / "a.ipa"))


def test_run_is_the_shared_one(publish, fake, monkeypatch, tmp_path):
    monkeypatch.setattr(publish, "WORKSPACE_ROOT", tmp_path)
    fake.failing = {"tailscale"}
    with pytest.raises(publish.Failure, match="tailscale serve failed"):
        publish.run("tailscale serve", ["tailscale", "serve"])


def test_a_running_server_is_left_as_it_is(publish, fake, monkeypatch, capsys):
    monkeypatch.setattr(publish, "local", lambda url: publish.HEALTH)
    publish.ensure_server()
    assert "server: running on 127.0.0.1:8791" in capsys.readouterr().out
    assert fake.commands == []


def test_a_missing_server_says_to_open_fxmacroscope(publish, fake, monkeypatch):
    monkeypatch.setattr(publish, "local", lambda url: None)
    with pytest.raises(publish.Failure, match="isn't running on 127.0.0.1:8791: open FXMacroscope"):
        publish.ensure_server()
    assert fake.commands == []


def test_a_port_taken_by_something_else_is_said(publish, fake, monkeypatch):
    monkeypatch.setattr(publish, "local", lambda url: "HTTP 404")
    with pytest.raises(publish.Failure, match="port 8791 is taken by something else \\(HTTP 404\\)"):
        publish.ensure_server()


def test_the_files_are_published_before_the_server_is_checked(publish, fake, monkeypatch, tmp_path):
    steps: list[str] = []
    monkeypatch.setattr(publish, "tailnet_host", lambda: "mac.tailnet.ts.net")
    build = SimpleNamespace(ipa=tmp_path / "a.ipa", asset_name="FXIsoscope-1.13.0-27.ipa")
    monkeypatch.setattr(publish, "staged_ipa", lambda version=None: (build.ipa, build))
    monkeypatch.setattr(sys, "argv", ["publish-iphone"])
    monkeypatch.setattr(publish, "check_profile", lambda ipa: None)
    monkeypatch.setattr(publish, "publish", lambda build, base: steps.append("publish"))
    monkeypatch.setattr(publish, "local", lambda url: steps.append("server"))
    assert publish.main() == 1
    assert steps[0] == "publish"
    assert "server" in steps
