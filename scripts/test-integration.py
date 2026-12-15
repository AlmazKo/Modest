#!/usr/bin/env python3
"""Exercise the built application through its background test hooks."""
import codecs
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = Path(os.environ.get("MODEST_TEST_APP", ROOT / "build/integration/Build/Products/Release/Modest.app/Contents/MacOS/Modest"))


class AppTestCase(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.folder = self.work / "project"
        self.folder.mkdir()
        self.first = self.folder / "first.txt"
        self.first.write_bytes(b"Alpha beta\r\nalpha\r\n")
        self.second = self.folder / "second.json"
        self.second.write_bytes(b'{"name":"beta"}\n')

    def launch(self, path=None, *, steps="", legacy_tabs_off=False, welcome=False, autosave=True, args=(), **variables):
        dump = self.work / "dump"
        if dump.exists():
            dump.unlink()
        env = {k: v for k, v in os.environ.items() if not k.startswith("MODEST_")}
        env.update(MODEST_DUMP=str(dump), MODEST_STATE=str(self.work / "state.json"),
                   MODEST_DO=steps, **variables)
        if autosave:
            env.setdefault("MODEST_AUTOSAVE", "0.1")
        if legacy_tabs_off:
            args = (*args, "-tabs", "NO")
        paths = [] if welcome else [path or self.first]
        run = subprocess.run([APP, *paths, *args,
                              "-autosave", "YES" if autosave else "NO", "-AppleLanguages", "(en)"],
                             cwd=self.work, env=env, capture_output=True, timeout=30)
        self.trace = run.stderr
        self.tree_reads = [Path(line.split(" ms  tree ", 1)[1].split(" ", 1)[1]).resolve()
                           for line in run.stderr.decode(errors="replace").splitlines()
                           if " ms  tree list " in line or " ms  tree peek " in line]
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace")[-800:])
        text, metadata = dump.read_bytes().decode().split("\n@caret ", 1)
        self.assertIn("@menu File > Open…", metadata)
        self.assertEqual(self.first.read_bytes(), b"Alpha beta\r\nalpha\r\n")
        return text, metadata

    def fixture(self, name, text):
        path = self.folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path


class EditingTests(AppTestCase):
    def test_column_selection_undo_restores_both_ranges(self):
        path = self.fixture("columns.txt", "abc def\nabc\n")
        text, meta = self.launch(path, steps="carets:column:1:1:2:3,type:X,undo")
        self.assertEqual(text, path.read_text())
        self.assertIn("@carets 1:1-1:3 2:1-2:3\n", meta)
        self.assertIn("@tabs [columns.txt]", meta)

    def test_duplicate_at_two_carets_is_one_redo(self):
        path = self.fixture("duplicate.txt", self.first.read_bytes().decode())
        text, meta = self.launch(path, steps="carets:add:2:1,duplicateLine,undo,redo")
        self.assertEqual(text, "Alpha beta\r\nAlpha beta\r\nalpha\r\nalpha\r\n")
        self.assertIn("@carets 2:1 4:1\n", meta)
        self.assertEqual(path.read_bytes(), text.encode())

    def test_fold_nested_function(self):
        path = self.fixture("Foo.kt", "package demo\nclass Foo {\n    fun run() {\n        println(1)\n    }\n}\n")
        _, meta = self.launch(path, steps="foldCollapseAll,foldExpandAll,fold:2")
        self.assertIn("@folds 2-5 rows 4", meta)

    def test_outline_skips_fenced_headings(self):
        path = self.fixture("notes.md", "# Main\n## Child\n```\n# Hidden\n```\n## Last")
        _, meta = self.launch(path, steps="outline:", MODEST_OUTLINE=str(self.work / "outline.png"))
        self.assertIn("@outline   Child :2", meta)
        self.assertNotIn("Hidden", meta)
        _, meta = self.launch(path, steps="outline:2")
        self.assertTrue(meta.startswith("6:1 "))

    def test_markdown_inline_styles_and_fences(self):
        source = """# Test
> Quote **bold** and *italic* with ~~strike~~
- [x] [link](https://example.org) and `code`
1. ***both*** and __under__ and ![alt](a.png)
---
<!-- ignored -->
**long
strong**
~~~python
def hello():
    return True
~~~
"""
        path = self.fixture("styles.md", source)
        text, meta = self.launch(path, steps="goto:2:5,wait:100,goto:10:2,toggleComment")
        self.assertIn("# def hello()", text)
        self.assertIn("@language markdown", meta)

    def test_color_pick_updates_only_literal(self):
        path = self.fixture("style.css", "a { color: #ff0000; }")
        text, meta = self.launch(path, steps="pick:1:255:0:128:0.5")
        self.assertEqual(text, "a { color: #ff008080; }")
        self.assertIn("@colors 1 #ff008080", meta)

    def test_markdown_table_reformat_skips_fenced_code(self):
        table = "| A | B |\n| :--- | ---: |\n| hello | **bold** |"
        code = "\n\n```text\n" + table + "\n```"
        path = self.fixture("table.md", "# Heading\n\n" + table + code)
        text, meta = self.launch(path, steps="goto:5:4,reformat,goto:1:1", args=("-statusBar", "YES"))
        self.assertTrue(text.endswith(code))
        self.assertIn("| A    ", text)
        self.assertIn("@status ", meta)

    def test_jsonl_long_record_skips_delimiters_inside_strings(self):
        record = '{"text":"' + "}[" * 8000 + '","items":[]}'
        path = self.fixture("records.jsonl", record + "\n{}\n")
        _, meta = self.launch(path, steps="wait:350,goto:1:1,matchingBrace", args=("-softWrap", "NO"))
        self.assertTrue(meta.startswith(f"1:{len(record) + 1} "), meta[:100])

    def test_large_json_navigation_and_yaml_folding(self):
        row = '{"value":"[ ] }","text":"' + "a" * 120 + '"},\n'
        path = self.fixture("large.json", "[\n" + row * 32000 + "{}\n]")
        _, meta = self.launch(path, steps="wait:650,goto:1:1,matchingBrace", args=("-fullJSONParsing", "NO"))
        self.assertIn("@language json-light", meta)
        self.assertTrue(meta.startswith("32003:2 "), meta[:100])
        path = self.fixture("large.yaml", "root:\n" + ("  - " + "a" * 140 + "\n") * 32000 + "tail: 1")
        _, meta = self.launch(path, steps="wait:650,fold:1")
        self.assertIn("@language yaml-light", meta)
        self.assertIn("@folds 1-32001 ", meta)

    def test_large_markup_keeps_highlighting_folds_and_saved_bytes(self):
        for ext, mode in (("svg", "xml-light"), ("html", "html-light")):
            with self.subTest(ext=ext):
                source = "<root>\n<section>\n" + "<span>hello 🚀</span>\n" * 190000 + "</section>\n</root>"
                path = self.fixture("large." + ext, source)
                steps = "wait:650,profile,fold:2,wait:100"
                text, meta = self.launch(path, steps=steps, MODEST_TRACE="1")
                self.assertIn("@language " + mode, meta)
                self.assertIn("@folds 2-190003 ", meta)
                self.assertIn(("profile open " + mode).encode(), self.trace)
                self.assertEqual(text, source)
                text, _ = self.launch(path, steps="wait:550,goto:3:7,type:X,undo,redo,wait:650")
                self.assertEqual(text, source.replace("hello", "Xhello", 1))
                self.assertEqual(path.read_bytes(), text.encode())

    def test_html_embedded_script_and_style(self):
        source = "<style>body { color: #aaa; }</style>\n<script>\nfunction foo() { return 1; }\n</script>"
        path = self.fixture("page.html", source)
        shot = self.work / "html.png"
        text, meta = self.launch(path, steps="goto:3:2,toggleComment,goto:3:2,toggleComment", MODEST_SNAPSHOT=str(shot))
        self.assertEqual(text, source)
        self.assertIn("@colors 1 #aaa", meta)
        self.assertTrue(shot.read_bytes().startswith(b"\x89PNG"))

    def test_jump_to_json_error(self):
        path = self.fixture("invalid.json", '{\n  "x": 1\n  "y": 2\n}')
        _, meta = self.launch(path, steps="wait:300,nextError,previousError", args=("-syntaxErrors", "YES"))
        self.assertRegex(meta, r"@errors [23]:")
        self.assertTrue(meta.startswith(("2:", "3:")))


class NavigationTests(AppTestCase):
    def test_typescript_reexport(self):
        path = self.fixture("app.ts", "import { foo } from './lib';\nfoo();")
        self.fixture("lib/index.ts", "export { foo } from './source';")
        target = self.fixture("lib/source.ts", "export function foo() {}")
        text, meta = self.launch(path, steps=f"open:{self.folder},hover:2:2,wait:600,decl:2:2,wait:600")
        self.assertEqual(text, target.read_text())
        self.assertTrue(meta.startswith("1:17 "))

    def test_kotlin_declaration_then_usage(self):
        path = self.fixture("Main.kt", "package demo\nfun run() = Foo()")
        target = self.fixture("Foo.kt", "package demo\nclass Foo")
        steps = f"open:{self.folder},decl:2:14,wait:600"
        text, meta = self.launch(path, steps=steps)
        self.assertEqual(text, target.read_text())
        self.assertTrue(meta.startswith("2:7 "))
        text, meta = self.launch(target, steps=f"open:{self.folder},decl:2:7,wait:600,choice:1")
        self.assertEqual(text, path.read_text())

    def test_markdown_local_link_with_line(self):
        path = self.fixture("index.md", "[target](first.txt#L2)")
        text, meta = self.launch(path, steps="hover:1:3,wait:300,decl:1:3,wait:300")
        self.assertEqual(text, self.first.read_bytes().decode())
        self.assertTrue(meta.startswith("2:1 "))

    def test_multiple_usages_are_selectable(self):
        source = self.fixture("lib.ts", "export function foo() {}")
        for name in ("a.ts", "b.ts"):
            self.fixture(name, "import { foo } from './lib';\nfoo();")
        steps = f"open:{self.folder},decl:1:17,wait:600"
        _, meta = self.launch(source, steps=steps)
        self.assertRegex(meta, r"@choice .*a.ts")
        self.assertRegex(meta, r"@choice .*b.ts")
        text, _ = self.launch(source, steps=steps + ",choice:1")
        self.assertIn("foo();", text)

    def test_kotlin_import_alias(self):
        path = self.fixture("app/Main.kt", "package app\nimport models.User as Customer\nfun run() = Customer()")
        target = self.fixture("models/User.kt", "package models\nclass User")
        text, _ = self.launch(path, steps=f"open:{self.folder},decl:3:15,wait:600")
        self.assertEqual(text, target.read_text())

    def test_python_cross_file_declaration(self):
        path = self.fixture("app.py", "from helpers import greet\ngreet()")
        target = self.fixture("helpers.py", "def greet():\n    pass")
        text, _ = self.launch(path, steps=f"open:{self.folder},decl:2:2,wait:600")
        self.assertEqual(text, target.read_text())

    def test_javascript_module_path(self):
        path = self.fixture("app.js", "import { run } from './pkg';")
        self.fixture("pkg/package.json", '{"main": "main.js"}')
        target = self.fixture("pkg/main.js", "export function run() {}")
        text, _ = self.launch(path, steps=f"open:{self.folder},decl:1:25,wait:600")
        self.assertEqual(text, target.read_text())


class ProjectTests(AppTestCase):
    def test_exit_flushes_latest_tab_and_caret_after_rapid_switches(self):
        steps = f"open:{self.second}," + "tab:1,tab:2," * 12 + "tab:1,goto:2:3"
        self.launch(steps=steps)
        state = json.loads((self.work / "state.json").read_text())
        self.assertEqual(state["lastFile"], str(self.first))
        self.assertEqual(state["tabs"], [str(self.first), str(self.second)])
        self.assertEqual(state["files"][0]["path"], str(self.first))
        self.assertEqual((state["files"][0]["line"], state["files"][0]["column"]), (1, 2))

    def test_welcome_recents(self):
        state = {"folders": [str(self.folder)], "files": [
            {"path": str(self.second), "line": 0, "column": 0, "top": 0}]}
        (self.work / "state.json").write_text(json.dumps(state))
        _, meta = self.launch(welcome=True)
        self.assertIn("@welcome folders: project | files: second.json", meta)
        text, _ = self.launch(welcome=True, steps="welcome:2")
        self.assertEqual(text, self.second.read_text())

    def test_tree_up_leaves_siblings_unread_even_after_refresh(self):
        active = self.fixture("Work/src/main.txt", "active")
        self.fixture("Work/Other/private/note.txt", "private")
        self.fixture("Documents/private/note.txt", "private")
        self.fixture("Desktop/a.txt", "a")
        self.fixture("Desktop/b.txt", "b")
        (self.folder / "Empty").mkdir()
        steps = (f"open:{active.parent},wait:250,folderup,wait:250,folderup,"
                 "wait:350,treedo:refresh,wait:250")
        for hidden in ("YES", "NO"):
            with self.subTest(hidden=hidden):
                text, meta = self.launch(active, steps=steps, MODEST_TRACE="tree",
                                         args=("-treeCompactFolders", "YES", "-treeHiddenFiles", hidden))
                self.assertEqual(text, "active")
                self.assertIn("@folder " + str(self.folder) + "\n", meta)
                self.assertEqual(set(self.tree_reads), {self.folder.resolve(), active.parent.resolve(),
                                                       (self.folder / "Work").resolve()})
                for name in ("Documents", "Desktop", "Empty"):
                    self.assertIn(f"@tree {name}/\n", meta)
                self.assertRegex(meta, r"@tree +main.txt .*<")

    def test_tree_up_without_an_active_file(self):
        work = self.fixture("Work/main.txt", "active").parent
        self.fixture("Other/child/file.txt", "file")
        steps = f"open:{work},wait:250,folderup,wait:300,treedo:refresh"
        _, meta = self.launch(welcome=True, steps=steps, args=("-treeCompactFolders", "YES"), MODEST_TRACE="tree")
        self.assertEqual(set(self.tree_reads), {work.resolve(), self.folder.resolve()})
        self.assertIn("@tree Other/\n", meta)

    def test_tree_up_then_explicitly_expand_sibling(self):
        active = self.fixture("Work/main.txt", "active")
        self.fixture("Documents/src/main/file.txt", "file")
        steps = f"open:{active.parent},wait:250,folderup,wait:300,tree:Documents,wait:300"
        _, meta = self.launch(active, steps=steps, args=("-treeCompactFolders", "YES"), MODEST_TRACE="tree")
        self.assertIn((self.folder / "Documents").resolve(), self.tree_reads)
        self.assertIn("@tree   src/main/", meta)

    def test_tree_speed_search_opens_preview(self):
        steps = (f"open:{self.folder},wait:300,treedo:focus,treedo:search:sec,"
                 "treedo:searchnext,treedo:searchprev")
        text, meta = self.launch(steps=steps)
        self.assertEqual(text, self.second.read_text())
        self.assertIn("@tree {sec}ond.json", meta)
        self.assertIn("[second.json~]", meta)

    def test_tree_rename_inside_expanded_folder(self):
        path = self.fixture("src/old.txt", "contents")
        steps = (f"open:{self.folder},wait:300,treedo:expand,wait:300,treedo:menu:src/old.txt,"
                 "treedo:rename:src/old.txt=new.txt,treedo:refresh,wait:300,tree:src/new.txt,wait:300")
        text, meta = self.launch(steps=steps)
        self.assertFalse(path.exists())
        self.assertEqual(path.with_name("new.txt").read_text(), "contents")
        self.assertEqual(text, "contents")
        self.assertIn("new.txt", meta)

    def test_scopes_restore_previous_root(self):
        self.fixture("src/lib.txt", "ok")
        steps = (f"open:{self.folder},wait:300,scope,treedo:root:src,wait:300,"
                 "scopepick:1,wait:300")
        _, meta = self.launch(steps=steps)
        self.assertIn("@folder " + str(self.folder) + "\n", meta)
        self.assertIn("@scopes [Remove from Scopes]", meta)

    def test_go_to_file_accepts_result(self):
        steps = f"open:{self.folder},gotofile:sec,wait:400,searchkey:enter,wait:200"
        text, meta = self.launch(steps=steps)
        self.assertEqual(text, self.second.read_text())
        self.assertIn("[second.json]", meta)
        self.assertNotIn("@search ", meta)

    def test_project_search_mask_and_case(self):
        steps = (f"open:{self.folder},findinfiles:beta,searchmask:*.json,searchopt:0,"
                 "wait:400,searchkey:down")
        _, meta = self.launch(steps=steps)
        self.assertIn("1 line in 1 file", meta)
        self.assertIn("second.json:1", meta)
        self.assertNotIn("first.txt:1", meta)

    def test_tab_rename_keeps_contents(self):
        text, meta = self.launch(self.second, steps="tabhover:1,tabmenu:1,tabrename:1=updated.json")
        self.assertEqual(text, (self.folder / "updated.json").read_text())
        self.assertFalse(self.second.exists())
        self.assertIn("@tabs [updated.json]", meta)


class AppearanceTests(AppTestCase):
    def test_wrap_and_scroll_long_document(self):
        path = self.fixture("long.swift", "let value = 42 // " + "word " * 120 + "\n" + "let x = 1\n" * 150)
        text, meta = self.launch(path, steps="scroll:100,goto:115:3,wait:200",
                                 args=("-softWrap", "YES", "-minimap", "YES", "-showInvisibles", "YES"))
        self.assertEqual(text, path.read_text())
        self.assertTrue(meta.startswith("115:3 "))
        self.assertGreater(int(meta.split(" rows ")[1].split()[0]), 152)

    def test_settings_and_icon_snapshots(self):
        files = [self.work / name for name in ("appearance.png", "keymap.png", "icons.png", "about.png")]
        self.launch(MODEST_SETTINGS=str(files[0]), MODEST_ICONS=str(files[2]))
        self.launch(steps="about", MODEST_SETTINGS=str(files[1]), MODEST_SETTINGS_ROW="1",
                    MODEST_ABOUT=str(files[3]))
        for path in files:
            self.assertTrue(path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), path)
        self.assertNotEqual(files[0].read_bytes(), files[1].read_bytes())


class DocumentTests(AppTestCase):
    def external_edit(self, path, change, after="wait:550", before="goto:1:1,type:X", idle="0.35", answers=""):
        dump = self.work / "conflict.dump"
        trace = self.work / "conflict.trace"
        env = {k: v for k, v in os.environ.items() if not k.startswith("MODEST_")}
        env.update(MODEST_DUMP=str(dump), MODEST_STATE=str(self.work / "state.json"),
                   MODEST_TRACE="1", MODEST_AUTOSAVE=idle, MODEST_ANSWER=answers,
                   MODEST_DO=f"{before},profile,wait:200,checkdisk,{after}")
        # Wait until the edit has actually reached the buffer before changing the file.
        with trace.open("wb") as log, subprocess.Popen(
                [APP, path, "-autosave", "YES"], env=env, cwd=self.work, stderr=log) as process:
            try:
                deadline = time.monotonic() + 10
                while b"ms  profile open" not in trace.read_bytes():
                    self.assertIsNone(process.poll())
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(0.01)
                change(path)
                self.assertEqual(process.wait(timeout=15), 0)
            finally:
                if process.poll() is None:
                    process.terminate()
        return dump.read_bytes().decode()

    def test_manual_save_overwrites_or_recreates_only_when_told_to(self):
        for deleted in (False, True):
            with self.subTest(deleted=deleted):
                path = self.fixture("conflict.txt", "old")
                change = Path.unlink if deleted else lambda p: p.write_text("external")
                # (a changed file is first offered for reloading: that one is declined)
                answers = "Recreate" if deleted else "Keep Mine|Overwrite"
                dump = self.external_edit(path, change, after="wait:500,save,wait:200", answers=answers)
                asked = [l for l in dump.splitlines() if l.startswith("@asked ")]
                self.assertTrue(asked[-1].endswith("-> Recreate" if deleted else "-> Overwrite"), asked)
                self.assertEqual(path.read_text(), "Xold")
                self.assertIn("@tabs [conflict.txt]", dump)

    def test_manual_save_rechecks_disk_after_edit(self):
        for deleted in (False, True):
            with self.subTest(deleted=deleted):
                path = self.fixture("conflict.txt", "old")
                change = Path.unlink if deleted else lambda p: p.write_text("external")
                dump = self.external_edit(path, change, after="wait:500,save")
                self.assertTrue(dump.startswith("Xold\n@caret "))
                self.assertIn("@tabs [•conflict.txt]", dump)
                if deleted:
                    self.assertFalse(path.exists())
                else:
                    self.assertEqual(path.read_text(), "external")

    def two_editors(self, other_line, simultaneous=False):
        path = self.fixture("shared.txt", "a\nb\nc")
        processes = []
        dumps = [self.work / name for name in ("left", "right")]
        try:
            for dump, line, letter in zip(dumps, (1, other_line), "XY"):
                env = {k: v for k, v in os.environ.items() if not k.startswith("MODEST_")}
                # Both editors have unsaved changes before the first publishes.
                # Only FSEvents tells the second about the first editor's save.
                env.update(MODEST_DUMP=str(dump), MODEST_STATE=str(dump) + ".json", MODEST_AUTOSAVE="30",
                           MODEST_DO=f"goto:{line}:1,type:{letter},barrier,autosave,wait:750,autosave,wait:500")
                processes.append(subprocess.Popen([APP, path, "-autosave", "YES"], cwd=self.work, env=env,
                                                  stderr=subprocess.DEVNULL))
            deadline = time.monotonic() + 10
            while not all(dump.with_suffix(".ready").exists() for dump in dumps):
                for process in processes:
                    self.assertIsNone(process.poll())
                self.assertLess(time.monotonic(), deadline)
                time.sleep(0.02)
            self.assertEqual(path.read_text(), "a\nb\nc")
            if simultaneous:
                for dump in dumps:
                    dump.with_suffix(".go").touch()
            for i, (dump, process) in enumerate(zip(dumps, processes)):
                if not simultaneous:
                    dump.with_suffix(".go").touch()
                self.assertEqual(process.wait(timeout=12), 0)
                if i == 0 and not simultaneous:
                    self.assertEqual(path.read_text(), "Xa\nb\nc")
            return path.read_text(), dumps[0].read_text(), dumps[1].read_text()
        finally:
            for process in processes:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=5)

    def test_two_editors_merge_independent_changes_through_watcher(self):
        disk, _, right = self.two_editors(3)
        self.assertEqual(disk, "Xa\nb\nYc")
        self.assertTrue(right.startswith(disk + "\n@caret 3:2 "))
        self.assertIn("@tabs [shared.txt]", right)

    def test_two_editors_racing_to_save_preserve_both_edits(self):
        disk, left, right = self.two_editors(3, simultaneous=True)
        self.assertEqual(disk, "Xa\nb\nYc")
        for dump in (left, right):
            self.assertTrue(dump.startswith(disk + "\n@caret "))
            self.assertIn("@tabs [shared.txt]", dump)

    def test_two_editors_racing_on_one_line_leave_loser_dirty(self):
        disk, left, right = self.two_editors(1, simultaneous=True)
        self.assertIn(disk, ("Xa\nb\nc", "Ya\nb\nc"))
        for letter, dump in zip("XY", (left, right)):
            self.assertTrue(dump.startswith(letter + "a\nb\nc\n@caret 1:2 "))
            self.assertIn("@tabs [shared.txt]" if disk.startswith(letter) else "@tabs [•shared.txt]", dump)

    def test_two_editors_keep_conflicting_buffers_separate(self):
        disk, _, right = self.two_editors(1)
        self.assertEqual(disk, "Xa\nb\nc")
        self.assertTrue(right.startswith("Ya\nb\nc\n@caret 1:2 "))
        self.assertIn("@tabs [•shared.txt]", right)

    def test_auto_merge_uses_external_encoding_and_line_endings(self):
        for last in ("end", "new"):
            with self.subTest(last=last):
                path = self.fixture("merge.txt", "first\nsecond\nend")
                disk = f"first\r\nsecond\r\n{last}"
                dump = self.external_edit(path, lambda p: p.write_bytes(disk.encode("utf-16")), after="wait:900")
                self.assertTrue(dump.startswith("X" + disk + "\n@caret "))
                self.assertEqual(path.read_bytes(), ("X" + disk).encode("utf-16"))

    def test_external_change_in_background_tab_merges_on_return(self):
        path = self.fixture("hidden.txt", "a\nb\nc")
        other = self.fixture("visible.txt", "untouched")
        dump = self.external_edit(path, lambda p: p.write_text("a\nb\nC"),
                                  before=f"type:X,open:{other}", after="autosave,wait:300,tab:1,wait:850")
        self.assertTrue(dump.startswith("Xa\nb\nC\n@caret 1:2 "))
        self.assertEqual(path.read_text(), "Xa\nb\nC")
        self.assertEqual(other.read_text(), "untouched")

    def test_external_invalid_utf8_cannot_be_merged_or_overwritten(self):
        path = self.fixture("damaged.txt", "a\nb\nc")
        damaged = codecs.BOM_UTF8 + b"a\nb\n\xff"
        dump = self.external_edit(path, lambda p: p.write_bytes(damaged), after="wait:550,save")
        self.assertTrue(dump.startswith("Xa\nb\nc\n@caret "))
        self.assertIn("@tabs [•damaged.txt]", dump)
        self.assertEqual(path.read_bytes(), damaged)

    def test_external_change_then_undo_merge_restores_only_local_work(self):
        path = self.fixture("undo.txt", "a\nb\nc")
        dump = self.external_edit(path, lambda p: p.write_text("a\nb\nC"), after="wait:400,undo", idle="30")
        self.assertTrue(dump.startswith("Xa\nb\nc\n@caret 1:2 "))
        self.assertEqual(path.read_text(), "a\nb\nC")

    def test_external_bom_and_crlf_survive_undo(self):
        path = self.fixture("bom.txt", "one\ntwo")
        disk = codecs.BOM_UTF8 + b"Xone\r\ntwo"
        dump = self.external_edit(path, lambda p: p.write_bytes(disk), after="wait:350,undo,save", idle="10")
        self.assertIn("@encoding UTF-8 BOM", dump)
        self.assertEqual(path.read_bytes(), codecs.BOM_UTF8 + b"one\r\ntwo")

    def test_renamed_dirty_file_follows_move(self):
        path = self.fixture("moving.txt", "abc")
        target = self.work / "moved.txt"
        dump = self.external_edit(path, lambda p: p.rename(target), after="wait:900")
        self.assertIn("@tabs [moved.txt]", dump)
        self.assertFalse(path.exists())
        self.assertEqual(target.read_text(), "Xabc")

    def test_permission_change_blocks_and_restores_writes(self):
        path = self.fixture("locked.txt", "old")
        dump = self.external_edit(path, lambda p: p.chmod(0o444), after="wait:600,save")
        self.assertIn("@encoding UTF-8 read-only", dump)
        self.assertIn("@tabs [•locked.txt]", dump)
        self.assertEqual(path.read_text(), "old")
        dump = self.external_edit(path, lambda p: p.chmod(0o644), before="goto:1:1", after="type:Y,save")
        self.assertNotIn("read-only", dump)
        self.assertEqual(path.read_text(), "Yold")

    def test_conflict_navigation_wraps_without_a_repository(self):
        path = self.fixture("markers.txt", "a\n<<<<<<< A\n=======\n>>>>>>> B\n<<<<<<< C\n=======\n>>>>>>> D")
        for action, expected in (("next", 2), ("previous", 5)):
            _, meta = self.launch(path, steps=f"goto:{5 if action == 'next' else 2}:1,do:{action}Conflict:,wait:300")
            self.assertTrue(meta.startswith(f"{expected}:1 "), meta[:60])

    def test_symlink_and_target_share_the_dirty_buffer_and_undo(self):
        for reverse in (False, True):
            with self.subTest(reverse=reverse):
                target = self.fixture(f"target-{reverse}.txt", "old")
                link = self.folder / f"link-{reverse}.txt"
                link.symlink_to(target.name)
                first, other = (target, link) if reverse else (link, target)
                steps = f"type:X,open:{other},undo,redo"
                text, meta = self.launch(first, steps=steps, autosave=False)
                self.assertEqual(text, "Xold")
                self.assertIn(f"@tabs [•{first.name}]\n", meta)
                self.assertEqual(target.read_text(), "old")

    def test_save_follows_relative_symlinks(self):
        for command in ("save", "autosave"):
            with self.subTest(command=command):
                target = self.fixture(f"nested/{command}.txt", "old")
                link = self.folder / (command + "-link.txt")
                link.symlink_to(target.relative_to(self.folder))
                text, _ = self.launch(link, steps=f"type:X,{command},wait:300", MODEST_AUTOSAVE="60")
                self.assertEqual(text, "Xold")
                self.assertTrue(link.is_symlink())
                self.assertEqual(target.read_text(), text)

    def test_save_does_not_silently_split_hard_links(self):
        target = self.fixture("original.txt", "old")
        link = self.folder / "other.txt"
        os.link(target, link)
        text, _ = self.launch(link, steps="type:X,autosave,wait:300,save")
        self.assertEqual(text, "Xold")
        self.assertTrue(target.samefile(link))
        self.assertEqual(target.read_text(), "old")

    def test_autosave_after_more_typing_or_an_undo_branch(self):
        for steps, expected in [("type:a,autosave,type:b", "ab"), ("type:a,save,undo,type:b", "b")]:
            with self.subTest(steps=steps):
                path = self.fixture(f"history-{expected}.txt", "end")
                text, _ = self.launch(path, steps=steps + ",autosave", MODEST_AUTOSAVE="60")
                self.assertEqual(text, expected + "end")
                self.assertEqual(path.read_bytes(), text.encode())


    def test_autosave_persists_background_tab_before_close(self):
        path = self.fixture("background.txt", self.first.read_bytes().decode())
        text, meta = self.launch(path, steps=f"type:X,open:{self.second},wait:300,tab:1,closetab")
        self.assertEqual(path.read_bytes(), b"XAlpha beta\r\nalpha\r\n")
        self.assertEqual(text, self.second.read_text())
        self.assertIn("@tabs [second.json]", meta)

    def test_autosave_skips_unrepresentable_background_tab(self):
        path = self.fixture("edit.txt", "ok")
        legacy = self.folder / "accent.txt"
        legacy.write_bytes(b"caf\xe9")
        steps = f"type:🚀,open:{path},type:X,autosave,tab:1"
        text, _ = self.launch(legacy, steps=steps, MODEST_AUTOSAVE="60")
        self.assertEqual(legacy.read_bytes(), b"caf\xe9")
        self.assertEqual(path.read_text(), "Xok")
        self.assertEqual(text, "🚀café")

    def test_staged_file_includes_final_non_ascii_line(self):
        source = ("a" * 100 + "\n") * 11000 + "end 🚀"
        path = self.fixture("large.txt", source)
        text, meta = self.launch(path, steps="wait:600,do:moveToEndOfDocument:")
        self.assertEqual(len(text), len(source))
        self.assertTrue(text.endswith("end 🚀"))
        self.assertTrue(meta.startswith("11001:7 "))

    def test_binary_notice_clears_after_opening_text(self):
        binary = self.folder / "image.png"
        binary.write_bytes(b"\x89PNG\r\n\x1a\n" + bytes(128))
        steps = f"open:{self.folder},preview:{binary}"
        _, meta = self.launch(steps=steps)
        self.assertIn("@notice image.png:", meta)
        text, meta = self.launch(steps=steps + f",preview:{self.second}")
        self.assertNotIn("@notice", meta)
        self.assertEqual(text, self.second.read_text())


class EditorIntegrationTests(AppTestCase):
    def test_replace_preserves_line_endings(self):
        path = self.fixture("replace.txt", self.first.read_bytes().decode())
        text, _ = self.launch(path, MODEST_FIND="alpha", MODEST_REPLACE="all")
        self.assertEqual(text, "REPLACED beta\r\nREPLACED\r\n")
        self.assertEqual(path.read_bytes(), text.encode())

    def test_tabs_ignore_legacy_single_file_preference(self):
        _, metadata = self.launch(legacy_tabs_off=True)
        self.assertIn("@tabs [first.txt]\n", metadata)
        self.assertIn("@tabtips " + str(self.first), metadata)
        text, metadata = self.launch(steps=f"open:{self.second}", legacy_tabs_off=True)
        self.assertEqual(text, self.second.read_text())
        self.assertIn("@tabs first.txt | [second.json]\n", metadata)

    def test_equal_size_tabs_reuse_metal_buffers(self):
        files = [self.fixture(f"tab{i}.txt", "same content") for i in range(8)]
        steps = [f"open:{path},wait:100" for path in files[1:]]
        steps.extend(f"tab:{i},wait:100" for i in range(1, 9))
        text, meta = self.launch(files[0], steps=",".join(steps), MODEST_TRACE="metal")
        self.assertEqual(text, "same content")
        self.assertIn("[tab7.txt]", meta)
        self.assertGreaterEqual(self.trace.count(b"drawable waited"), 8)
        self.assertEqual(self.trace.count(b"metal buffer "), 3)

    def test_edit_promotes_preview_and_disambiguates_duplicate_titles(self):
        other = self.fixture("nested/first.txt", "other")
        steps = f"open:{self.folder},preview:{other},type:x,type:y,wait:400"
        text, meta = self.launch(steps=steps)
        self.assertEqual(text, "xyother")
        self.assertEqual(other.read_text(), text)
        self.assertIn("@tabs first.txt — project | [first.txt — nested]\n", meta)

    def test_switch_back_to_dirty_tab(self):
        text, metadata = self.launch(steps=f"type:X,open:{self.second},tab:1", autosave=False)
        self.assertEqual(text, "X" + self.first.read_bytes().decode())
        self.assertIn("@tabs [•first.txt] | second.json", metadata)

    def test_preview_and_outside_tab(self):
        outside = self.work / "external.txt"
        outside.write_text("Outside")
        steps = f"open:{self.folder},preview:{self.second},open:{outside},closetab"
        text, metadata = self.launch(steps=steps)
        self.assertEqual(text, self.second.read_text())
        self.assertIn("@tabs first.txt | [second.json~]", metadata)

    def test_new_and_close_back_to_single_tab(self):
        text, metadata = self.launch(steps="newFile,type:X,tab:1")
        self.assertEqual(text, self.first.read_bytes().decode())
        self.assertIn("@tabs [first.txt] | •", metadata)
        _, metadata = self.launch(steps=f"open:{self.second},closetab")
        self.assertIn("@tabs [first.txt]\n", metadata)

    def test_navigation_across_files(self):
        text, _ = self.launch(steps=f"goto:2:2,open:{self.second},back,forward,back")
        self.assertEqual(text, self.first.read_bytes().decode())

    def test_search_folder(self):
        _, metadata = self.launch(steps=f"open:{self.folder},findinfiles:beta")
        self.assertIn("2 lines in 2 files", metadata)
        self.assertIn("first.txt:1", metadata)
        self.assertIn("second.json:1", metadata)

    def test_edit_save_reopen(self):
        cases = [
            ("log", "utf-8", b"", "你好 👋 e\u0301", "\n", "plain"),
            ("jsonl", "utf-8", codecs.BOM_UTF8, '{"key":1}', "\r\n", "json-light"),
            ("md", "utf-16-le", codecs.BOM_UTF16_LE, "# Hello", "\n", "markdown"),
            ("xml", "utf-16-be", codecs.BOM_UTF16_BE, "<name/>", "\r\n", "xml"),
            ("txt", "utf-32-le", codecs.BOM_UTF32_LE, "Hello 👋", "\n", "plain"),
            ("txt", "utf-32-be", codecs.BOM_UTF32_BE, "Hello 👋", "\n", "plain"),
            ("csv", "cp1251", b"", "привет,мир", "\r\n", "plain"),
            ("txt", "cp1252", b"", "café", "\n", "plain"),
            ("txt", "koi8-r", b"", "привет мир", "\n", "plain"),
            ("txt", "cp866", b"", "привет мир", "\n", "plain"),
        ]
        for n, (ext, charset, bom, line, eol, language) in enumerate(cases):
            with self.subTest(charset=charset, ext=ext):
                path = self.folder / f"{n} space % 🗂.{ext}"
                original = line + eol + line + eol
                offset = {"jsonl": 2, "xml": 1, "md": 2}.get(ext, 0)
                expected = original[:offset] + "X" + original[offset:]
                path.write_bytes(bom + original.encode(charset))
                text, meta = self.launch(path, steps=f"goto:1:{offset+1},type:X,undo,redo,save")
                self.assertEqual(text, expected)
                self.assertEqual(path.read_bytes(), bom + expected.encode(charset))
                self.assertIn("@language " + language, meta)
                reopened, _ = self.launch(path)
                self.assertEqual(reopened, expected)

    def test_mixed_endings_use_first_on_save(self):
        path = self.folder / "mixed.log"
        path.write_bytes(b"first\nsecond\r\nthird")
        self.launch(path, steps="type:X,save")
        self.assertEqual(path.read_bytes(), b"Xfirst\nsecond\nthird")

    def test_unrepresentable_edit_preserves_file(self):
        path = self.folder / "accent.txt"
        original = "café".encode("cp1252")
        path.write_bytes(original)
        text, _ = self.launch(path, steps="type:🚀,save")
        self.assertEqual(text, "🚀café")
        self.assertEqual(path.read_bytes(), original)

    def test_damaged_utf8_stays_read_only(self):
        path = self.folder / "broken.txt"
        original = codecs.BOM_UTF8 + b"bad\xff"
        path.write_bytes(original)
        text, meta = self.launch(path, steps="type:X,save")
        self.assertIn("read-only", meta)
        self.assertNotIn("X", text)
        self.assertEqual(path.read_bytes(), original)

    def test_convert_encoding_and_reopen(self):
        path = self.folder / "convert.txt"
        path.write_bytes("café\r\n".encode("cp1252"))
        self.launch(path, steps="convert:UTF-8")
        self.assertEqual(path.read_bytes(), "café\r\n".encode())
        self.assertEqual(self.launch(path)[0], "café\r\n")

    def test_find_in_deep_folder_with_exclusions(self):
        sub = Path(*[f"d{i}" for i in range(64)]) / "a b" / "例"
        target = self.folder / sub / "deep.log"
        target.parent.mkdir(parents=True)
        target.write_text("needle", encoding="utf-8")
        for name in [".hidden", "build", "node_modules"]:
            directory = self.folder / name
            directory.mkdir()
            (directory / "skip.log").write_text("needle", encoding="utf-8")
        (target.parent / "cycle").symlink_to(self.folder, target_is_directory=True)
        _, meta = self.launch(steps=f"open:{self.folder},findinfiles:needle")
        self.assertIn("1 line in 1 file", meta)
        self.assertIn(f"{sub}/deep.log:1", meta)
        self.assertNotIn("skip.log:1", meta)


class ViewTests(AppTestCase):
    """A CSV file as a table and a Markdown file as a page: the views that stand in the editor's place."""
    RENDER = ("-renderMarkdown", "YES")

    def line(self, meta, name):
        return next(l for l in meta.splitlines() if l.startswith("@" + name + " "))

    def test_csv_is_a_table_only_while_rendering_is_on(self):
        path = self.folder / "trails.csv"
        path.write_bytes(b"id,name\n1,Eagle\n2,Lake\n")
        _, meta = self.launch(path, steps="wait:300", args=self.RENDER)
        self.assertIn("@table 2 rows, 2 columns [id · name]", meta)
        self.assertIn("@page off", meta)
        _, meta = self.launch(path, steps="wait:300", args=("-renderMarkdown", "NO"))
        self.assertIn("@table off", meta)
        _, meta = self.launch(steps="wait:300", args=self.RENDER)   # a plain text file has no other view
        self.assertIn("@table off", meta)
        self.assertIn("@page off", meta)

    def test_table_edits_are_saved_with_the_files_line_endings_and_encoding(self):
        for encoding in ("utf-8", "cp1251"):
            with self.subTest(encoding=encoding):
                path = self.folder / "trails.csv"
                path.write_bytes("id,имя\r\n1,Орёл\r\n2,Сова\r\n".encode(encoding))
                steps = "wait:300,cell:1:2:Сокол,tablerow:add:2,tablecol:insert:1,wait:500"
                text, meta = self.launch(path, steps=steps, args=self.RENDER)
                expected = ",id,имя\r\n,1,Сокол\r\n,2,Сова\r\n,,\r\n"
                self.assertEqual(text, expected)
                self.assertEqual(path.read_bytes(), expected.encode(encoding))
                self.assertIn("@table 3 rows, 3 columns", meta)

    def test_table_rows_and_undo_reach_the_file(self):
        path = self.folder / "trails.csv"
        path.write_bytes(b"id,name\n1,Eagle\n2,Lake\n3,Moss\n")
        steps = "wait:300,tablerow:dup:1,tablerow:down:3,tablerow:del:1,wait:500"
        text, _ = self.launch(path, steps=steps, args=self.RENDER)
        self.assertEqual(text, "id,name\n1,Eagle\n3,Moss\n2,Lake\n")
        self.assertEqual(path.read_text(), text)
        text, _ = self.launch(path, steps="wait:300,cellgo:1:1,cellgo:2:2:+,tableclear,undo,wait:500", args=self.RENDER)
        self.assertEqual(text, "id,name\n1,Eagle\n3,Moss\n2,Lake\n")   # the whole range comes back in one step

    def test_sorting_and_hiding_do_not_touch_the_file(self):
        path = self.folder / "trails.csv"
        source = b"id,name\n2,Lake\n1,Eagle\n"
        path.write_bytes(source)
        _, meta = self.launch(path, steps="wait:300,tablesort:1,tablecol:hide:2,wait:400", args=self.RENDER)
        self.assertIn("| 3: 1 ", self.line(meta, "table"))
        self.assertLess(self.line(meta, "table").index("3: 1"), self.line(meta, "table").index("2: 2"))
        self.assertEqual(path.read_bytes(), source)
        self.assertIn("[trails.csv]", meta)   # not dirty

    def test_first_row_as_data_survives_a_tab_switch(self):
        path = self.folder / "trails.csv"
        path.write_bytes(b"1,Eagle\n2,Lake\n")
        steps = f"wait:300,tablecol:header:off,open:{self.first},wait:200,tab:1,wait:300"
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        self.assertIn("@table 2 rows, 2 columns", meta)

    def test_find_moves_the_tables_cursor(self):
        path = self.folder / "trails.csv"
        path.write_bytes(b"id,name\n1,Eagle\n2,Lake\n")
        _, meta = self.launch(path, steps="wait:300,findNext,wait:200", args=self.RENDER, MODEST_FIND="Lake")
        self.assertIn(" at 2:2 ", self.line(meta, "table"))

    MARKDOWN = ("# Title\n\nSome *text* with `code` and a [file](other.md), a [site](https://example.com).\n\n"
                "- [x] done\n- [ ] open\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n## Second part\n\n[up](#title)\n")

    def page(self, steps, **variables):
        path = self.fixture("doc.md", self.MARKDOWN)
        self.fixture("other.md", "The other file.\n")
        text, meta = self.launch(path, steps="wait:400," + steps, args=self.RENDER, **variables)
        return text, meta

    def test_markdown_is_a_page_only_while_rendering_is_on(self):
        text, meta = self.page("wait:100")
        self.assertEqual(text, self.MARKDOWN)   # the file's text is as it was
        self.assertIn("@page 6 blocks", meta)
        self.assertIn("3 links", meta)
        self.assertRegex(self.line(meta, "page"), r"\| h1 Title \| p Some text with code and +\| ul 2 \| table 2x1 \| h2 Second part \| p up$")
        self.assertIn("@table off", meta)
        path = self.folder / "doc.md"
        _, meta = self.launch(path, steps="wait:300", args=("-renderMarkdown", "NO"))
        self.assertIn("@page off", meta)

    def test_page_text_is_copied_as_it_reads(self):
        _, meta = self.page("pageselect:all,wait:100")
        copied = 'selected "Title\\n\\nSome text with code and a file, a site.\\n\\n☑\\tdone\\n☐\\topen\\n\\na\\tb\\n1\\t2\\n\\nSecond part\\n\\nup"'
        self.assertIn(copied, self.line(meta, "page"))
        _, meta = self.page("pageselect:1:0:1:3,wait:100")
        self.assertIn('selected "Tit"', meta)

    def test_keys_do_not_change_a_page(self):
        # (through the event queue, to whatever has the focus: the hidden editor must not be that)
        text, meta = self.page("press:x,press:delete,press:return,wait:200", autosave=False)
        self.assertEqual(text, self.MARKDOWN)
        self.assertIn("[doc.md]", meta)

    def test_page_links_open_a_file_a_heading_and_the_web(self):
        text, meta = self.page("pagelink:1,wait:400")
        self.assertEqual(text, "The other file.\n")
        self.assertIn("doc.md | [other.md]", meta)
        _, meta = self.page("pagelink:2,wait:300")
        self.assertIn("opened https://example.com", self.line(meta, "page"))
        self.assertIn("@tabs [doc.md]", meta)
        _, meta = self.page("pagelink:3,wait:300")
        self.assertIn("opened #title", self.line(meta, "page"))

    def test_page_text_size_is_the_settings_and_changes_with_zoom(self):
        path = self.fixture("doc.md", self.MARKDOWN)
        _, meta = self.launch(path, steps="wait:400", args=(*self.RENDER, "-pageSize", "18"))
        self.assertIn("text 18 pt", meta)
        _, meta = self.launch(path, steps="wait:400", args=(*self.RENDER, "-pageSize", "99"))
        self.assertIn("text 24 pt", meta)   # kept within the range


class RunTests(AppTestCase):
    """Run: the command is written out, not started — the test run opens no terminal."""

    def run_line(self, meta):
        return next(l for l in meta.splitlines() if l.startswith("@run "))

    def test_script_runs_by_its_first_line_and_is_saved_first(self):
        path = self.folder / "go.sh"
        path.write_text("#!/bin/sh\necho hi\n")
        _, meta = self.launch(path, steps="wait:200,run,wait:300", autosave=False)
        line = self.run_line(meta)
        self.assertTrue(line.startswith("@run [/bin/sh ./'go.sh'] button ran in "), line)
        command = Path(line.rsplit(" via ", 1)[1])
        self.assertEqual(command.read_text().splitlines()[1], f"cd '{self.folder}' || exit")
        self.assertTrue(os.access(command, os.X_OK))
        text, meta = self.launch(path, steps="goto:2:1,type:# ,run,wait:300", autosave=False)
        self.assertEqual(path.read_text(), "#!/bin/sh\n# echo hi\n")   # what runs is what is on the screen
        self.assertIn("[go.sh]", meta)

    def test_a_file_that_is_no_script_offers_nothing(self):
        _, meta = self.launch(steps="wait:200,run,wait:200")
        self.assertEqual(self.run_line(meta), "@run no")

    def test_package_scripts_are_listed_and_picked(self):
        path = self.fixture("package.json", '{"scripts": {"dev": "vite", "test": "vitest"}}')
        (self.folder / "yarn.lock").write_text("")
        _, meta = self.launch(path, steps="wait:200,runpick:2,wait:300")
        line = self.run_line(meta)
        self.assertIn("targets: dev = yarn run 'dev' | test = yarn run 'test'", line)
        self.assertIn("ran in ", line)
        self.assertIn(": yarn run 'test' via ", line)

    def test_makefile_targets_are_listed(self):
        path = self.fixture("Makefile", "CC := cc\nbuild: main.c\n\t$(CC) main.c\ntest:\n\t./a.out\n")
        _, meta = self.launch(path, steps="wait:200")
        self.assertIn("targets: build = make 'build' | test = make 'test'", self.run_line(meta))


class SessionTests(AppTestCase):
    """What was open comes back when Modest starts with nothing to open."""

    def state(self, **values):
        # (a state file is read whole or not at all: the lists are always there)
        (self.work / "state.json").write_text(json.dumps({"files": [], "folders": [], **values}))

    def test_tabs_folder_and_caret_come_back(self):
        self.state(lastFolder=str(self.folder), lastFile=str(self.second), tabs=[str(self.first), str(self.second)],
                   folders=[str(self.folder)], files=[{"path": str(self.second), "line": 0, "column": 4, "top": 0}])
        text, meta = self.launch(welcome=True, steps="wait:400")
        self.assertEqual(text, self.second.read_text())
        self.assertIn("@tabs first.txt | [second.json]", meta)
        self.assertIn("@caret 1:5 ", "@caret " + meta)
        self.assertIn("@folder " + str(self.folder) + "\n", meta)
        self.assertIn("@tree second.json", meta)

    def test_a_background_tab_is_read_when_it_is_shown(self):
        self.state(lastFile=str(self.second), tabs=[str(self.first), str(self.second)])
        text, meta = self.launch(welcome=True, steps="wait:300,tab:1,wait:300")
        self.assertEqual(text, "Alpha beta\r\nalpha\r\n")
        self.assertIn("@tabs [first.txt] | second.json", meta)

    def test_a_setting_on_the_command_line_is_not_a_file_to_open(self):
        self.state(lastFile=str(self.second), tabs=[str(self.second)])
        text, meta = self.launch(welcome=True, steps="wait:300", args=("-statusBar", "YES"))
        self.assertEqual(text, self.second.read_text())
        self.assertIn("@tabs [second.json]", meta)

    def test_a_file_that_is_gone_does_not_stop_the_others(self):
        gone = self.folder / "gone.txt"
        self.state(lastFile=str(self.second), tabs=[str(gone), str(self.second)])
        text, meta = self.launch(welcome=True, steps="wait:300")
        self.assertEqual(text, self.second.read_text())
        self.assertIn("[second.json]", meta)

    def test_with_nothing_remembered_the_first_screen_is_shown(self):
        self.state(folders=[str(self.folder)])
        _, meta = self.launch(welcome=True, steps="wait:200")
        self.assertIn("@welcome folders: project", meta)
        self.assertIn("@tabs \n", meta)


class TreeHeadTests(AppTestCase):
    """The row above the tree, the changed-files mode and the folder taken as the root."""

    def head(self, meta):
        return next(l for l in meta.splitlines() if l.startswith("@treehead "))

    def git(self, *args):
        subprocess.run(["git", "-c", "user.email=t@example.com", "-c", "user.name=t", *args], cwd=self.folder, check=True, capture_output=True)

    def test_changed_files_button_is_dimmed_outside_a_repository(self):
        _, meta = self.launch(steps=f"open:{self.folder},wait:400")
        self.assertEqual(self.head(meta), f"@treehead {self.folder}  dimmed: changes")

    def test_up_offers_the_way_back_and_back_takes_it(self):
        sub = self.fixture("src/lib.txt", "ok").parent
        _, meta = self.launch(steps=f"open:{sub},wait:400,folderup,wait:400")
        self.assertEqual(self.head(meta), f"@treehead {self.folder}  back: src  dimmed: changes")
        _, meta = self.launch(steps=f"open:{sub},wait:400,folderup,wait:400,folderback,wait:400")
        self.assertEqual(self.head(meta), f"@treehead {sub}  dimmed: changes")
        _, meta = self.launch(steps=f"open:{sub},wait:400,folderup,wait:400,press:a,wait:300", autosave=False)
        self.assertEqual(self.head(meta), f"@treehead {self.folder}  dimmed: changes")   # any key forgets the way back

    def test_a_folder_becomes_the_root(self):
        self.fixture("src/lib.txt", "ok")
        _, meta = self.launch(steps=f"open:{self.folder},wait:400,treedo:root:src,wait:400")
        self.assertIn(f"@folder {self.folder / 'src'}\n", meta)
        self.assertIn("@tree lib.txt", meta)
        self.assertNotIn("@tree first.txt", meta)

    def test_changed_only_lists_what_differs_from_head_with_its_folders_open(self):
        self.fixture("src/deep/old.txt", "old\n")
        self.fixture("src/same.txt", "same\n")
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-qm", "init")
        self.fixture("src/deep/old.txt", "changed\n")
        self.fixture("src/deep/new.txt", "new\n")
        _, meta = self.launch(steps=f"open:{self.folder},wait:500,treedo:changed,wait:600", args=("-treeCompactFolders", "NO"))
        rows = [l[6:].strip().split("  ")[0] for l in meta.splitlines() if l.startswith("@tree ")]
        self.assertEqual(rows, ["src/", "deep/", "new.txt", "old.txt"])
        self.assertEqual(self.head(meta), f"@treehead {self.folder}")   # nothing dimmed in a repository
        self.assertIn("new.txt  4 B  [?]", meta)
        self.assertIn("old.txt  8 B  [M]", meta)
        _, meta = self.launch(steps=f"open:{self.folder},wait:500,treedo:changed,wait:500,treedo:changed,wait:500",
                              args=("-treeCompactFolders", "NO"))
        self.assertIn("@tree first.txt", meta)   # switched off: everything again


class AliasTests(AppTestCase):
    def test_yaml_alias_leads_to_its_anchor(self):
        path = self.fixture("pipeline.yml", "base: &base\n  a: 1\nuse:\n  <<: *base\nagain: *base\n")
        _, meta = self.launch(path, steps="wait:300,decl:4:8,wait:600")
        self.assertTrue(meta.startswith("1:7 "), meta[:40])
        _, meta = self.launch(path, steps="wait:300,hover:5:9,wait:600")
        self.assertIn("@link 5:8-12 -> pipeline.yml:1", meta)



class QuestionTests(AppTestCase):
    """The questions Modest asks before it loses or overwrites something. A test run shows none of them: each takes
    the next answer of MODEST_ANSWER, and with none left it is a no."""

    def asked(self, meta):
        return [l[7:] for l in meta.splitlines() if l.startswith("@asked ")]

    def test_closing_an_unsaved_tab_asks_and_cancel_keeps_it(self):
        text, meta = self.launch(steps=f"open:{self.second},tab:1,type:Z,closetab,wait:200", autosave=False)
        self.assertEqual(self.asked(meta), ["Do you want to save the changes made to first.txt? [Save | Don't Save] -> no"])
        self.assertEqual(text, "ZAlpha beta\r\nalpha\r\n")
        self.assertIn("@tabs [•first.txt] | second.json", meta)

    def test_closing_an_unsaved_tab_saves_it_when_told_to(self):
        path = self.fixture("note.txt", "note\n")
        text, meta = self.launch(path, steps=f"open:{self.second},tab:1,type:Z,closetab,wait:200", autosave=False, MODEST_ANSWER="Save")
        self.assertEqual(self.asked(meta), ["Do you want to save the changes made to note.txt? [Save | Don't Save] -> Save"])
        self.assertEqual(path.read_text(), "Znote\n")
        self.assertIn("@tabs [second.json]", meta)

    def test_closing_an_unsaved_tab_drops_the_changes_when_told_to(self):
        path = self.fixture("note.txt", "note\n")
        _, meta = self.launch(path, steps=f"open:{self.second},tab:1,type:Z,closetab,wait:200", autosave=False, MODEST_ANSWER="Don't Save")
        self.assertEqual(path.read_text(), "note\n")
        self.assertIn("@tabs [second.json]", meta)

    def test_a_saved_tab_closes_without_a_question(self):
        _, meta = self.launch(steps=f"open:{self.second},tab:1,closetab,wait:200", autosave=False)
        self.assertEqual(self.asked(meta), [])
        self.assertIn("@tabs [second.json]", meta)

    def test_closing_several_tabs_stops_at_the_first_no(self):
        one, two = self.fixture("one.txt", "1\n"), self.fixture("two.txt", "2\n")
        steps = f"open:{two},type:B,tab:1,type:A,tabmenu:1:Close All Tabs,wait:300"
        _, meta = self.launch(one, steps=steps, autosave=False, MODEST_ANSWER="Don't Save")
        asked = self.asked(meta)
        self.assertEqual(len(asked), 2, asked)
        self.assertTrue(asked[0].endswith("-> Don't Save") and asked[1].endswith("-> no"), asked)
        self.assertEqual((one.read_text(), two.read_text()), ("1\n", "2\n"))
        self.assertEqual(meta.count("•"), 1)   # the one that was not answered is still open and unsaved

    def test_reload_from_disk_asks_before_dropping_edits(self):
        path = self.fixture("note.txt", "note\n")
        text, meta = self.launch(path, steps="type:Z,revert,wait:200", autosave=False)
        self.assertEqual(self.asked(meta), ["Reload note.txt from disk? [Reload] -> no"])
        self.assertEqual(text, "Znote\n")
        text, meta = self.launch(path, steps="type:Z,revert,wait:200", autosave=False, MODEST_ANSWER="Reload")
        self.assertEqual(text, "note\n")
        self.assertIn("@tabs [note.txt]", meta)
        text, meta = self.launch(path, steps="revert,wait:200", autosave=False)
        self.assertEqual(self.asked(meta), [])   # nothing to lose, nothing to ask

    def test_reopen_with_encoding_asks_before_dropping_edits(self):
        path = self.folder / "cyr.txt"
        path.write_bytes("Привет\n".encode("cp1251"))
        text, meta = self.launch(path, steps="type:Z,reopen:UTF-16LE,wait:200", autosave=False)
        self.assertEqual(len(self.asked(meta)), 1)
        self.assertTrue(self.asked(meta)[0].endswith("[Reopen] -> no"))
        self.assertEqual(text, "ZПривет\n")
        self.assertIn("@encoding windows-1251", meta)
        _, meta = self.launch(path, steps="type:Z,reopen:UTF-16LE,wait:200", autosave=False, MODEST_ANSWER="Reopen")
        self.assertIn("@encoding UTF-16LE", meta)
        self.assertEqual(path.read_bytes(), "Привет\n".encode("cp1251"))

    def test_a_character_the_encoding_lacks_is_saved_as_utf8_only_on_yes(self):
        path = self.folder / "cyr.txt"
        path.write_bytes("Привет\n".encode("cp1251"))
        text, meta = self.launch(path, steps="goto:1:1,type:東,save,wait:300", autosave=False)
        self.assertTrue(self.asked(meta)[0].endswith("[Save in UTF-8] -> no"), self.asked(meta))
        self.assertEqual(path.read_bytes(), "Привет\n".encode("cp1251"))
        text, meta = self.launch(path, steps="goto:1:1,type:東,save,wait:300", autosave=False, MODEST_ANSWER="Save in UTF-8")
        self.assertEqual(path.read_bytes(), "東Привет\n".encode("utf-8"))
        self.assertIn("@encoding UTF-8", meta)

    def test_converting_to_an_encoding_that_lacks_a_character_is_refused(self):
        path = self.fixture("note.txt", "東京\n")
        _, meta = self.launch(path, steps="convert:windows-1251,wait:300", autosave=False)
        self.assertTrue(self.asked(meta)[0].endswith("[OK] -> no"), self.asked(meta))
        self.assertIn("@encoding UTF-8", meta)
        self.assertEqual(path.read_text(), "東京\n")

    def test_go_to_line_takes_what_is_typed(self):
        path = self.fixture("lines.txt", "one\ntwo\nthree\n")
        _, meta = self.launch(path, steps="goToLine,wait:200")
        self.assertTrue(meta.startswith("1:1 "), meta[:20])   # cancelled: the caret stays
        _, meta = self.launch(path, steps="goToLine,wait:200", MODEST_ANSWER="=3:2")
        self.assertTrue(meta.startswith("3:2 "), meta[:20])
        self.assertEqual(self.asked(meta), ["Go to Line:Column [Go] -> Go 3:2"])

    def test_trash_asks_and_no_keeps_the_file_and_its_tab(self):
        path = self.fixture("doomed.txt", "keep me\n")
        _, meta = self.launch(path, steps=f"open:{self.folder},wait:400,treedo:asktrash:doomed.txt,wait:300", autosave=False)
        self.assertEqual(len(self.asked(meta)), 1)
        self.assertIn("doomed.txt", self.asked(meta)[0])
        self.assertTrue(self.asked(meta)[0].endswith("[Move to Trash] -> no"))
        self.assertTrue(path.exists())
        self.assertIn("[doomed.txt]", meta)

    def test_deleting_table_rows_from_the_keyboard_asks(self):
        path = self.folder / "t.csv"
        path.write_bytes(b"id,name\n1,Eagle\n2,Lake\n")
        _, meta = self.launch(path, steps="wait:300,tablerow:ask:1,wait:300", args=("-renderMarkdown", "YES"), autosave=False)
        self.assertEqual(len(self.asked(meta)), 1)
        self.assertIn("@table 2 rows", meta)
        answer = self.asked(meta)[0].split("[")[1].split("]")[0]
        text, meta = self.launch(path, steps="wait:300,tablerow:ask:1,wait:300", args=("-renderMarkdown", "YES"),
                                 autosave=False, MODEST_ANSWER=answer)
        self.assertEqual(text, "id,name\n2,Lake\n")


class GuideTests(AppTestCase):
    """The line down a block: between the brackets the caret stands by, or under the caret's line where indentation makes the blocks."""
    YAML = ("definitions:\n  steps:\n    - step: &one\n        name: One\n        script:\n          - echo 1\n\n"
            "    - step: &two\n        name: Two\n\nother: 1\n")

    def guide(self, path, at):
        _, meta = self.launch(path, steps=f"wait:300,goto:{at},wait:300", MODEST_SNAPSHOT=str(self.work / "frame.png"))
        return next(l for l in meta.splitlines() if l.startswith("@guide"))[7:]

    def test_yaml_block_under_the_carets_line(self):
        path = self.fixture("pipelines.yml", self.YAML)
        self.assertEqual(self.guide(path, "3:7"), "lines 4...6 column 5")     # a list item: under its dash, blank lines after it left out
        self.assertEqual(self.guide(path, "5:12"), "lines 6...6 column 9")    # a key with a list under it
        self.assertEqual(self.guide(path, "1:1"), "lines 2...9 column 1")     # the top key, down to the next key at its level
        self.assertEqual(self.guide(path, "4:10"), "")                        # a key with a value: nothing under it
        self.assertEqual(self.guide(path, "7:1"), "")                         # an empty line

    def test_python_block_under_the_carets_line(self):
        path = self.fixture("tool.py", "def f(x):\n    if x:\n        return 1\n    return 0\n\nprint(f(1))\n")
        self.assertEqual(self.guide(path, "1:1"), "lines 2...4 column 1")
        self.assertEqual(self.guide(path, "2:6"), "lines 3...3 column 5")
        self.assertEqual(self.guide(path, "6:1"), "")

    def marks(self, path, at):
        _, meta = self.launch(path, steps=f"wait:300,goto:{at},wait:300", MODEST_SNAPSHOT=str(self.work / "frame.png"))
        line = lambda name: next(l for l in meta.splitlines() if l.startswith("@" + name))[len(name) + 2:]
        return line("guide"), line("pair")

    XML = ('<scheme name="Default" version="173">\n  <JavaSettings>\n    <option name="A" value="999" />\n'
           '    <option name="B">\n      <value />\n    </option>\n  </JavaSettings>\n</scheme>\n')

    def test_xml_tag_and_its_partner_are_marked_with_the_guide_between(self):
        path = self.fixture("scheme.xml", self.XML)
        inside = ("lines 3...6 column 3", "2:4-16 7:5-17")
        self.assertEqual(self.marks(path, "2:6"), inside)                     # in the opening tag's name
        self.assertEqual(self.marks(path, "7:9"), inside)                     # in the closing tag: the same pair
        self.assertEqual(self.marks(path, "1:20"), ("lines 2...7 column 1", "1:2-8 8:3-9"))   # among the attributes
        self.assertEqual(self.marks(path, "4:8"), ("lines 5...5 column 5", "4:6-12 6:7-13"))
        self.assertEqual(self.marks(path, "3:10"), ("", ""))                  # a tag that closes itself has no partner
        self.assertEqual(self.marks(path, "5:8"), ("", ""))

    def test_xml_line_that_closes_a_block_shows_it_from_its_indentation_too(self):
        path = self.fixture("scheme.xml", self.XML)
        self.assertEqual(self.marks(path, "6:1"), ("lines 5...5 column 5", ""))   # before the tag: no tag under the caret

    def test_xml_that_is_not_indented_still_pairs_its_tags(self):
        path = self.fixture("flat.xml", "<a>\n<b>\n<c/>\n</b>\n</a>\n")
        self.assertEqual(self.marks(path, "2:2"), ("lines 3...3 column 1", "2:2-3 4:3-4"))

    def test_html_tags_pair_on_one_line_and_over_lines(self):
        path = self.fixture("page.html", "<html>\n  <body>\n    <p>text</p>\n    <div>\n      <b>x</b>\n    </div>\n  </body>\n</html>\n")
        self.assertEqual(self.marks(path, "4:7"), ("lines 5...5 column 5", "4:6-9 6:7-10"))
        self.assertEqual(self.marks(path, "3:6"), ("", "3:6-7 3:14-15"))      # both on one line: marked, nothing to draw between

    def test_brace_languages_open_a_block_on_a_line_that_ends_with_the_bracket(self):
        path = self.fixture("code.swift", "func f() {\n    if x {\n        a()\n    }\n    return\n}\nlet y = call(a,\n             b)\n")
        self.assertEqual(self.marks(path, "1:3"), ("lines 2...5 column 1", ""))          # anywhere on the opening line
        self.assertEqual(self.marks(path, "4:1"), ("lines 3...3 column 5", ""))          # and on the line of the closing brace
        self.assertEqual(self.marks(path, "4:5"), ("lines 3...3 column 5", "2:10 4:5"))  # by the brace itself: the pair as well
        self.assertEqual(self.marks(path, "5:6"), ("", ""))
        self.assertEqual(self.marks(path, "7:3"), ("", ""))                              # a statement going on is no block
        path = self.fixture("style.css", "a {\n  color: red;\n  margin: 0;\n}\n")
        self.assertEqual(self.marks(path, "1:1"), ("lines 2...3 column 1", ""))

    def test_ruby_block_ends_with_its_word(self):
        path = self.fixture("tool.rb", "def f(x)\n  if x\n    1\n  end\nend\n\nputs f(1)\n")
        self.assertEqual(self.marks(path, "1:2"), ("lines 2...4 column 1", ""))
        self.assertEqual(self.marks(path, "4:4"), ("lines 3...3 column 3", ""))
        self.assertEqual(self.marks(path, "7:1"), ("", ""))

    def test_prose_and_flat_files_have_no_guide(self):
        self.assertEqual(self.marks(self.fixture("notes.md", "- a\n  - b\n  - c\n"), "1:1"), ("", ""))
        self.assertEqual(self.marks(self.fixture("notes.txt", "one\n    two\n"), "1:1"), ("", ""))
        self.assertEqual(self.marks(self.fixture("conf.toml", "[a]\nx = 1\ny = 2\n"), "2:1"), ("", ""))

    def test_json_block_between_the_brackets(self):
        path = self.fixture("data.json", '{\n  "a": {\n    "b": 1,\n    "c": 2\n  }\n}\n')
        self.assertEqual(self.guide(path, "2:8"), "lines 3...4 column 3")
        self.assertEqual(self.guide(path, "3:6"), "")   # not by a bracket


class FindStripTests(AppTestCase):
    """Find in the file: what the strip takes as its query, what its counter says, and that closing it ends the search."""

    def find(self, meta):
        return next(l for l in meta.splitlines() if l.startswith("@find "))[6:]

    def test_counter_says_which_match_of_how_many(self):
        _, meta = self.launch(MODEST_FIND="alpha")
        self.assertEqual(self.find(meta), "alpha | 1/2")
        _, meta = self.launch(steps="wait:100,findNext", MODEST_FIND="alpha")
        self.assertEqual(self.find(meta), "alpha | 2/2")
        self.assertTrue(meta.startswith("2:"), meta[:20])
        _, meta = self.launch(steps="wait:100,findNext,findNext", MODEST_FIND="alpha")
        self.assertEqual(self.find(meta), "alpha | 1/2")          # round to the first again
        _, meta = self.launch(steps="wait:100,findPrevious", MODEST_FIND="alpha")
        self.assertEqual(self.find(meta), "alpha | 2/2")          # and backwards from the first to the last

    def test_options_narrow_the_matches(self):
        _, meta = self.launch(steps="wait:100,matchCase", MODEST_FIND="alpha")
        self.assertEqual(self.find(meta), "alpha | 1/1 | matchCase")
        path = self.fixture("words.txt", "cat concat cat.\n")
        _, meta = self.launch(path, steps="wait:100,words", MODEST_FIND="cat")
        self.assertEqual(self.find(meta), "cat | 1/2 | words")
        _, meta = self.launch(path, steps="wait:100,regex", MODEST_FIND="c.t")
        self.assertRegex(self.find(meta), r"^c\.t \| [123]/3 \| regex$")   # "cat", "cat" inside "concat", "cat"

    def test_nothing_found_and_a_bad_pattern_are_said(self):
        _, meta = self.launch(MODEST_FIND="zebra")
        self.assertEqual(self.find(meta), "zebra | 0 results | red")
        _, meta = self.launch(steps="wait:100,regex", MODEST_FIND="(")
        self.assertIn("Bad pattern", self.find(meta))
        _, meta = self.launch(steps="find,wait:100")
        self.assertEqual(self.find(meta), " | ")                  # open and empty: nothing to count

    def test_a_selection_on_one_line_becomes_the_query(self):
        text, meta = self.launch(steps="do:moveWordRightAndModifySelection:,find,wait:100")
        self.assertEqual(self.find(meta), "Alpha | 1/2")
        self.assertEqual(text, "Alpha beta\r\nalpha\r\n")

    def test_a_selection_over_lines_is_neither_the_query_nor_a_limit(self):
        _, meta = self.launch(steps="do:moveDownAndModifySelection:,find,findtype:alpha,wait:100")
        self.assertRegex(self.find(meta), r"^alpha \| [12]/2$")    # the whole file is searched

    def test_replace_opens_the_same_strip_with_its_field(self):
        _, meta = self.launch(steps="replace,findtype:alpha,wait:100")
        self.assertEqual(self.find(meta), "alpha | 1/2 | replace")

    def test_closing_the_strip_ends_the_search(self):
        _, meta = self.launch(steps="find,findtype:alpha,wait:100,esc,wait:100")
        self.assertEqual(self.find(meta), "off")
        # Opened again with nothing selected, the old query is not kept; with the found word still selected, it is the query.
        _, meta = self.launch(steps="find,findtype:alpha,wait:100,esc,wait:100,do:moveLeft:,find,wait:100")
        self.assertEqual(self.find(meta), " | ")
        _, meta = self.launch(steps="find,findtype:alpha,wait:100,esc,wait:100,find,wait:100")
        self.assertTrue(self.find(meta).startswith("alpha | "), self.find(meta))


if __name__ == "__main__":
    unittest.main()
