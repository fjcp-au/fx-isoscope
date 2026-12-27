"""
Tests for _ota_server: retiring the old LaunchAgent under fx-macroharness, with a fake launchctl on PATH, and the handler.
"""

import socket

from pathlib import Path
from types   import ModuleType

import pytest

from conftest import load

FAKE_LAUNCHCTL: str = """#!/bin/sh
echo "$*" >> "$LAUNCHCTL_LOG"
case "$1" in
  print)
    n=$(cat "$LAUNCHCTL_LOADED")
    if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$LAUNCHCTL_LOADED"; exit 0; fi
    exit 113;;
esac
exit 0
"""


class Launchctl:
    """
    The fake launchctl's record of calls, and how many more `print`s find the job loaded.
    """

    def __init__(self, folder: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.log    = folder / "calls"
        self.loaded = folder / "loaded"
        self.log.write_text("", encoding="utf-8")
        self.still_loaded_for(0)
        program = folder / "bin" / "launchctl"
        program.parent.mkdir()
        program.write_text(FAKE_LAUNCHCTL, encoding="utf-8")
        program.chmod(0o755)
        monkeypatch.setenv("PATH", f"{program.parent}:/usr/bin:/bin")
        monkeypatch.setenv("LAUNCHCTL_LOG", str(self.log))
        monkeypatch.setenv("LAUNCHCTL_LOADED", str(self.loaded))

    def still_loaded_for(self, prints: int) -> None:
        self.loaded.write_text(str(prints), encoding="utf-8")

    @property
    def calls(self) -> list[str]:
        return [line.split()[0] for line in self.log.read_text(encoding="utf-8").splitlines()]


class FakeServer:
    """
    Stands in for ThreadingHTTPServer: notes whether the old plist was still there at the bind.
    """
    bound: list[tuple[tuple[str, int], bool]] = []
    plist: Path

    def __init__(self, address: tuple[str, int], handler: object) -> None:
        FakeServer.bound.append((address, FakeServer.plist.exists()))

    def serve_forever(self) -> None:
        pass


@pytest.fixture
def server(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> ModuleType:
    module = load("_ota_server")
    monkeypatch.setattr(module, "LAUNCH_AGENTS", tmp_path / "LaunchAgents")
    monkeypatch.setattr(module, "BOOTOUT_WAIT", 1.0)
    monkeypatch.setattr(module, "ThreadingHTTPServer", FakeServer)
    monkeypatch.delenv("FX_MACROHARNESS_PROCESS", raising=False)
    FakeServer.bound = []
    FakeServer.plist = tmp_path / "LaunchAgents" / f"{module.LABEL}.plist"
    FakeServer.plist.parent.mkdir()
    return module


@pytest.fixture
def launchctl(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Launchctl:
    return Launchctl(tmp_path, monkeypatch)


def serve(server: ModuleType, monkeypatch: pytest.MonkeyPatch, directory: Path) -> int:
    monkeypatch.setattr("sys.argv", ["_ota_server.py", str(directory), "8791"])
    return server.main()


def test_under_the_harness_the_launch_agent_goes_before_the_bind(server, launchctl, monkeypatch, tmp_path, capsys):
    FakeServer.plist.write_bytes(b"plist")
    launchctl.still_loaded_for(2)
    monkeypatch.setenv("FX_MACROHARNESS_PROCESS", "install-page")
    assert serve(server, monkeypatch, tmp_path / "public") == 0
    assert launchctl.calls == ["bootout", "print", "print", "print"]
    assert FakeServer.bound == [(("127.0.0.1", 8791), False)]
    assert (tmp_path / "public").is_dir()
    assert "retired the LaunchAgent au.fjcp.fx-isoscope.ota" in capsys.readouterr().out


def test_without_the_harness_the_launch_agent_is_left_alone(server, launchctl, monkeypatch, tmp_path):
    FakeServer.plist.write_bytes(b"plist")
    assert serve(server, monkeypatch, tmp_path / "public") == 0
    assert launchctl.calls == []
    assert FakeServer.bound == [(("127.0.0.1", 8791), True)]


def test_with_no_launch_agent_nothing_is_booted_out(server, launchctl, monkeypatch, tmp_path):
    monkeypatch.setenv("FX_MACROHARNESS_PROCESS", "install-page")
    assert serve(server, monkeypatch, tmp_path / "public") == 0
    assert launchctl.calls == []
    assert FakeServer.bound == [(("127.0.0.1", 8791), False)]


def test_a_job_that_wont_go_is_waited_for_no_longer_than_the_limit(server, launchctl, monkeypatch, tmp_path):
    FakeServer.plist.write_bytes(b"plist")
    launchctl.still_loaded_for(10_000)
    monkeypatch.setattr(server, "BOOTOUT_WAIT", 0.5)
    monkeypatch.setenv("FX_MACROHARNESS_PROCESS", "install-page")
    assert serve(server, monkeypatch, tmp_path / "public") == 0
    assert 1 <= launchctl.calls.count("print") <= 5
    assert not FakeServer.plist.exists()


@pytest.fixture
def get(tmp_path: Path):
    """
    One request through the handler over a Unix socket pair (the sandbox refuses a TCP bind): the response's bytes.
    """
    module = load("_ota_server")
    (tmp_path / "manifest.plist").write_text("<plist/>", encoding="utf-8")

    def request(path: str) -> bytes:
        client, served = socket.socketpair()
        with client, served:
            client.sendall(f"GET {path} HTTP/1.0\r\n\r\n".encode())
            module.Handler(served, ("127.0.0.1", 0), None, directory=str(tmp_path))
            served.shutdown(socket.SHUT_WR)
            return b"".join(iter(lambda: client.recv(65536), b""))

    return request


def test_the_health_line_tells_this_server_apart(get):
    response = get("/ota-health?x=1")
    assert response.startswith(b"HTTP/1.0 200")
    assert response.endswith(b"\r\n\r\nfx-isoscope-ota\n")
    assert b"Cache-Control: no-store, must-revalidate" in response


def test_a_manifest_is_served_as_xml(get):
    response = get("/manifest.plist")
    assert b"Content-type: text/xml; charset=utf-8" in response
    assert b"Cache-Control: no-store, must-revalidate" in response


def test_a_folder_is_never_listed(get):
    assert get("/").startswith(b"HTTP/1.0 404")
