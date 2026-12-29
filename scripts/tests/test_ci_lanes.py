"""
Tests for scripts/ci-lanes.py: the lanes of the one GitHub run cover every UI test class exactly once.
"""

import importlib.util
import json
import re
from pathlib import Path

import pytest

ROOT   = Path(__file__).resolve().parents[2]
SPEC   = importlib.util.spec_from_file_location("ci_lanes", ROOT / "scripts" / "ci-lanes.py")
LANES  = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(LANES)
CONFIG = json.loads((ROOT / ".github" / "ci-lanes.json").read_text(encoding="utf-8"))
HELPER = "DemoUITestCase"
IPAD   = "IPadLayoutUITests"


def ui_test_classes() -> set[str]:
    found = set()
    for path in (ROOT / "FXIsoscopeUITests").glob("*.swift"):
        found |= set(re.findall(r"^(?:final )?class (\w+UITests?)\b", path.read_text(encoding="utf-8"), re.M))
    return found - {HELPER, *CONFIG["by_hand"]["classes"]}


def plan(suite: str = "all", filter: str = "") -> LANES.Plan:
    return LANES.Plan.from_inputs(suite, filter, CONFIG)


class TestCoverage:
    def test_every_ui_class_is_in_exactly_one_lane(self) -> None:
        listed = [name for entry in CONFIG["lanes"] for name in entry.get("classes", [])]
        assert sorted(listed) == sorted(set(listed)), "a class is in two lanes"
        assert set(listed) == ui_test_classes()

    def test_at_most_five_lanes(self) -> None:
        assert len(CONFIG["lanes"]) <= 5

    def test_the_unit_tests_are_in_one_lane_and_the_ipad_is_in_none(self) -> None:
        assert sum(bool(entry.get("unit")) for entry in CONFIG["lanes"]) == 1
        assert not any(entry.get("ipad") for entry in CONFIG["lanes"])

    def test_the_by_hand_classes_are_in_no_lane_and_say_how_to_run_them(self) -> None:
        listed = {name for entry in CONFIG["lanes"] for name in entry.get("classes", [])}
        assert listed.isdisjoint(CONFIG["by_hand"]["classes"])
        assert {"StreamLoadUITests", "OpenBackRoundsUITests", IPAD} <= set(CONFIG["by_hand"]["classes"])
        assert "only" in CONFIG["by_hand"]["how"]


class TestPlan:
    def test_all_builds_both_targets_and_has_a_lane_each(self) -> None:
        result = plan()
        assert result.build_only == "FXIsoscopeTests,FXIsoscopeUITests"
        assert [lane["name"] for lane in result.lanes] + [result.tail["name"]] == [entry["name"] for entry in CONFIG["lanes"]]

    def test_a_ui_lane_boots_the_iphone_and_runs_its_classes_in_one_call(self) -> None:
        lane = plan().lanes[0]
        assert lane["boot"] == "ui-1"
        assert json.loads(lane["parts"]) == [{"only": "FXIsoscopeUITests/WindowListUITests,FXIsoscopeUITests/ShownCardUITests,"
                                                      "FXIsoscopeUITests/RowIconsUITests,FXIsoscopeUITests/OneLevelUITests"}]

    def test_the_tail_lane_runs_the_unit_tests_alone_and_is_not_in_the_matrix(self) -> None:
        lane = plan().tail
        assert lane not in plan().lanes
        assert lane["boot"] == "unit"
        assert json.loads(lane["parts"]) == [{"suite": "unit"}]

    @pytest.mark.parametrize("suite, build", [("unit", "FXIsoscopeTests"), ("ui-1", "FXIsoscopeUITests"),
                                              ("ui-2", "FXIsoscopeUITests"), ("ipad", "FXIsoscopeUITests")])
    def test_one_suite_is_one_lane(self, suite: str, build: str) -> None:
        result = plan(suite)
        assert result.build_only == build
        assert len(result.lanes) == 1 and json.loads(result.lanes[0]["parts"]) == [{"suite": suite}]

    def test_a_filter_is_one_lane_building_only_its_target(self) -> None:
        result = plan("all", "FXIsoscopeTests/ThermalLogTests")
        assert result.build_only == "FXIsoscopeTests/ThermalLogTests"
        assert result.lanes == [{"name": "filter", "boot": "unit", "parts": '[{"only": "FXIsoscopeTests/ThermalLogTests"}]'}]

    def test_a_filter_of_bare_class_names_split_at_bars_gets_the_ui_target(self) -> None:
        result = plan("all", "AgentUITests|StatesUITests")
        assert result.build_only == "FXIsoscopeUITests/AgentUITests,FXIsoscopeUITests/StatesUITests"
        assert result.lanes[0]["boot"] == "ui-1"

    def test_a_class_and_test_name_gets_the_ui_target_and_a_whole_name_is_kept(self) -> None:
        result = plan("all", "WindowListUITests/testX,FXIsoscopeUITests/AgentUITests/testY,FXIsoscopeTests/Z")
        assert result.build_only == ("FXIsoscopeUITests/WindowListUITests/testX,"
                                     "FXIsoscopeUITests/AgentUITests/testY,FXIsoscopeTests/Z")

    def test_an_ipad_filter_boots_the_ipad(self) -> None:
        assert plan("all", IPAD).lanes[0]["boot"] == "ipad"
        assert plan("all", f"FXIsoscopeUITests/{IPAD}").lanes[0]["boot"] == "ipad"

    def test_a_single_ipad_test_boots_the_ipad(self) -> None:
        assert plan("all", f"FXIsoscopeUITests/{IPAD}/testX").lanes[0]["boot"] == "ipad"

    def test_the_ipad_class_name_is_the_one_xcode_test_uses(self) -> None:
        source = (ROOT / ".microspace" / "reported-scripts" / "xcode-test.py").read_text(encoding="utf-8")
        assert f'"{IPAD}"' in source and LANES.IPAD_CLASS == IPAD

    def test_a_ui_filter_boots_the_iphone(self) -> None:
        assert plan("all", "FXIsoscopeUITests/AgentUITests").lanes[0]["boot"] == "ui-1"

    def test_an_unknown_suite_is_refused(self) -> None:
        with pytest.raises(SystemExit):
            plan("everything")

    def test_only_the_all_plan_has_a_tail(self) -> None:
        assert plan("unit").tail is None and plan("all", "AgentUITests").tail is None

    def test_the_outputs_are_three_lines(self) -> None:
        lines = plan("unit").to_outputs().splitlines()
        assert lines[0].startswith("matrix={") and lines[1] == "tail=" and lines[2] == "build_only=FXIsoscopeTests"
        assert plan().to_outputs().splitlines()[1].startswith('tail={"name"')

    def test_main_prints_the_outputs(self, capsys: pytest.CaptureFixture[str]) -> None:
        assert LANES.main(["unit"]) == 0
        assert "build_only=FXIsoscopeTests" in capsys.readouterr().out
        assert LANES.main(["all", "FXIsoscopeTests/A"]) == 0
