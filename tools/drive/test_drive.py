import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import drive


class DriverTests(unittest.TestCase):
    def test_roles_and_inherited_disabled(self):
        rows = drive.controls([
            dict(depth=0, kind="vstack", disabled=True, visible=True, path="@0"),
            dict(depth=1, kind="button", tappable=True, visible=True, path="@0.0"),
            dict(depth=2, kind="text", text='Save\n"test"', visible=True, path="@0.0.0"),
        ])
        button = drive.resolve(rows, dict(role="button", text='Save\n"test"'))
        self.assertTrue(button["disabled"])
        output = list(drive.summary(rows))
        self.assertEqual(len(output), 1)
        self.assertNotIn("frame", output[0])
        self.assertEqual(len(drive.describe(output[0]).splitlines()), 1)
        self.assertNotIn("actions", output[0])
        malicious = dict(output[0], role="button\nOther", text="one\u2028two")
        self.assertEqual(len(drive.describe(malicious).splitlines()), 1)

    def test_ambiguous_target(self):
        row = dict(id="save", visible=True, path="@0")
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            drive.resolve([row, row], "save")
        with self.assertRaisesRegex(ValueError, "outside"):
            drive.resolve([dict(row, visible=False, offscreen=True)], "save")

    @unittest.skipIf(os.name == "nt", "runs a shell script")
    def test_check_passes_the_report_and_the_exit_status(self):
        with tempfile.TemporaryDirectory() as folder:
            desktop, screen = Path(folder, "desktop"), Path(folder, "a.loom")
            desktop.write_text('#!/bin/sh\nwhile [ "$1" != --json ]; do echo "$1" >&2; shift; done\necho \'{"findings":[]}\' > "$2"\nexit 1\n')
            desktop.chmod(0o755)
            screen.write_text('Text("a")')
            command = [sys.executable, str(Path(drive.__file__)), str(screen), "--check", "--case", "busy", "--size", "300x200", "--json"]
            environment = dict(os.environ, LOOM_DESKTOP=str(desktop))
            result = subprocess.run(command, env=environment, capture_output=True, text=True)
            self.assertEqual((result.returncode, json.loads(result.stdout)), (1, {"findings": []}))
            for word in ("--check", "busy", "300x200"):
                self.assertIn(word, result.stderr.split())
            refused = subprocess.run([*command, "--night"], env=environment, capture_output=True, text=True)
            self.assertEqual(refused.returncode, 2)

    def test_insets_of_stacked_rows(self):
        rows = [dict(depth=0, path="@0", kind="vstack")]
        for i, inset in enumerate([25, 14, 14]):
            rows.append(dict(id=str(i), depth=1, kind="zstack", frame=[0, 40*i, 400, 40], visible=True))
            rows.append(dict(depth=2, kind="text", text="Title", frame=[inset, 40*i, 90, 20], visible=True))
        self.assertIn("11 pt left", next(drive.row_insets(rows))["detail"])
        rows[2]["frame"][0] = 14
        self.assertFalse(list(drive.row_insets(rows)))

    def test_optional_geometry(self):
        row = dict(id="save", path="@0", kind="button", depth=0, text="Go", frame=[1, 2, 3, 4], visible=True)
        self.assertEqual(next(drive.summary(drive.controls([row]), True))["frame"], row["frame"])

    def test_unique_visible_id_keeps_compact_output(self):
        rows = drive.controls([
            dict(depth=0, kind="vstack", visible=True, path="@0"),
            dict(depth=1, kind="button", id="@0.0", path="@0.0", text="Only", visible=True),
            dict(depth=1, kind="button", id="@0.0", path="@0.1", text="Hidden", visible=False),
        ])
        output = list(drive.summary(rows))
        self.assertEqual(output, [dict(id="@0.0", role="button", enabled=True, text="Only", actions=["press"])])
        self.assertEqual(drive.describe(output[0]), '"@0.0" button "Only" enabled press')
        self.assertEqual(drive.resolve(rows, output[0]["id"])["path"], "@0.0")

    def test_paths_count_all_visible_matches(self):
        rows = drive.controls([
            dict(depth=0, kind="vstack", visible=True, path="@0"),
            dict(depth=1, kind="button", id="save", path="@0.0", text="Save", visible=True),
            dict(depth=2, kind="text", path="@0.0.0", text="Save", visible=True),
            dict(depth=1, kind="button", id="save", path="@0.1", text="Save", visible=True),
            dict(depth=1, kind="button", id="@0.0", path="@0.2", text="Other", visible=True),
            dict(depth=1, kind="button", id="@0.0.0", path="@0.3", text="More", visible=True),
        ])
        output = list(drive.summary(rows))
        self.assertEqual([r["id"] for r in output], ["save", "save", "@0.0", "@0.0.0"])
        self.assertNotIn("path", output[0])
        for item, path in zip(output[1:], ("@0.1", "@0.2", "@0.3")):
            self.assertEqual(item.get("path"), path)
            self.assertIs(drive.resolve(rows, item["path"]), next(r for r in rows if r["path"] == path))
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            drive.resolve(rows, "@0.0")
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            drive.resolve(rows, "@0.0.0")

    def test_cli_reports_paths_that_can_be_pressed(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "fixture.loom"
            file.write_text('''
import json
import sys

rows = [dict(depth=0, kind="vstack", path="@0", visible=True, frame=[0, 0, 300, 200])]
for i, (element_id, title, visible) in enumerate((
    ("save", "Save", True), ("save", "Save", True),
    ("other", "Other", True), ("other", "Other", False),
)):
    rows.append(dict(depth=1, kind="button", id=element_id, path=f"@0.{i}", text=title,
                     tappable=True, visible=visible, frame=[0, 30*i, 100, 25]))
for line in sys.stdin:
    request = json.loads(line)
    events = []
    if "action" in request:
        assert request["action"] == "tap"
        target = request["target"]
        if target not in ("@0.0", "@0.1", "@0.2"):
            raise ValueError(target)
        i = int(target[-1])
        events = [("first", "second", "other")[i]]
        rows[i+1]["text"] += "!"
    print(json.dumps(dict(rows=rows, missing=[], findings=[], changed=[],
                          events=events, calls=[], sample={}, frames=[])), flush=True)
''', encoding="utf-8")
            def run(*args):
                return subprocess.run([sys.executable, "-B", drive.__file__, str(file), *args],
                                      env={**os.environ, "LOOM_DESKTOP": sys.executable},
                                      capture_output=True, encoding="utf-8", timeout=10)
            initial = run("--json")
            self.assertEqual(initial.returncode, 0, initial.stderr)
            output = json.loads(initial.stdout)["elements"]
            self.assertEqual(output, [
                dict(id="save", role="button", enabled=True, path="@0.0", text="Save", actions=["press"]),
                dict(id="save", role="button", enabled=True, path="@0.1", text="Save", actions=["press"]),
                dict(id="other", role="button", enabled=True, text="Other", actions=["press"]),
            ])
            plain = run()
            self.assertEqual(plain.returncode, 0, plain.stderr)
            self.assertEqual(plain.stdout.splitlines(), [
                '"save" button "Save" enabled press path="@0.0"',
                '"save" button "Save" enabled press path="@0.1"',
                '"other" button "Other" enabled press',
            ])
            for selector in ("save", dict(role="button", text="Save")):
                rejected = run("--steps", json.dumps([dict(press=selector)]))
                self.assertEqual(rejected.returncode, 2)
                self.assertIn("ambiguous", rejected.stderr)
            steps = [dict(press=output[0]["path"]), dict(press=output[1]["path"]), dict(press="other")]
            pressed = run("--json", "--steps", json.dumps(steps))
            self.assertEqual(pressed.returncode, 0, pressed.stderr)
            actions = json.loads(pressed.stdout)["steps"]
            self.assertEqual([step["effects"] for step in actions],
                             [[dict(events=["first"])], [dict(events=["second"])], [dict(events=["other"])]])
            self.assertEqual([step["shown"][0].get("path") for step in actions], ["@0.0", "@0.1", None])
            self.assertEqual([step["shown"][0]["text"] for step in actions], ["Save!", "Save!", "Other!"])
            self.assertEqual([step["removed"] for step in actions], [[], [], []])
            plain_steps = run("--steps", json.dumps(steps))
            self.assertEqual(plain_steps.returncode, 0, plain_steps.stderr)
            self.assertIn('+ "save" button "Save!" enabled press path="@0.0"', plain_steps.stdout)
            self.assertIn('+ "save" button "Save!" enabled press path="@0.1"', plain_steps.stdout)


class DesktopTests(unittest.TestCase):
    def run_page(self, source, *steps, error=None, state=None):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "test.loom"
            file.write_text(source, encoding="utf-8")
            result = subprocess.run([sys.executable, "-B", drive.__file__, str(file), "--json", "--steps", json.dumps(steps),
                                     "--state", json.dumps(state or {})], capture_output=True, encoding="utf-8", timeout=100)
        if error:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(error, result.stderr)
        else:
            self.assertEqual(result.returncode, 0, result.stderr)
            return json.loads(result.stdout)

    def test_mock(self):
        report = self.run_page('''
state name = ""
state selected = 0
state flag = false
VStack {
    TextField("Name", text: $name).id("name")
    Segments(titles: ["One", "Two"], binding: $selected).id("tabs")
    Toggle(isOn: $flag).id("flag")
    Button("Save") { emit("saved", name) }.id("save")
}
''', {"type": ["name", "A"]}, {"choose": ["tabs", 1]}, {"toggle": "flag"},
            {"press": {"role": "button", "text": "Save"}}, {"waitFor": "name"})
        self.assertEqual(len(report["steps"]), 5)
        for step, slot in zip(report["steps"], ("name", "selected", "flag")):
            self.assertIn({"changed": [slot]}, step["effects"])
        self.assertIn({"events": ["saved"]}, report["steps"][3]["effects"])

    def test_rejection(self):
        page = 'Button("Go") { emit("go") }.id("go").disabled(true)'
        self.run_page(page, {"press": "go"}, error="disabled")
        self.run_page(page, state={"absent": 3}, error="unknown scenario state slot absent")
        self.run_page('ZStack { Button("Under") { emit("bad") }.id("under")\nButton("Above") { emit("ok") }.id("over") }',
                      {"press": "under"}, error="covered")

    def test_wait_and_scroll_both_ways(self):
        page = r'''state ticks = 0
ScrollView {
    VStack {
        if ticks == 1 { Text("Ready").id("ready") }
        for it in [1,2,3,4,5,6,7,8,9,10] key it {
            Button("Row \(it)") { emit("select", it) }.frame(height: 100).id("item-\(it)")
        }
    }
}.id("list").grow().onAppear { after(0.15) { ticks = 1 } }
'''
        self.run_page(page, {"press": "item-10"}, error="outside")
        report = self.run_page(page, {"waitFor": "ready"}, {"scrollTo": "item-10"}, {"press": "item-10"},
                               {"scrollTo": "item-1"}, {"press": "item-1"})
        self.assertIn({"changed": ["ticks"]}, report["steps"][0]["effects"])
        for index in (2, 4):
            self.assertIn({"events": ["select"]}, report["steps"][index]["effects"])

    def test_reorder(self):
        report = self.run_page(r'''
state items = [1, 2, 3]
ScrollView {
    List {
        for it in items key it {
            Text("Row \(it)").frame(height: 30).fillWidth().id("row-\(it)")
        }.onMove { emit("moved", from, to) }
    }
}.id("list").grow()
''', {"drag": ["row-1", "row-2"]})
        self.assertIn({"events": ["moved"]}, report["steps"][0]["effects"])


if __name__ == "__main__":
    unittest.main()
