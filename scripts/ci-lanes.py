"""
Plan one ci.yml run: which lanes of tests it runs and which targets its one build makes.
Prints `matrix=` and `build_only=` lines for $GITHUB_OUTPUT. Standard library only.
"""

import json
import re
import sys
from dataclasses import dataclass
from pathlib     import Path
from typing      import Self

LANES_FILE:  Path = Path(__file__).resolve().parent.parent / ".github" / "ci-lanes.json"
SINGLE:      dict[str, str] = {"unit": "unit", "ui-1": "ui-1", "ui-2": "ui-2", "ipad": "ipad"}


@dataclass(frozen=True)
class Plan:
    build_only: str
    lanes:      list[dict[str, str]]

    @classmethod
    def from_inputs(cls, suite: str, filter: str, config: dict) -> Self:
        unit, ui = config["unit_target"], config["ui_target"]
        if filter:
            names = [name if "/" in name else f"{ui}/{name}" for name in re.split(r"[|,]", filter) if name]
            only  = ",".join(names)
            boot  = unit if all(name.split("/")[0] == unit for name in names) else "ui-1"
            return cls(only, [lane("filter", boot, [{"only": only}])])
        if suite in SINGLE:
            only = unit if suite == "unit" else ui
            return cls(only, [lane(suite, suite, [{"suite": suite}])])
        if suite != "all":
            raise SystemExit(f"error: no suite {suite!r}: all, unit, ui-1, ui-2 or ipad")
        return cls(f"{unit},{ui}", [lane_of(entry, unit, ui) for entry in config["lanes"]])

    def to_outputs(self) -> str:
        return f"matrix={json.dumps({'include': self.lanes})}\nbuild_only={self.build_only}\n"


def lane(name: str, boot: str, parts: list[dict[str, str]]) -> dict[str, str]:
    return {"name": name, "boot": boot, "parts": json.dumps(parts)}


def lane_of(entry: dict, unit: str, ui: str) -> dict[str, str]:
    parts = []
    if entry.get("classes"):
        parts.append({"only": ",".join(f"{ui}/{name}" for name in entry["classes"])})
    if entry.get("unit"):
        parts.append({"suite": "unit"})
    if entry.get("ipad"):
        parts.append({"suite": "ipad"})
    boot = "unit" if entry.get("unit") else "ipad" if entry.get("ipad") and not entry.get("classes") else "ui-1"
    return lane(entry["name"], boot, parts)


def main(argv: list[str]) -> int:
    suite, filter = argv[0], (argv[1] if len(argv) > 1 else "")
    sys.stdout.write(Plan.from_inputs(suite, filter, json.loads(LANES_FILE.read_text(encoding="utf-8"))).to_outputs())
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
