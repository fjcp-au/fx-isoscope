"""
Every curated script's front matter must parse as YAML: a plain (unquoted) value may not hold ': ' or end in ':' (152930).
"""

from pathlib import Path

import pytest

SCRIPTS: list[Path] = sorted(p for p in (Path(__file__).resolve().parents[2] / ".microspace").glob("*-scripts/*.py")
                             if not p.name.startswith("_"))


def front_matter(path: Path) -> list[str]:
    """
    The lines between the first two `# ---` markers, with the `# ` prefix removed.
    """
    lines: list[str] = []
    inside: bool     = False
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.strip() == "# ---":
            if inside:
                break
            inside = True
        elif inside:
            lines.append(line[2:] if line.startswith("# ") else line.lstrip("#"))
    return lines


def plain_value_problems(lines: list[str]) -> list[str]:
    """
    The lines whose plain (unquoted) value would break YAML.
    """
    problems: list[str] = []
    for line in lines:
        text             = line.strip().removeprefix("- ")
        key, sep, value  = text.partition(":")
        value            = value.strip()
        if not sep or not key.strip() or not value or value[0] in "\"'[{|>":
            continue
        if ": " in value or value.endswith(":"):
            problems.append(line.strip()[:80])
    return problems


def test_scripts_found() -> None:
    assert SCRIPTS


@pytest.mark.parametrize("path", SCRIPTS, ids=lambda p: p.name)
def test_front_matter_is_valid(path: Path) -> None:
    lines = front_matter(path)
    assert any(line.startswith("description:") for line in lines), f"{path.name}: no front matter description"
    assert not plain_value_problems(lines), f"{path.name}: unquoted value breaks YAML"


def test_detects_colon_at_top_level() -> None:
    assert plain_value_problems(["description: never builds: it refuses"])


def test_detects_colon_in_nested_value() -> None:
    assert plain_value_problems(["args:", "  - name: x", "    description: a: b"])


def test_detects_trailing_colon() -> None:
    assert plain_value_problems(["description: see below:"])


def test_accepts_quoted_value() -> None:
    assert not plain_value_problems(['description: "a: b"'])


def test_missing_front_matter_is_empty(tmp_path: Path) -> None:
    script = tmp_path / "x.py"
    script.write_text("print(1)\n", encoding="utf-8")
    assert front_matter(script) == []
