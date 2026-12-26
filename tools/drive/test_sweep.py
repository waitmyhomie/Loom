import argparse
import json
import os
import subprocess
import sys
from pathlib import Path
import tempfile
import unittest
import sweep


class SweepTests(unittest.TestCase):
    def test_selection(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            for name in ("first.loom", "second.loom", "first.mock.loom", "first.test.loom"):
                (root / name).touch()
            args = argparse.Namespace(list=None, changed=None)
            self.assertEqual([n for n, _ in sweep.documents(root, None, args)], ["first.loom", "second.loom"])
            args.list = "second.loom"
            self.assertEqual(sweep.documents(root, None, args), [("second.loom", root / "second.loom")])
            args.list = "../outside.loom"
            with self.assertRaises(ValueError):
                sweep.documents(root, None, args)

    def test_changed_telegram_theme_selects_all_host_screens(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            for name in ("first", "second"):
                file = root / f"packages/{name}/Sources/{name}/Loom/{name}.loom"
                file.parent.mkdir(parents=True)
                file.write_text('Text("Title").foreground(.accent)', encoding="utf-8")
            theme = root / "tools/loom/theme/themes.json"
            theme.parent.mkdir(parents=True)
            original = '{"Current":{"colors":{"accent":"#2481ccff"}}}'
            theme.write_text(original, encoding="utf-8")
            unrelated = theme.with_name("notes.json")
            unrelated.write_text("{}", encoding="utf-8")

            def git(*args):
                subprocess.run(["git", "-C", root, *args], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

            git("init", "-q")
            git("config", "user.name", "Survey Fixture")
            git("config", "user.email", "fixture@example.invalid")
            git("config", "commit.gpgsign", "false")
            git("config", "core.autocrlf", "false")
            git("add", ".")
            git("commit", "-qm", "fixture")
            args = argparse.Namespace(list=None, changed="HEAD")

            def selected(host):
                return [name for name, _ in sweep.documents(root, host, args)]

            self.assertEqual(selected(True), [])
            theme.write_text(original.replace("#2481ccff", "#ff5511ff"), encoding="utf-8")
            self.assertEqual(selected(None), [])
            self.assertEqual(selected(True), ["first", "second"])
            theme.unlink()
            self.assertEqual(selected(True), ["first", "second"])
            theme.write_text(original, encoding="utf-8")
            unrelated.write_text('{"note":"changed"}', encoding="utf-8")
            self.assertEqual(selected(True), [])

    def test_loading_and_error(self):
        mock = {"state": {"nested": {"loading": False, "error": ""}}}
        loading = sweep.setup_for("loading", mock, [])[0]
        self.assertTrue(loading["state"]["nested"]["loading"])
        self.assertFalse(mock["state"]["nested"]["loading"])
        self.assertEqual(sweep.setup_for("error", mock, [])[0]["state"]["nested"]["error"], "Unavailable")
        self.assertEqual(sweep.setup_for("empty", mock, ["empty"])[1], ["--scenario", "empty"])
        self.assertEqual(sweep.setup_for("empty", mock, [])[1], ["--data", "none"])
        with self.assertRaises(ValueError):
            sweep.setup_for("loading", {}, [])

    def prepare_git(self, root):
        def git(*args):
            return subprocess.check_output(["git", "-C", str(root), *args], encoding="utf-8", timeout=20)
        git("init", "-q")
        git("config", "diff.renames", "true")
        git("add", ".")
        git("-c", "user.name=Test", "-c", "user.email=test@example.com",
            "commit", "--no-gpg-sign", "-qm", "base")
        return git

    def test_moving_a_fixture_checks_both_screens_and_importers(self):
        for suffix, source in ((".mock.json", '{"state":{"mode":1}}'),
                               (".mock.loom", 'scenario "default" { state mode = 1 }'),
                               (".test.loom", 'test "simple" { expect(true) }')):
            with self.subTest(suffix=suffix), tempfile.TemporaryDirectory() as folder:
                root = Path(folder).resolve()
                screens = root / "packages/Example/Sources/Example/Loom"
                screens.mkdir(parents=True)
                for name in ("before.loom", "after.loom", "unrelated.loom"):
                    (screens / name).write_text('Text("Hello")', encoding="utf-8")
                (screens / "uses-before.loom").write_text('import old from "before.loom"\nText("Before")', encoding="utf-8")
                (screens / "uses-after.loom").write_text('import new from "after.loom"\nText("After")', encoding="utf-8")
                (screens / "before").with_suffix(suffix).write_text(source, encoding="utf-8")
                git = self.prepare_git(root)
                args = argparse.Namespace(list=None, changed="HEAD")
                self.assertEqual(sweep.documents(root, True, args), [])
                before = (screens / "before").with_suffix(suffix).relative_to(root)
                after = (screens / "after").with_suffix(suffix).relative_to(root)
                git("mv", before.as_posix(), after.as_posix())
                self.assertTrue(git("diff", "--name-status", "HEAD", "--").startswith("R100"))
                selected = sweep.documents(root, True, args)
                expected = ["after", "before", "uses-after", "uses-before"]
                self.assertEqual([name for name, _ in selected], expected)
                self.assertEqual([name for name, _ in sweep.documents(root, None, args)],
                                 [(screens / (name + ".loom")).relative_to(root).as_posix() for name in expected])

    def test_renamed_screen_keeps_its_old_importer_in_changed_selection(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            (root / "old.loom").write_text('Text("Hello")', encoding="utf-8")
            (root / "importer.loom").write_text('import old from "old.loom"\nText("Use")', encoding="utf-8")
            (root / "unrelated.loom").write_text('Text("Other")', encoding="utf-8")
            git = self.prepare_git(root)
            git("mv", "old.loom", "new.loom")
            args = argparse.Namespace(list=None, changed="HEAD")
            self.assertEqual([name for name, _ in sweep.documents(root, None, args)],
                             ["importer.loom", "new.loom"])

    def test_changed_cli_visits_both_screens_after_fixture_move(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder) / "project"
            root.mkdir()
            visits = Path(folder) / "visited.txt"
            fixture = '''
import json
import os
from pathlib import Path
import sys

with open(os.environ["SURVEY_VISITS"], "a", encoding="utf-8") as output:
    output.write(Path(__file__).name + "\\n")
for line in sys.stdin:
    json.loads(line)
    print(json.dumps(dict(rows=[], missing=[], findings=[], changed=[], events=[], calls=[], sample={}, frames=[])),
          flush=True)
'''
            for name in ("before.loom", "after.loom", "unrelated.loom"):
                (root / name).write_text(fixture, encoding="utf-8")
            (root / "before.mock.json").write_text('{"state":{"mode":1}}', encoding="utf-8")
            git = self.prepare_git(root)
            git("mv", "before.mock.json", "after.mock.json")
            def run(*selection):
                visits.write_text("", encoding="utf-8")
                command = [sys.executable, "-B", str(Path(__file__).with_name("drive.py").resolve()),
                           *selection, "--cases", "default", "--open-only", "--json", "--jobs", "1"]
                result = subprocess.run(command, cwd=root, capture_output=True, encoding="utf-8", timeout=20,
                                        env={**os.environ, "LOOM_DESKTOP": sys.executable, "SURVEY_VISITS": str(visits)})
                self.assertEqual(result.returncode, 0, result.stderr)
                report = json.loads(result.stdout)
                screens = visits.read_text(encoding="utf-8").splitlines()
                self.assertEqual(report["screens"], len(screens))
                self.assertEqual(report["cases"], len(screens))
                self.assertEqual(report["findings"], 0)
                return screens
            self.assertEqual(run("--all"), ["after.loom", "before.loom", "unrelated.loom"])
            self.assertEqual(run("--list", "before.loom,after.loom"), ["before.loom", "after.loom"])
            self.assertEqual(run("--changed", "HEAD"), ["after.loom", "before.loom"])
    def test_survey_exercises_each_repeated_visible_id(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            file = root / "fixture.loom"
            file.write_text("""
import json
from pathlib import Path
import sys

rows = [dict(depth=0, kind="vstack", path="@0", visible=True, frame=[0, 0, 300, 400])]
for i, (element_id, kind, visible, disabled) in enumerate((
    ("save", "button", True, False), ("save", "button", True, False),
    ("only", "button", True, False), ("only", "button", False, False),
    ("shared", "button", True, True), ("shared", "button", True, False),
    ("input", "textField", True, False), ("input", "textField", True, False),
    ("", "button", True, False),
)):
    row = dict(depth=1, kind=kind, path=f"@0.{i}", text=kind, visible=visible,
               disabled=disabled, tappable=kind == "button", frame=[0, 30*i, 100, 25])
    if element_id:
        row["id"] = element_id
    rows.append(row)
for line in sys.stdin:
    request = json.loads(line)
    action = request.get("action")
    if action in ("tap", "type"):
        with Path(__file__).with_suffix(".actions").open("a", encoding="utf-8") as log:
            print(json.dumps(request), file=log)
    frames = [dict(visible={}, content=0)] * request.get("value", 0) if action == "sample" else []
    print(json.dumps(dict(rows=rows, missing=[], findings=[], changed=[], events=[], calls=[],
                          sample={}, frames=frames)), flush=True)
""", encoding="utf-8")
            command = [sys.executable, "-B", str(Path(__file__).with_name("drive.py").resolve()),
                       "--all", "--cases", "default,night", "--json", "--duration", "100", "--jobs", "1"]
            result = subprocess.run(command, cwd=root, env={**os.environ, "LOOM_DESKTOP": sys.executable},
                                    capture_output=True, encoding="utf-8", timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = [json.loads(line) for line in result.stdout.splitlines()]
            summary = report.pop()
            self.assertEqual(report, [])
            self.assertEqual((summary["screens"], summary["cases"], summary["actions"]), (1, 2, 7))
            hits = [json.loads(line) for line in file.with_suffix(".actions").read_text(encoding="utf-8").splitlines()]
            self.assertEqual(hits, [
                dict(action="tap", target="@0.0"), dict(action="tap", target="@0.1"),
                dict(action="tap", target="@0.2"), dict(action="tap", target="@0.5"),
                dict(action="type", target="@0.6", value="Test"),
                dict(action="type", target="@0.7", value="Test"),
                dict(action="tap", target="@0.8"),
            ])

    def test_survey_keeps_unique_ids_and_ambiguous_path_validation(self):
        rows = sweep.api.controls([
            dict(depth=0, kind="vstack", path="@0", visible=True),
            dict(depth=1, kind="button", path="@0.0", id="save", visible=True),
            dict(depth=1, kind="button", path="@0.1", id="save", visible=True),
            dict(depth=1, kind="button", path="@0.2", id="@0.0", visible=True),
        ])
        selectors = [step["press"] for _, step in sweep.steps(rows)]
        self.assertEqual(selectors, ["save", "@0.1", "@0.2"])
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            sweep.api.resolve(rows, selectors[0])
        for selector in selectors[1:]:
            self.assertEqual(sweep.api.resolve(rows, selector)["path"], selector)

    def test_walks_new_controls_and_restores_hidden_ones(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "walk.loom").write_text("""
state show = true
VStack {
    Button("Change") { show = false }.id("change")
    if show { Button("First") { emit("first") }.id("first") }
    else { Button("Second") { emit("second") }.id("second") }
}
""", encoding="utf-8")
            (root / "simple.loom").write_text('Text("Title")', encoding="utf-8")
            command = [sys.executable, "-B", str(Path(__file__).with_name("drive.py").resolve()),
                       "--all", "--cases", "default,long,loading", "--json", "--duration", "100"]
            result = subprocess.check_output(command, cwd=root, timeout=100, encoding="utf-8")
            rows = [json.loads(line) for line in result.splitlines()]
            summary = rows.pop()
            self.assertEqual((summary["screens"], summary["cases"], summary["actions"]), (2, 6, 3), rows)
            self.assertEqual(summary["unavailable"], 2)
            self.assertFalse([r for r in rows if "refused" in r["problem"] or "LoomDesktop" in r["problem"]])


if __name__ == "__main__":
    unittest.main()
