#!/usr/bin/env python3
"""Exercise the built application through its background test hooks."""
import codecs
import http.server
import json
import os
from pathlib import Path
import sqlite3
import struct
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.request
import zlib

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
                if ext == "html":
                    self.assertIn("@html off", meta)
                    self.assertIn("@render button", meta)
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

    def test_compact_tree_peeks_without_listing_file_only_children(self):
        self.fixture("Work/single/only.swift", "")
        self.fixture("Work/nested/sub/only.swift", "")
        _, meta = self.launch(steps=f"open:{self.folder},wait:450,treedo:disclose:Work,wait:400",
                              args=("-treeCompactFolders", "YES"), MODEST_TRACE="tree")
        self.assertIn("@tree   single/", meta)
        self.assertIn("@tree   nested/sub/", meta)
        listed = {Path(line.split(" ms  tree list ", 1)[1]).resolve()
                  for line in self.trace.decode(errors="replace").splitlines() if " ms  tree list " in line}
        self.assertIn((self.folder / "Work").resolve(), listed)
        self.assertNotIn((self.folder / "Work/single").resolve(), listed)
        self.assertNotIn((self.folder / "Work/nested/sub").resolve(), listed)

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
        general, editor, keymap, icons, about = [self.work / f"{name}.png" for name in ("general", "editor", "keymap", "icons", "about")]
        self.launch(MODEST_SETTINGS=str(general), MODEST_ICONS=str(icons))
        self.launch(MODEST_SETTINGS=str(editor), MODEST_SETTINGS_ROW="1")
        self.launch(steps="about", MODEST_SETTINGS=str(keymap), MODEST_SETTINGS_ROW="2", MODEST_ABOUT=str(about))
        for path in (general, editor, keymap, icons, about):
            self.assertTrue(path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), path)
        self.assertEqual(len({path.read_bytes() for path in (general, editor, keymap)}), 3)


class DocumentTests(AppTestCase):
    def external_edit(self, path, change, after="wait:550", before="goto:1:1,type:X", idle="0.35", answers="", args=()):
        dump = self.work / "conflict.dump"
        trace = self.work / "conflict.trace"
        env = {k: v for k, v in os.environ.items() if not k.startswith("MODEST_")}
        env.update(MODEST_DUMP=str(dump), MODEST_STATE=str(self.work / "state.json"),
                   MODEST_TRACE="1", MODEST_AUTOSAVE=idle, MODEST_ANSWER=answers,
                   MODEST_DO=f"{before},profile,wait:200,checkdisk,{after}")
        # Wait until the edit has actually reached the buffer before changing the file.
        with trace.open("wb") as log, subprocess.Popen(
                [APP, path, *args, "-autosave", "YES"], env=env, cwd=self.work, stderr=log) as process:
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

    def test_replacement_after_launch_read_cannot_be_overwritten_with_old_text(self):
        path = self.fixture("initial.txt", "first")
        replacement = self.fixture("replacement.txt", "other")
        dump, trace = self.work / "startup.dump", self.work / "startup.trace"
        env = {k: v for k, v in os.environ.items() if not k.startswith("MODEST_")}
        env.update(MODEST_DUMP=str(dump), MODEST_STATE=str(self.work / "state.json"),
                   MODEST_TRACE="open-barrier", MODEST_AUTOSAVE="0.35",
                   MODEST_DO="checkdisk,wait:300,goto:1:1,type:EDIT,wait:900")
        with trace.open("wb") as log, subprocess.Popen(
                [APP, path, "-autosave", "YES"], cwd=self.work, env=env, stdin=subprocess.PIPE, stderr=log) as process:
            try:
                deadline = time.monotonic() + 10
                while b"ms  snapshot ready" not in trace.read_bytes():
                    self.assertIsNone(process.poll())
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(0.01)
                os.replace(replacement, path)
                process.communicate(input=b"1", timeout=15)
                self.assertEqual(process.returncode, 0)
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=5)
        self.assertTrue(dump.read_text().startswith("EDITother\n@caret "))
        self.assertEqual(path.read_bytes(), b"EDITother")

    def test_rename_during_staged_load_keeps_the_tail_and_allows_saving(self):
        source = ("a" * 100 + "\n") * 11000 + "tail 🚀"
        path = self.fixture("loading.txt", source)
        # Both steps run on the main queue before it can apply the decoded tail.
        steps = (f"open:{path},expect:loading,tabrename:2=renamed.txt,wait:loaded,"
                 "do:moveToEndOfDocument:,type:!,save")
        text, meta = self.launch(steps=steps, autosave=False)
        self.assertFalse(path.exists())
        self.assertIn("[renamed.txt]", meta)
        self.assertEqual(text, source + "!")
        self.assertEqual((self.folder / "renamed.txt").read_text(), source + "!")

    def test_autosave_preserves_same_size_external_edit_with_original_mtime(self):
        def replace_in_place(file):
            before = file.stat()
            file.write_bytes(b"other")
            os.utime(file, ns=(before.st_atime_ns, before.st_mtime_ns))
            self.assertEqual(before.st_ino, file.stat().st_ino)

        path = self.fixture("same.txt", "first")
        dump = self.external_edit(path, replace_in_place, after="wait:750,autosave,wait:300", idle="0.5")
        self.assertTrue(dump.startswith("Xfirst\n@caret "))
        self.assertIn("has changed on disk", dump)
        self.assertEqual(path.read_bytes(), b"other")

    def test_failed_reload_preserves_dirty_text_and_close_prompt(self):
        for command, answer in [("revert", "Reload"), ("reopen:UTF-16LE", "Reopen")]:
            path = self.fixture("gone.txt", "old")
            dump = self.external_edit(path, Path.unlink, after=command + ",closetab", answers=answer, idle="60")
            self.assertTrue(dump.startswith("Xold\n@caret "))
            self.assertIn("Do you want to save the changes made to gone.txt?", dump)
            self.assertFalse(path.exists())

    def test_changed_html_script_needs_new_permission(self):
        path = self.fixture("demo.html", '<title>Static</title><script src="asset.js"></script>')
        script = self.fixture("asset.js", 'document.title="First"')
        before = f"wait:html,htmloption:javascript,wait:html,open:{self.second}"
        dump = self.external_edit(path, lambda _: script.write_text('document.title="Second"'),
                                  before=before, after="tab:1,wait:html,wait:300", args=("-renderMarkdown", "YES"))
        self.assertIn("@html Static\n", dump)

    def test_external_html_replacement_revokes_javascript(self):
        path = self.fixture("agent.html", "<title>First</title><script>document.title='Running'</script>")
        new = "<title>Second</title><script>document.title='Unexpected'</script>"
        dump = self.external_edit(path, lambda p: p.write_text(new), before="wait:html,htmloption:javascript,wait:html",
                                  after="wait:400,wait:html", args=("-renderMarkdown", "YES"))
        self.assertIn("@html Second\n", dump)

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

    def test_typing_into_a_selection_previews_cancels_and_commits_together(self):
        source = "id,name,region,tag\n1,Alpha,West,w\n2,Beta,East,e\n3,Gamma,North,n\n"
        path = self.fixture("fill.csv", source)
        steps = "wait:300,cellgo:1:2,cellgo:2:3:+,press:a,wait:100,press:b,wait:150"
        text, meta = self.launch(path, steps=steps + ",press:escape,wait:250", args=self.RENDER)
        self.assertIn("at 2:3 from 1:2", self.line(meta, "table"))
        self.assertEqual(text, source)
        steps += ",press:return,wait:450"
        text, _ = self.launch(path, steps=steps, args=self.RENDER)
        self.assertEqual(text, "id,name,region,tag\n1,ab,ab,w\n2,ab,ab,e\n3,Gamma,North,n\n")
        self.assertEqual(path.read_text(), text)
        path.write_text(source)
        text, _ = self.launch(path, steps=steps + ",undo,wait:450", args=self.RENDER)
        self.assertEqual(text, source)
        self.assertEqual(path.read_text(), source)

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

    def test_format_menu_reinterprets_only_this_tab_without_rewriting_it(self):
        path = self.fixture("pipes.tsv", "id|name\n1|'A|B'\n")
        original = path.read_bytes()
        steps = "wait:300,tableformat:pipe,tableformat:single"
        other = self.fixture("other.tsv", "id\tname\n2\tC\n")
        _, meta = self.launch(path, steps=steps + f",open:{other},wait:200", args=self.RENDER)
        self.assertIn("2 columns [id · name] at 1:1 top 1 | 2: 2 · C", self.line(meta, "table"))
        _, meta = self.launch(path, steps=steps + f",open:{other},wait:200,tab:1,wait:200", args=self.RENDER)
        self.assertIn("2 columns [id · name] at 1:1 top 1 | 2: 1 · A|B", self.line(meta, "table"))
        _, meta = self.launch(path, steps=steps + ",tableformat:none", args=self.RENDER)
        self.assertIn("3 columns", self.line(meta, "table"))
        _, meta = self.launch(path, steps=steps + ",tableformat:auto", args=self.RENDER)
        self.assertIn("1 columns [id|name]", self.line(meta, "table"))
        self.assertEqual(path.read_bytes(), original)

    def test_render_button_round_trip_follows_the_sorted_cell(self):
        path = self.fixture("lines.csv", 'id,label,note\n2,"first\nblue","hello, world"\n1,ok,last\n')
        # The launch argument would mask the toolbar toggle. Restore the integration app's own initial mode.
        _, initial = self.launch(path, steps="wait:200")
        off = self.line(initial, "table") == "@table off"
        toggle = "toolbarpress:render,wait:100,"
        steps = "wait:300," + (toggle if off else "") + "tablesort:1,cellgo:2:3," + toggle * 2
        if off:
            steps += "cellgo:1:2," + toggle
        _, meta = self.launch(path, steps=steps)
        self.assertTrue(meta.startswith(("4:3" if off else "3:8") + " selection \n"), meta[:100])
        self.assertIn("@table off" if off else "by 0↑ at 2:3 ", self.line(meta, "table"))

    def test_csv_multiple_sort_keys_and_hidden_column(self):
        path = self.folder / "multiple.csv"
        data = "id,state,amount\n1,B,20\n2,A,5\n3,B,20\n4,A,15\n5,B,3\n"
        path.write_text(data)
        steps = "wait:300,tablesort:2,tablesort:3:+,tablesort:3:+,tablecol:hide:2"
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        table = self.line(meta, "table")
        self.assertIn("by 1↑,2↓ hidden [2]", table)
        self.assertIn("5: 4 · A · 15", table)
        self.assertEqual(path.read_text(), data)

    def test_background_sort_replaces_pending_keys_and_tracks_records(self):
        path = self.folder / "long.tsv"
        data = "id\tgroup\n" + "".join(f"{n}\t{n % 2}\n" for n in range(6000, 0, -1))
        path.write_text(data)
        steps = "wait:300,tablesort:1,tablesort:2,tablesort:1:+,cellgo:1:1,wait:sort"
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        self.assertIn("by 1↑,0↑ at 3000:1", self.line(meta, "table"))
        self.assertIn("6000: 2 · 0", self.line(meta, "table"))
        self.assertEqual(path.read_text(), data)

    def test_scattered_table_clear_updates_the_status_and_autosaves_once_complete(self):
        source = "id,amount\n" + "".join(f"{n},7\n{n + 1000},7\n" for n in range(1000))
        path = self.fixture("payments.csv", source)
        steps = "wait:sort,tablesort:1,wait:sort,cellgo:1:2,cellgo:1000:2:+,tableclear,wait:500"
        text, meta = self.launch(path, steps=steps, args=(*self.RENDER, "-statusBar", "YES"))
        self.assertEqual(text, "id,amount\n" + "".join(f"{n},\n{n + 1000},7\n" for n in range(1000)))
        self.assertEqual(path.read_text(), text)
        self.assertIn("2000:2", self.line(meta, "status"))
        self.assertNotIn("Sum", self.line(meta, "status"))

    def test_return_to_the_sorted_table_keeps_the_selection_and_scroll(self):
        path = self.folder / "long.csv"
        data = "id,name,tag\n" + "".join(f"{n},Lake,tag\n" for n in range(500, 0, -1))
        path.write_text(data)
        steps = "wait:300,tablesort:1,tablecol:hide:2,cellgo:104:1,cellgo:107:3:+,tablescroll:100"
        steps += f",wait:150,open:{self.first},wait:200,tab:1,wait:300"
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        self.assertIn("by 0↑ hidden [2] at 107:3 from 104:1 top 100 | 501: 1", self.line(meta, "table"))
        self.assertEqual(path.read_text(), data)

    def test_multiline_csv_find_edit_save_and_reopen(self):
        path = self.folder / "lines.csv"
        header = '"id,group,number";name;tag\r\n'
        path.write_bytes((header + '2;"🌱 first\r\nsecond";oak\r\n1;last;end\r\n').encode())
        _, meta = self.launch(path, steps="wait:300,tablesort:1,findNext,wait:200",
                              args=self.RENDER, MODEST_FIND="second")
        self.assertIn("2 rows, 3 columns", self.line(meta, "table"))
        self.assertIn("at 2:2 ", self.line(meta, "table"))
        steps = "wait:300,tablesort:1,cell:2:3:elm,cell:2:2:changed,wait:600"
        self.launch(path, steps=steps, args=self.RENDER)
        expected = header + "2;changed;elm\r\n1;last;end\r\n"
        self.assertEqual(path.read_bytes(), expected.encode())
        text, meta = self.launch(path, steps="wait:300", args=self.RENDER)
        self.assertEqual(text, expected)
        self.assertIn("2: 2 · changed · elm | 3: 1 · last · end", self.line(meta, "table"))

    def test_table_after_staged_load_includes_the_last_column(self):
        path = self.folder / "wide.csv"
        data = "a,b\n" + ("1," + "x" * 250 + "\n") * 5000 + '2,"multi\nline",last\n'
        path.write_text(data)
        _, meta = self.launch(path, steps="wait:700,cell:5001:3:changed,wait:700", args=self.RENDER)
        self.assertIn("@table 5001 rows, 3 columns", meta)
        self.assertEqual(path.read_text(), data.replace("last", "changed"))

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

    def test_html_preview_and_source_find_different_text(self):
        source = '<title>Static</title><p class="hidden-markup">Hello <b>HTML</b></p>'
        path = self.fixture("test.HTML", source)
        text, meta = self.launch(path, steps="wait:html", args=self.RENDER, MODEST_FIND="Hello HTML")
        self.assertIn("@render button", meta)
        self.assertEqual(self.line(meta, "html"), "@html Static")
        self.assertNotIn("red", self.line(meta, "find"))
        self.assertEqual(text, source)
        _, meta = self.launch(path, steps="wait:html", args=self.RENDER, MODEST_FIND="hidden-markup")
        self.assertIn("0 results | red", self.line(meta, "find"))
        _, meta = self.launch(path, args=("-renderMarkdown", "NO"), MODEST_FIND="hidden-markup")
        self.assertIn("@html off", meta)
        self.assertIn("@find hidden-markup | 1/1", meta)

    def test_html_preview_follows_tabs_and_ignores_scripts(self):
        first = self.fixture("one.htm", "<title>One</title><script>document.title='Changed'</script>")
        second = self.fixture("two.xhtml", "<title>Two</title>")
        steps = f"open:{second},wait:html,tab:1,wait:html"
        _, meta = self.launch(first, steps=steps, args=self.RENDER)
        self.assertEqual(self.line(meta, "html"), "@html One")
        _, meta = self.launch(first, steps=f"open:{self.second},wait:300", args=self.RENDER)
        self.assertIn("@html off", meta)
        self.assertIn("@render no button", meta)

    def test_html_makes_no_http_requests_even_when_scripts_run(self):
        requests = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                requests.append(self.path)
                self.send_response(204)
                self.end_headers()

            do_POST = do_GET

            def log_message(self, *args):
                pass

        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                host = f"http://127.0.0.1:{server.server_port}"
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                with opener.open(host + "/control", timeout=5) as response:
                    self.assertEqual(response.status, 204)
                self.assertEqual(requests, ["/control"])
                path = self.fixture("network.html", f"""<!doctype html><title>Static</title>
                    <link rel="stylesheet" href="{host}/style.css"><script src="{host}/app.js"></script>
                    <img src="{host}/image.png"><iframe src="{host}/frame"></iframe>
                    <form action="{host}/form" method="post"></form>
                    <script>
                    document.title = "Running";
                    fetch("{host}/fetch").catch(() => document.title = "Blocked");
                    document.forms[0].submit();
                    </script>""")
                for extra, title in [("", "Static"), (",htmloption:javascript,wait:html", "Blocked")]:
                    with self.subTest(title=title):
                        _, meta = self.launch(path, steps="wait:html" + extra + ",wait:450",
                                              args=self.RENDER, autosave=False)
                        self.assertEqual(self.line(meta, "html"), "@html " + title)
                        self.assertEqual(requests, ["/control"])
            finally:
                server.shutdown()
                worker.join()
        self.assertEqual(requests, ["/control"])

    def test_html_javascript_is_opt_in_for_one_open_document(self):
        source = "<title>Static</title><script>document.title='Interactive'</script>"
        first = self.fixture("first.html", source)
        other = self.fixture("other.html", source)
        enable = "wait:html,htmloption:javascript,wait:html"
        for extra, title in [
            ("", "Interactive"),
            (",htmloption:javascript,wait:html", "Static"),
            (f",open:{other},wait:html", "Static"),
            (f",open:{other},wait:html,tab:1,wait:html", "Interactive"),
            (f",open:{other},wait:html,tab:1,closetab,open:{first},wait:html", "Static"),
        ]:
            with self.subTest(extra=extra):
                text, meta = self.launch(first, steps=enable + extra, args=self.RENDER, autosave=False)
                self.assertEqual(self.line(meta, "html"), "@html " + title)
                self.assertEqual(text, source)
                self.assertEqual(first.read_text(), source)

    def test_html_options_apply_together_in_the_current_tab(self):
        source = """<!doctype html><style>p { display: none }</style><p>Text</p>
        <img src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='23' height='45'/%3E">
        <script>window.onload = () => {
            document.title = getComputedStyle(document.querySelector('p')).display + '-' + document.images[0].naturalWidth
        }</script>"""
        page = self.fixture("options.html", source)
        steps = "wait:html,htmloption:javascript,wait:html,htmloption:styles,wait:html,htmloption:images,wait:html"
        for extra, title in [("", "block-0"), (",htmloption:styles,wait:html", "none-0"),
                             (",htmloption:images,wait:html", "block-23")]:
            with self.subTest(extra=extra):
                text, meta = self.launch(page, steps=steps + extra, args=self.RENDER, autosave=False)
                self.assertEqual(self.line(meta, "html"), "@html " + title)
                self.assertEqual(text, source)

    def test_large_html_uses_source_until_preview_is_requested(self):
        source = "<title>Large</title><!--" + "x" * (4 << 20) + "-->"
        path = self.fixture("large.html", source)
        steps = "wait:800,toolbarpress:render,wait:html"
        text, meta = self.launch(path, steps=steps, args=self.RENDER, autosave=False)
        self.assertEqual(self.line(meta, "html"), "@html Large")
        self.assertEqual(text, source)

    def test_html_toolbar_previews_the_unsaved_buffer(self):
        source = "<title>Page</title><script>document.title='Ran'</script>"
        path = self.fixture("draft.html", source)
        _, initial = self.launch(path, autosave=False)
        toggle = "toolbarpress:render,wait:150,"
        start = toggle if self.line(initial, "html") == "@html off" else ""
        enable = "wait:html,htmloption:javascript,wait:html,"
        steps = start + enable + toggle + "goto:1:8,type:Draft," + toggle + "wait:html"
        try:
            text, meta = self.launch(path, steps=steps, autosave=False)
            # Editing the source must revoke permission before the next preview.
            self.assertEqual(self.line(meta, "html"), "@html DraftPage")
            self.assertEqual(text, source.replace("Page", "DraftPage"))
            self.assertEqual(path.read_text(), source)
        finally:
            if start:
                self.launch(path, steps=toggle, autosave=False)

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

    def test_page_find_uses_visible_text_only(self):
        source = ("# **Hello** [world](https://example.test/hidden)\n\n"
                  "A *Hello* `world` &amp; goodbye.\n\n"
                  "| Name | Value |\n|---|---|\n| 🌳 | Hello **world** |\n\n"
                  "```swift\nlet stars = \"**\"\n```\n")
        path = self.fixture("find.md", source)
        text, meta = self.launch(path, steps="wait:300,find,findtype:Hello world,wait:200,findNext", args=self.RENDER)
        self.assertEqual(self.line(meta, "find"), "@find Hello world | 2/3")
        self.assertIn('selected "Hello world"', self.line(meta, "page"))
        self.assertTrue(meta.startswith("1:1 selection \n"), meta[:100])
        self.assertEqual(text, source)
        for query, count in (("hidden", "0 results | red"), ("**", "1/1"), ("world & goodbye", "1/1")):
            with self.subTest(query=query):
                _, meta = self.launch(path, args=self.RENDER, MODEST_FIND=query)
                self.assertEqual(self.line(meta, "find"), f"@find {query} | {count}")
        _, meta = self.launch(path, args=("-renderMarkdown", "NO"), MODEST_FIND="hidden")
        self.assertEqual(self.line(meta, "find"), "@find hidden | 1/1")

    def test_page_find_crosses_wraps_and_scrolls_in_both_directions(self):
        phrase = "Пример " + "длинной строки " * 16 + "🌳 конец"
        path = self.fixture("wrapped.md", phrase + "\n\n" + "Filler.\n\n" * 100 + "**" + phrase + "**\n")
        steps = f"wait:300,find,findtype:{phrase},wait:250,findPrevious"
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        self.assertIn(" | 2/2", self.line(meta, "find"))
        self.assertRegex(self.line(meta, "page"), r'top [1-9]\d*, selected "' + phrase + '"')
        _, meta = self.launch(path, steps=steps + ",findNext", args=self.RENDER)
        self.assertIn(" | 1/2", self.line(meta, "find"))
        self.assertIn(f'selected "{phrase}"', self.line(meta, "page"))

    def test_page_find_options_selection_and_read_only_mode(self):
        source = "# **Alpha**\n\nalpha **Al**phabet ALPHA\n"
        path = self.fixture("options.md", source)
        _, meta = self.launch(path, steps="wait:300,pageselect:1:0:1:5,find,words,matchCase", args=self.RENDER)
        self.assertEqual(self.line(meta, "find"), "@find Alpha | 1/1 | matchCase | words")
        _, meta = self.launch(path, steps="wait:300,find,regex,findtype:(,findtype:Al.ha", args=self.RENDER)
        self.assertEqual(self.line(meta, "find"), "@find Al.ha | 1/4 | regex")
        text, meta = self.launch(path, args=self.RENDER, MODEST_FIND="alpha", MODEST_REPLACE="all")
        self.assertEqual(self.line(meta, "find"), "@find alpha | 1/4")
        self.assertEqual(text, source)
        self.assertEqual(path.read_text(), source)

    def test_a_page_links_the_files_agents_name_and_opens_them_at_the_line(self):
        self.fixture("notes/other.md", "The other.\n")
        self.fixture("src/code.swift", "one\ntwo\nthree three\n")
        path = self.fixture("notes/doc.md", "Read @other.md, `src/code.swift:3:4`, src/code.swift:2 and @missing.md, mail@x.io.\n")
        args = ("-renderMarkdown", "YES")
        _, meta = self.launch(path, steps="wait:400", args=args)
        self.assertIn(" 3 links,", self.line(meta, "page"))                 # the missing one is text
        text, meta = self.launch(path, steps="wait:400,pagelink:1,wait:400", args=args)
        self.assertEqual(text, "The other.\n")
        text, meta = self.launch(path, steps="wait:400,pagelink:2,wait:400", args=args)
        self.assertEqual(text, "one\ntwo\nthree three\n")                  # found in the folder above the page's
        self.assertTrue(meta.startswith("3:4 "), meta[:20])
        _, meta = self.launch(path, steps="wait:400,pagelink:3,wait:400", args=args)
        self.assertTrue(meta.startswith("2:1 "), meta[:20])

    def test_a_page_footnote_leads_to_its_note_and_back_and_a_code_label_is_not_copied(self):
        path = self.folder / "notes.md"
        path.write_text("Said[^a] once.\n\n" + "Filler paragraph.\n\n" * 60 + "```swift\nlet x = 1\n```\n\n[^a]: The note.\n")
        args = ("-renderMarkdown", "YES")
        _, meta = self.launch(path, steps="wait:400,pagelink:1,wait:200", args=args)
        page = self.line(meta, "page")
        self.assertIn("opened #fn-a", page)
        self.assertNotIn("top 0,", page)                                   # down at the page's foot
        _, meta = self.launch(path, steps="wait:400,pagelink:1,wait:200,pagelink:2,wait:200", args=args)
        self.assertRegex(self.line(meta, "page"), r"top [0-9]{1,2}, opened #fnref-a")   # and back up to where it was referred to
        _, meta = self.launch(path, steps="wait:400,pageselect:all,wait:200", args=args)
        chosen = self.line(meta, "page").split("selected ")[1]
        self.assertIn("let x = 1", chosen)
        self.assertNotIn("swift", chosen)                                  # the code's language label is not its text
        self.assertIn("The note.", chosen)

    def test_a_page_tables_cells_are_wrapped_and_never_cut(self):
        long = "Rendered page with tables and highlighted code and a heading outline and links that lead somewhere"
        path = self.folder / "wide.md"
        path.write_text("| Workflow | One | Two | Three |\n|---|---|---|---|\n"
                        f"| Read Markdown documents in the editor | {long} | {long} | {long} |\n| Last | a | b | c |\n")
        _, meta = self.launch(path, steps="wait:400,pageselect:all,wait:200", args=("-renderMarkdown", "YES"))
        page = self.line(meta, "page")
        self.assertNotIn("…", page.split("selected ")[1])
        self.assertIn(f"Read Markdown documents in the editor\\t{long}\\t{long}\\t{long}\\nLast\\ta\\tb\\tc", page)
        self.assertRegex(page, r"\b(1[0-9]|[2-9][0-9]) rows")           # the long cells take several lines each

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
        _, meta = self.launch(path, steps="wait:400", args=(*self.RENDER, "-pageSize", "13.54"))
        self.assertIn("text 13.5 pt", meta)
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
        self.assertEqual(command.read_text().splitlines()[2], f"cd '{self.folder}' || exit")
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

    def test_scrolled_file_restores_with_sidebar_minimap_and_status_bar(self):
        path = self.fixture("topic.ts", "".join(f"const value{i} = {i};\n" for i in range(67)))
        self.state(lastFolder=str(self.folder), lastFile=str(path), tabs=[str(self.first), str(path)],
                   folders=[str(self.folder)], files=[{"path": str(path), "line": 0, "column": 0, "top": 29}])
        text, meta = self.launch(welcome=True, steps="wait:400",
                                 args=("-minimap", "YES", "-statusBar", "YES", "-toolbarInset", "8",
                                       "-softWrap", "NO", "-fontSize", "12", "-windowFrame", "{{40, 40}, {900, 520}}"))
        self.assertEqual(text, path.read_text())
        self.assertIn("@tabs first.txt | [topic.ts]", meta)
        self.assertIn("@folder " + str(self.folder) + "\n", meta)
        self.assertIn("@folds  rows 68 top 30", meta)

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
        return subprocess.run(["git", "-c", "user.email=t@example.com", "-c", "user.name=t", *args],
                              cwd=self.folder, check=True, capture_output=True).stdout

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-qm", message)
        return self.git("rev-parse", "HEAD").decode().strip()[:8]

    def test_moved_file_compares_old_path_and_reveals_changed_imports(self):
        self.git("init", "-q", "-b", "fixture")
        original = "old tests/runtime.ts"
        target = "helpers/new runtime.ts"
        source = ("import { A } from 'a';\nimport { B } from 'old-b';\nimport { C } from 'old-c';\n"
                  "\nexport const x = A + B + C;\n")
        self.fixture(original, source)
        self.commit("First location")
        (self.folder / "helpers").mkdir()
        self.git("mv", original, target)
        path = self.fixture(target, source.replace("old-", "new-"))
        start = f"open:{self.folder},wait:branch,open:{path},wait:500"
        _, state = self.launch(steps=start + ",peek:2")
        self.assertIn(f"@move confirmed {original} -> {target}", state)
        self.assertIn("@changes 2m 3m\n", state)
        self.assertIn("@folds  rows 6", state)
        self.assertIn("@peek lines 2..<4", state)
        self.assertIn("from 'old-b'", state)
        self.assertIn("from 'old-c'", state)
        _, state = self.launch(steps=start + f",open:{self.first},wait:300")
        self.assertNotIn("@move ", state)
        self.assertIn("@changes \n", state)
        self.assertEqual(path.read_text(), source.replace("old-", "new-"))

    def test_pure_rename_keeps_fold_and_shows_move_without_line_changes(self):
        self.git("init", "-q", "-b", "fixture")
        self.fixture("a.ts", "import A from 'a';\nimport B from 'b';\nimport C from 'c';\n")
        self.commit("Initial imports")
        self.git("mv", "a.ts", "b.ts")
        _, state = self.launch(self.folder / "b.ts", steps="wait:500")
        self.assertIn("@move confirmed a.ts -> b.ts", state)
        self.assertIn("No text changes", state)
        self.assertIn("@changes \n", state)
        self.assertIn("@folds 1-3 ", state)

    def test_unstaged_move_requires_similar_content_and_a_unique_source(self):
        self.git("init", "-q", "-b", "fixture")
        source = "first long line\nsecond long line\nthird long line\nfourth long line\nold\n"
        old = self.fixture("old/note.txt", source)
        other = self.fixture("other/note.txt", source)
        self.commit("Two notes")
        old.unlink()
        path = self.fixture("new/note.txt", "unrelated\n")
        steps = f"open:{self.folder},wait:branch,open:{path},wait:500"
        _, state = self.launch(steps=steps)
        self.assertNotIn("@move ", state)
        self.fixture("new/note.txt", source.replace("old", "new"))
        _, state = self.launch(steps=steps)
        self.assertIn("@move possible old/note.txt -> new/note.txt", state)
        self.assertIn("@changes 5m\n", state)
        other.unlink()
        _, state = self.launch(steps=steps)
        self.assertNotIn("@move ", state)
        self.assertIn("@changes \n", state)

    def test_deleted_import_reveals_the_remaining_block_and_old_line(self):
        self.git("init", "-q", "-b", "fixture")
        deleted = "import Gone from 'gone';\n"
        source = "import A from 'a';\n" + deleted + "import B from 'b';\nimport C from 'c';\n"
        self.fixture("a.ts", source)
        self.commit("Four imports")
        path = self.fixture("a.ts", source.replace(deleted, ""))
        _, state = self.launch(path, steps="wait:500,deletion:2,wait:200")
        self.assertIn("@changes 2^\n", state)
        self.assertIn("@folds  rows 4", state)
        self.assertIn("@peek lines 2..<2", state)
        self.assertIn(deleted.strip(), state)

    def test_move_with_reused_source_and_partial_staging_does_not_change_index(self):
        self.git("init", "-q", "-b", "fixture")
        original, target = "old note.txt", "notes/東京 report.txt"
        source = "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\n"
        self.fixture(original, source)
        self.commit("First location")
        (self.folder / "notes").mkdir()
        self.git("mv", original, target)
        self.fixture(original, "a different file\n")
        staged = source.replace("two", "TWO")
        self.fixture(target, staged)
        self.git("add", target)
        path = self.fixture(target, staged.replace("eight", "EIGHT"))
        index = (self.folder / ".git/index").read_bytes()
        steps = f"open:{self.folder},wait:branch,open:{path},wait:500,peek:2"
        _, state = self.launch(steps=steps)
        self.assertIn(f"@move confirmed {original} -> {target}", state)
        self.assertIn("@changes 2m 8m\n", state)
        self.assertIn(" | two | ", state)
        self.assertNotIn("No text changes", state)
        self.assertEqual((self.folder / ".git/index").read_bytes(), index)
        self.assertEqual(path.read_text(), staged.replace("eight", "EIGHT"))
        self.assertEqual((self.folder / original).read_text(), "a different file\n")

    def test_deleted_file_is_absent_in_working_tree_and_readable_in_history(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("removed.txt", "old contents\n")
        self.commit("Initial file")
        path.unlink()
        _, state = self.launch(steps=f"open:{self.folder},wait:branch,treedo:changed,wait:300")
        self.assertNotIn("@tree removed.txt", state)
        self.assertFalse(path.exists())
        deleted = self.commit("Delete file")
        state = self.review_selection(rows="1")
        self.assertIn(f"@review {deleted} D removed.txt", state)
        self.assertIn("@review old contents", state)
        self.assertFalse(path.exists())

    def test_scopes_leave_commit_review_and_reset_the_filter(self):
        self.git("init", "-q", "-b", "fixture")
        sub = self.fixture("src/clean.txt", "clean").parent
        self.commit("First files")
        self.fixture("local.txt", "local")
        scopes = [str(self.folder), str(sub)]
        (self.work / "state.json").write_text(json.dumps({"files": [], "folders": [], "scopes": scopes}))
        history = (f"goto:1:1,type:local,open:{self.folder},wait:branch,treedo:changed,"
                   "commits,wait:history")
        review = history + ",commits:review,wait:patch"
        for start, pick, file in [(review, 2, "clean.txt"), (review, 1, "first.txt"), (history, 2, "clean.txt")]:
            with self.subTest(start=start, pick=pick):
                text, meta = self.launch(steps=start + f",scopepick:{pick},wait:branch,wait:300", autosave=False)
                self.assertIn("@folder " + scopes[pick - 1] + "\n", meta)
                self.assertIn("@tree " + file, meta)
                self.assertIn("@gitfilter false false", meta)
                self.assertNotIn("@review ", meta)
                self.assertNotIn("@commits ", meta)
                marker = " ↗" if pick == 2 else ""
                self.assertIn(f"@tabs [•first.txt{marker}]\n", meta)
                self.assertTrue(text.startswith("localAlpha"))

    def test_git_island_leaves_the_last_row_clear_and_keeps_its_own_height(self):
        folder = f"open:{self.folder},sidebarwidth:230,"
        def bars(steps, status="YES"):
            _, meta = self.launch(steps=folder + steps + ",wait:150", args=("-statusBar", status))
            if "treedo:last" in steps:
                self.assertIn("@island inset 44.0 last clear", meta)
            return next(line for line in meta.splitlines() if line.startswith("@bars "))

        self.assertEqual(bars("wait:250"), "@bars off | 0.0…22.0")
        self.git("init", "-q", "-b", "feature/long-branch-name-in-a-narrow-sidebar")
        for i in range(60):
            self.fixture(f"row-{i}.txt", "test")
        self.commit("First files")
        self.assertEqual(bars("wait:branch", "NO"), "@bars 8.0…36.0 | off")
        self.assertEqual(bars("wait:branch,wait:300,treedo:last"), "@bars 8.0…36.0 | 0.0…22.0")
        review = "wait:branch,commits,wait:history,commits:review,wait:patch"
        self.assertEqual(bars(review), "@bars 8.0…36.0 | 0.0…22.0")
        self.assertEqual(bars(review + ",tab:1"), "@bars 8.0…36.0 | 0.0…22.0")
        self.assertEqual(bars(review + ",treedo:exitreview"), "@bars 8.0…36.0 | 0.0…22.0")

    def test_git_island_resets_when_the_root_changes_within_a_repo(self):
        self.git("init", "-q", "-b", "fixture")
        sub = self.fixture("src/unchanged.txt", "hello").parent
        edit = self.fixture("src/edit.txt", "before")
        self.commit("First files")
        edit.write_text("after")
        start = f"open:{sub},wait:branch,wait:200,treedo:changed,wait:180"
        _, meta = self.launch(steps=start + f",open:{edit},wait:350", autosave=False)
        self.assertIn("@gitfilter true true", meta)
        self.assertNotIn("@tree unchanged.txt", meta)
        for review in ("", ",commits,wait:history,commits:review,wait:patch"):
            with self.subTest(review=review):
                _, meta = self.launch(steps=start + review + ",folderup,wait:branch,wait:250", autosave=False)
                self.assertIn("@tree first.txt", meta)
                self.assertIn("@reference fixture", meta)
                self.assertIn("@gitfilter false false", meta)
                self.assertNotIn("@caption ", meta)

    def test_review_split_context_menu_and_view_share_one_setting(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("a.swift", "let id = 1\nlet old = 2\nlet end = 0\n")
        self.commit("First")
        path.write_text("let id = 1\nlet new = 3\nlet extra = 4\nlet end = 0\n")
        self.fixture("b.txt", "created here\n")
        self.commit("Second")
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch"
        _, state = self.launch(steps=steps, args=("-sideBySide", "NO"))
        self.assertNotIn("@pane ", state)
        self.assertIn("@review let old = 2\n@review let new = 3", state)
        _, state = self.launch(steps=steps + ",review:split,wait:split", args=("-sideBySide", "NO"))
        self.assertIn("@before let old = 2\n@before \n@before let end = 0", state)
        self.assertIn("@after let new = 3\n@after let extra = 4\n@after let end = 0", state)
        _, state = self.launch(steps=steps + ",review:splitView,wait:split,review:next,wait:patch", args=("-sideBySide", "NO"))
        self.assertIn("@after created here", state)
        self.assertIn("@before \n", state)
        for toggle in ["split", "splitLeft", "splitView"]:
            with self.subTest(toggle=toggle):
                _, state = self.launch(steps=steps + ",wait:split,review:" + toggle, args=("-sideBySide", "YES"))
                self.assertNotIn("@pane ", state)
                self.assertIn("@review let old = 2", state)

    def test_review_split_searches_each_change_and_shared_context_once(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("example.txt", "oldVersion\nshared\n")
        self.commit("First")
        path.write_text("newVersion\nshared\n")
        self.commit("Second")
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch,wait:split,find,findtype:"
        # The first row is a deletion, so the left pane starts active. A common match
        # stays in the active pane, including after navigating to an added line.
        for search_steps, query, count, side in [
            ("Version", "Version", "1/2", "before"),
            ("Version,findNext", "Version", "2/2", "after"),
            ("shared", "shared", "1/1", "before"),
            ("newVersion,findtype:shared", "shared", "1/1", "after"),
        ]:
            with self.subTest(search=search_steps):
                _, state = self.launch(steps=steps + search_steps, args=("-sideBySide", "YES"))
                self.assertIn(f"@find {query} | {count}", state)
                self.assertIn(f"@pane {side} top 1 selected {query}", state)
                self.assertEqual(state.count(f"top 1 selected {query}"), 1)

    def test_review_split_aligns_scroll_in_wrapped_and_unwrapped_panes(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("values.txt", "".join(f"before-{i}\n" for i in range(150)))
        self.commit("First")
        path.write_text("".join(f"after-{i} " + "more " * 44 + "\n" for i in range(150)))
        self.commit("Second")
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch,wait:split,review:scroll:65,wait:180"
        for wrap in ["YES", "NO"]:
            with self.subTest(wrap=wrap):
                _, state = self.launch(steps=steps, args=("-sideBySide", "YES", "-softWrap", wrap))
                self.assertIn("@pane before top 65", state)
                self.assertIn("@pane after top 65", state)

    def test_closing_document_tabs_while_reviewing_an_image(self):
        self.git("init", "-q", "-b", "fixture")
        image = self.folder / "render.png"
        image.write_bytes(png(200, 80))
        self.commit("First image")
        image.write_bytes(png(200, 80, lambda x, y: (x, y, 0, 255)))
        commit = self.commit("Update image")
        start = (f"open:{self.second},open:{self.folder},wait:branch,commits,wait:history,commits:review,"
                 "wait:patch,wait:comparison,review:image:split,review:image:zoom:200")
        diff = f"[render.png — {commit}~]"
        for close, remaining in [("1:Close", "second.json | "), ("2:Close", "first.txt | "),
                                 ("3:Close Other Tabs", "")]:
            with self.subTest(close=close):
                _, state = self.launch(steps=start + ",tabmenu:" + close, autosave=False)
                self.assertIn(f"@tabs {remaining}{diff}\n", state)
                self.assertIn("@imagediff Split | 100.00% changed | 200x80 PNG | 200%", state)
                self.assertIn("@picturetools visible", state)
        _, state = self.launch(steps=start + ",tabmenu:3:Close Other Tabs,closetab", autosave=False)
        self.assertIn("@reference fixture\n", state)
        self.assertNotIn("@imagediff", state)
        self.assertIn("@vacant Select a file", state)

    def test_review_image_modes_read_committed_pixels_only(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.folder / "render.png"
        path.write_bytes(png(200, 80))
        self.commit("First image")
        path.write_bytes(png(200, 80, lambda x, y: (200, 60, 40, 255 if x < 100 else 0)))
        self.commit("Make one half transparent")
        path.write_bytes(b"Uncommitted")
        status = self.git("status", "--porcelain")
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch,wait:comparison"
        for action, expected, detail in [
            ("wipe:30", "Wipe | 50.00% changed", "wipe 30"),
            ("split,review:image:zoom:200", "Split | 50.00% changed", "200x80 PNG | 200%"),
            ("overlay,review:image:amount:25", "Overlay | 50.00% changed", "opacity 25"),
            ("diff,review:image:amount:100", "Diff | 0.00% changed", "threshold 100")
        ]:
            with self.subTest(action=action):
                _, state = self.launch(steps=steps + ",review:image:" + action, autosave=False)
                self.assertIn("@imagediff " + expected, state)
                self.assertIn("@picturetools visible", state)
                self.assertIn(detail, state)
        _, state = self.launch(steps=steps + ",toolbarpress:pictureinfo,wait:pictureinfo", autosave=False)
        self.assertIn("@reviewinfo Before: Name = render.png", state)
        self.assertIn("After: Name = render.png", state)
        self.assertEqual(state.count("200 × 80 px"), 2)
        _, state = self.launch(steps=steps + ",treedo:exitreview,wait:200", autosave=False)
        self.assertNotIn("@imagediff", state)
        self.assertIn("@reference fixture\n", state)
        self.assertEqual(self.git("status", "--porcelain"), status)
        self.assertEqual(path.read_bytes(), b"Uncommitted")

    def test_review_single_images_and_broken_blob(self):
        self.git("init", "-q", "-b", "fixture")
        old = self.folder / "a.png"
        old.write_bytes(png(20, 10))
        self.commit("First image")
        old.unlink()
        (self.folder / "b.png").write_bytes(png(31, 23, lambda x, y: (x, y, 0, 255)))
        bad = self.folder / "c.png"
        bad.write_bytes(b"bad\0")
        self.commit("Delete one and add two")
        bad.write_bytes(png(30, 20))
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch"
        _, state = self.launch(steps=steps + ",toolbarpress:pictureinfo,wait:pictureinfo")
        self.assertIn("@imagediff Image | Deleted · 20 × 10", state)
        self.assertIn("@reviewinfo File: Name = a.png", state)
        self.assertIn("20 × 10 px", state)
        (self.folder / "b.png").write_bytes(png(12, 12))
        _, state = self.launch(steps=steps + ",review:next,wait:patch,review:image:zoom:800,toolbarpress:picturefit,"
                              "toolbarpress:picturechess,toolbarpress:picturegrid,toolbarpress:pictureinfo,wait:pictureinfo",
                              args=("-pictureChessboard", "NO", "-pictureGrid", "NO"))
        self.assertIn("@picturetools visible", state)
        self.assertIn("@imagediff Image | Added · 31 × 23 | 31x23 PNG | 100% | fit | chessboard | grid", state)
        self.assertIn("31 × 23 px", state)
        self.assertNotIn("12 × 12 px", state)
        _, state = self.launch(steps=steps + ",review:3,wait:patch")
        self.assertNotIn("@imagediff", state)
        self.assertNotIn("@picturetools", state)
        self.assertIn("@review Binary file", state)

    def test_review_svg_switches_to_searchable_source(self):
        self.git("init", "-q", "-b", "fixture")
        svg = ('<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">'
               '<rect width="100" height="100" fill="red"/></svg>')
        path = self.fixture("art.svg", svg)
        self.commit("Red")
        path.write_text(svg.replace("red", "green"))
        self.commit("Green")
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch,wait:comparison"
        _, state = self.launch(steps=steps + ",review:image:source,find,findtype:green,wait:100")
        self.assertIn("@imagediff Source | 100.00% changed", state)
        self.assertNotIn("@picturetools", state)
        self.assertIn("@find green | 1/1", state)
        _, state = self.launch(steps=steps + ",review:image:source,review:image:split")
        self.assertIn("@imagediff Split | 100.00% changed", state)
        self.assertIn("@picturetools visible", state)

        _, state = self.launch(steps=steps + ",review:image:source,wait:split", args=("-sideBySide", "YES"))
        self.assertIn('@before <svg', state)
        self.assertIn('@after <svg', state)
        _, state = self.launch(steps=steps + ",review:image:source,wait:split,review:image:split", args=("-sideBySide", "YES"))
        self.assertIn("@imagediff Split", state)
        self.assertNotIn("@pane ", state)

    def test_review_image_range_avoids_unselected_changes(self):
        self.git("init", "-q", "-b", "fixture")
        for width in [10, 12, 16, 20]:
            (self.folder / "image.png").write_bytes(png(width, 10))
            self.commit(f"Width {width}")
        state = self.review_selection("1:2", ",wait:comparison")
        self.assertIn("@imagediff Wipe | 40.00% changed | 20x10 PNG", state)
        state = self.review_selection("1:3")
        self.assertNotIn("@imagediff", state)
        self.assertIn("@review Binary file", state)

    def test_review_uses_commit_blobs_and_returns_to_the_edit(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("First version")
        path = self.fixture("a [b].txt", "historical\n")
        self.commit("Create example")
        path.write_text("updated\n")
        commit = self.commit("Update example")
        path.write_text("uncommitted\n")
        status = self.git("status", "--porcelain")
        steps = (f"open:{self.folder},wait:branch,commits,wait:history,commits:{commit},"
                 "wait:history,commits:review,wait:patch")
        _, meta = self.launch(steps=steps, autosave=False)
        self.assertIn("@reference " + commit + "\n", meta)
        self.assertNotIn("@review @@", meta)
        self.assertIn("@review historical\n", meta)
        self.assertIn("@review updated\n", meta)
        self.assertNotIn("uncommitted", meta)
        self.assertNotIn("@commits ", meta)
        text, meta = self.launch(steps="goto:1:1,type:local," + steps + ",press:escape,wait:250", autosave=False)
        self.assertIn("@reference fixture\n", meta)
        self.assertNotIn("@review ", meta)
        self.assertTrue(text.startswith("localAlpha"))
        self.assertEqual(self.git("status", "--porcelain"), status)
        self.assertEqual(path.read_text(), "uncommitted\n")

    def test_review_switches_files_without_reloading_git_objects(self):
        self.git("init", "-q", "-b", "fixture")
        original = self.fixture("old name.swift", "let value = 0\n")
        deleted = self.fixture("b.swift", "let deleted = true\n")
        self.commit("First files")
        original.rename(self.folder / "a.swift")
        deleted.unlink()
        self.fixture("c.swift", "diff --git a/example b/example\nlet value = 3")
        commit = self.commit("Rename, delete and add")
        self.fixture("c.swift", "local edit\n")
        steps = (f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch,"
                 "review:2,wait:patch,review:3,review:1,review:2,review:3,wait:patch")
        _, state = self.launch(steps=steps, MODEST_TRACE="1")
        self.assertIn(f"@reference {commit}\n", state)
        self.assertIn("@review diff --git a/example b/example\n@review let value = 3", state)
        self.assertNotIn("@review let deleted", state)
        self.assertNotIn("@review local edit", state)
        self.assertEqual(self.trace.count(b"git cat-file --batch"), 1)
        self.assertNotIn(b"git cat-file blob", self.trace)
        self.assertNotIn(b"git --literal-pathspecs diff-tree", self.trace)

    def test_review_large_commit_falls_back_to_the_selected_path(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("First files")
        self.fixture("a.txt", "small change\n")
        self.fixture("b.txt", "x" * (2 << 20))
        self.commit("Large patch")
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch"
        _, state = self.launch(steps=steps, MODEST_TRACE="1")
        self.assertIn("@review small change\n", state)
        self.assertIn(b"git --literal-pathspecs diff-tree", self.trace)

    def test_review_tabs_preview_keep_and_exit_from_the_sidebar(self):
        self.git("init", "-q", "-b", "fixture")
        self.fixture("third.txt", "last file\n")
        commit = self.commit("First files")
        start = (f"goto:1:1,type:local,open:{self.folder},wait:500,commits,wait:450,"
                 "commits:review,wait:450,treedo:doubleclick,review:next,review:next,wait:350")
        _, state = self.launch(steps=start, autosave=False)
        self.assertIn(f"@tabs •first.txt | first.txt — {commit} | [third.txt — {commit}~]\n", state)
        self.assertIn("@gitfilter false hidden", state)
        self.assertIn("@review last file", state)
        text, state = self.launch(steps=start + ",tab:1,tab:2,wait:350,type:ignored,tabmenu:2", autosave=False)
        self.assertIn(f"@tabs •first.txt | [first.txt — {commit}] | third.txt — {commit}~", state)
        self.assertIn("@review Alpha beta", state)
        size = len(self.git("show", "HEAD:first.txt"))
        self.assertIn(f"@tree first.txt  {size} B  [A]  <", state)
        self.assertIn("tabmenu 2: Close", self.trace.decode())
        self.assertNotIn("Rename", self.trace.decode())
        self.assertTrue(text.startswith("localAlpha"))
        self.assertNotIn("ignored", text)
        text, state = self.launch(steps=start + ",treedo:exitreview,wait:250", autosave=False)
        self.assertIn("@reference fixture\n", state)
        self.assertIn("@tabs [•first.txt]\n", state)
        self.assertIn("@gitfilter false false", state)
        self.assertNotIn("@caption ", state)
        self.assertNotIn("@review ", state)
        self.assertTrue(text.startswith("localAlpha"))

    def test_review_file_arrows_wrap_in_both_directions(self):
        self.git("init", "-q", "-b", "fixture")
        self.fixture("third.txt", "last file\n")
        self.commit("First files")
        start = f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch"
        _, last = self.launch(steps=start + ",review:prev,wait:patch")
        self.assertIn(" | third.txt | 3/3\n", last)
        self.assertIn("@review last file", last)
        _, first = self.launch(steps=start + ",review:3,review:next,wait:patch")
        self.assertIn(" | first.txt | 1/3\n", first)
        self.assertIn("@review Alpha beta", first)

    def test_review_exit_follows_the_document_selected_during_review(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("First files")
        start = (f"open:{self.folder},open:{self.second},wait:branch,commits,wait:history,"
                 "commits:review,wait:patch,tab:1")
        for return_to_diff in ["", ",tab:3"]:
            with self.subTest(return_to_diff=return_to_diff):
                _, state = self.launch(steps=start + return_to_diff + ",treedo:exitreview,wait:250", autosave=False)
                self.assertIn("@tabs [first.txt] | second.json", state)
                self.assertRegex(state, r"(?m)^@tree first[.]txt .* <$")
                self.assertNotRegex(state, r"(?m)^@tree second[.]json .* <$")

    def test_review_document_tab_and_closing_one_diff_keep_the_review(self):
        self.git("init", "-q", "-b", "fixture")
        commit = self.commit("Start")
        start = (f"open:{self.folder},wait:500,commits,wait:450,commits:review,wait:450,"
                 "treedo:doubleclick,review:next,wait:350")
        text, state = self.launch(steps=start + ",tab:1,type:local", autosave=False)
        self.assertIn(f"@tabs [•first.txt] | first.txt — {commit} | second.json — {commit}~", state)
        self.assertIn(f"@reference {commit}\n", state)
        self.assertTrue(text.startswith("localAlpha"))
        _, state = self.launch(steps=start + ",closetab,wait:350", autosave=False)
        self.assertIn(f"@tabs first.txt | [first.txt — {commit}]\n", state)
        self.assertIn(f"@reference {commit}\n", state)
        self.assertIn("@review Alpha beta", state)
        _, state = self.launch(steps=start + ",closetab,closetab,wait:250", autosave=False)
        self.assertIn("@reference fixture\n", state)
        self.assertIn("@tabs [first.txt]\n", state)

    def test_review_find_searches_the_patch_instead_of_the_document(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("Start")
        self.fixture("history.txt", "historical line\n")
        self.commit("New file")
        _, state = self.launch(steps=f"open:{self.folder},wait:branch,commits,wait:history,commits:review,wait:patch",
                               MODEST_FIND="historical")
        self.assertIn("@find historical | 1/1", state)

    def test_review_reopens_filtered_history_and_can_replace_the_review(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("Root")
        self.fixture("a.txt", "a\n")
        first = self.commit("Topic one")
        self.fixture("b.txt", "b\n")
        second = self.commit("Topic two")
        self.git("branch", "topic")
        self.fixture("c.txt", "c\n")
        self.commit("Topic elsewhere")
        start = (f"open:{self.folder},wait:branch,commits,wait:history,commits:ref:topic,wait:history,"
                 "commits:Topic,wait:history,commits:select:2,commits:review,wait:patch,commits,wait:history")
        _, state = self.launch(steps=start)
        self.assertIn(f"@reference {first}\n", state)
        self.assertIn(f"@commits * {first} Topic one", state)
        self.assertIn(f"@commits - {second} Topic two", state)
        self.assertNotIn("Topic elsewhere", state)
        self.assertNotIn(" Root\n", state)
        _, state = self.launch(steps=start + ",commits:esc,commits,wait:history,commits:select:1,commits:review,wait:patch")
        self.assertIn(f"@reference {second}\n", state)
        self.assertIn(f"@review {second} A b.txt", state)
        self.assertNotIn("@commits ", state)

    def test_review_reopens_scrolled_history_with_the_selected_range(self):
        self.git("init", "-q", "-b", "fixture")
        data = "".join(f"commit refs/heads/fixture\ncommitter Test <t@example.com> {1600000000+i} +0000\n"
                       f"data 8\nRow {i:04d}\nM 100644 inline note.txt\ndata 5\n{i:04d}\n\n" for i in range(110))
        subprocess.run(["git", "fast-import", "--quiet"], input=data.encode(), cwd=self.folder, check=True)
        steps = (f"open:{self.folder},wait:branch,commits,wait:history,commits:bottom,wait:history,"
                 "commits:bottom,wait:history,commits:select:105:106,commits:review,wait:patch,commits,wait:history")
        _, state = self.launch(steps=steps)
        rows = [line for line in state.splitlines() if line.startswith(("@commits -", "@commits *"))]
        self.assertEqual(len(rows), 110)
        self.assertEqual([i for i, line in enumerate(rows) if line.startswith("@commits *")], [104, 105])
        first, count = next(line.split()[2:] for line in state.splitlines() if line.startswith("@commits viewport "))
        self.assertGreater(int(first), 0)
        self.assertEqual(int(first) + int(count), 110)

    def test_review_chevrons_follow_branch_after_hash_search(self):
        self.git("init", "-q", "-b", "fixture")
        data = "".join(f"commit refs/heads/fixture\ncommitter Test <t@example.com> {1600000000+i*86460} +0000\n"
                       f"data 5\nDay {i}\nM 100644 inline note.txt\ndata 2\n{i}\n\n" for i in range(3))
        subprocess.run(["git", "fast-import", "--quiet"], input=data.encode(), cwd=self.folder, check=True)
        latest, middle, first = [h[:8] for h in self.git("log", "--format=%H").decode().splitlines()]
        steps = (f"open:{self.folder},wait:branch,commits,wait:history,commits:{middle},wait:history,"
                 "commits:review,wait:patch")
        _, state = self.launch(steps=steps)
        self.assertIn(f"@commitnav 2020-09-14 12:27 | {first} | {latest}\n", state)
        _, state = self.launch(steps=steps + ",review:older,wait:500")
        self.assertIn(f"@reference {first}\n", state)
        self.assertIn(f"@commitnav 2020-09-13 12:26 | - | {middle}\n", state)
        self.assertIn("@caption Day 0\n", state)
        self.assertIn("@review 0\n", state)
        _, state = self.launch(steps=steps + ",review:newer,wait:500,commits,wait:450")
        self.assertIn(f"@reference {latest}\n", state)
        self.assertIn(f"@commitnav 2020-09-15 12:28 | {middle} | -\n", state)
        self.assertIn("@review 2\n", state)
        self.assertIn(f"@commits * {latest} Day 2", state)

    def test_review_sidebar_count_stays_fixed_while_tooltip_follows_active_diff(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("First files")
        self.fixture("a.txt", "a\n")
        earlier = self.commit("Describe the first change\n\nKeep this detailed explanation.\nAnother line.")
        self.fixture("b.txt", "b\n")
        latest = self.commit("Describe the second change\n\nSecond explanation.")
        steps = (f"open:{self.folder},wait:500,commits,wait:450,commits:select:1:2,"
                 "commits:review,wait:550")
        _, first = self.launch(steps=steps)
        self.assertIn(f"@reference {earlier}…{latest}\n", first)
        self.assertIn("@caption 2 commits\n", first)
        self.assertIn("@captiontip Keep this detailed explanation.\n@captiontip Another line.", first)
        self.assertIn("@captiontip t <t@example.com>", first)
        self.assertIn("@captiontip " + self.git("rev-parse", earlier).decode(), first)
        self.assertIn("@captiontip " + self.git("log", "-1", "--format=%ci", earlier).decode(), first)
        date = self.git("log", "-1", "--format=%ci", earlier).decode()[:16]
        self.assertIn(f"@commitnav {date} | - | {latest}\n", first)
        _, second = self.launch(steps=steps + ",review:newer,wait:350")
        self.assertIn(f"@reference {earlier}…{latest}\n", second)
        self.assertIn("@caption 2 commits\n", second)
        self.assertIn("@captiontip Second explanation.", second)
        self.assertNotIn("Keep this detailed explanation.", second)
        self.assertIn("@captiontip Parent  " + self.git("rev-parse", earlier).decode(), second)
        self.assertIn("@caption 3 commits\n", self.review_selection("1:2:3"))

    def test_review_details_button_opens_one_commit_with_all_tags(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("First files")
        parent = self.git("rev-parse", "HEAD").decode().strip()
        self.fixture("a.txt", "a\n")
        self.commit("Update file\n\nDetailed message.\n\nReviewed-by: Another person")
        current = self.git("rev-parse", "HEAD").decode().strip()
        self.git("tag", "alpha")
        self.git("tag", "-a", "beta", "-m", "Annotated")
        state = self.review_selection("1", extra=",review:info,wait:250")
        self.assertIn("@caption Update file\n", state)
        self.assertIn("@commitinfo Update file\n", state)
        self.assertIn("@commitinfo Detailed message.\n", state)
        self.assertIn("@commitinfo Reviewed-by: Another person", state)
        self.assertIn("@commitinfo Tags\talpha  ·  beta\n", state)
        self.assertIn("@commitinfo Branches\tfixture\n", state)
        self.assertIn("@commitinfo Author\tt <t@example.com>", state)
        self.assertIn("@commitinfo Committed\t" + self.git("log", "-1", "--format=%ci").decode(), state)
        self.assertIn(f"@commitinfo Commit\t{current}\n", state)
        self.assertIn(f"@commitinfo Parent\t{parent}\n", state)

    def test_review_details_open_from_count_and_include_only_selected_commits(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("First files")
        self.fixture("a.txt", "a\n")
        self.commit("Other task")
        self.fixture("b.txt", "b\n")
        self.commit("Update file")
        state = self.review_selection("1:3", extra=",review:caption,wait:250")
        self.assertIn("@caption 2 commits\n", state)
        self.assertIn("@gitfilter false hidden", state)
        self.assertIn("@commitinfo First files\n", state)
        self.assertIn("@commitinfo Update file\n", state)
        self.assertNotIn("@commitinfo Other task", state)

    def test_review_nonadjacent_commits_and_root(self):
        self.git("init", "-q", "-b", "fixture")
        oldest = self.commit("Create fixture")
        self.fixture("skipped.txt", "skip this\n")
        omitted = self.commit("Unrelated")
        self.fixture("new.txt", "addition\n")
        latest = self.commit("Add report")
        _, meta = self.launch(steps=f"open:{self.folder},wait:400,commits,wait:400,commits:select:1:3,"
                                    "commits:review,wait:450,review:next,wait:400")
        self.assertIn(f"@reference {oldest}…{latest}\n", meta)
        self.assertIn("@caption 2 commits\n", meta)
        self.assertIn(f"@review {latest} A new.txt", meta)
        self.assertIn(f"@review {oldest} A first.txt", meta)
        self.assertNotIn(f"@review {omitted}", meta)
        self.assertIn("@review addition", meta)
        self.assertIn(" | new.txt | 2/3\n", meta)
        self.assertIn("@tree new.txt  9 B  [A]  <", meta)
        self.assertNotIn("skipped.txt", meta)

    def test_review_uses_changed_tree_rows_and_restores_working_tree(self):
        self.git("init", "-q", "-b", "fixture")
        self.fixture("src/lib/old.txt", "old\n")
        self.commit("First")
        self.fixture("src/lib/old.txt", "changed\n")
        self.fixture("src/lib/new.txt", "new\n")
        self.git("add", "-A")
        args = ("-treeCompactFolders", "YES", "-treeDetail", "size", "-treeGitMarks", "YES")
        steps = f"open:{self.folder},wait:450,treedo:changed,wait:350"
        _, working = self.launch(steps=steps, args=args)
        def rows(meta):
            return [line.removesuffix("  <") for line in meta.splitlines() if line.startswith("@tree ")]
        self.assertEqual(rows(working), ["@tree src/lib/  [•M]", "@tree   new.txt  4 B  [A]", "@tree   old.txt  8 B  [M]"])
        self.commit("Update")
        self.fixture("src/lib/old.txt", "working copy\n")
        self.fixture("local.txt", "local\n")
        steps += ",commits,wait:400,commits:review,wait:500,treedo:down,treedo:refresh,wait:400"
        _, historical = self.launch(steps=steps, args=args)
        self.assertEqual(rows(historical), rows(working))
        self.assertIn("@tree   old.txt  8 B  [M]  <", historical)
        self.assertIn("@gitfilter true hidden", historical)
        self.assertIn("@review changed", historical)
        _, restored = self.launch(steps=steps + ",review:done,wait:350", args=args)
        self.assertIn("@gitfilter true true", restored)
        self.assertIn("@reference fixture", restored)
        self.assertIn("@tree   old.txt  13 B  [M]", restored)
        self.assertIn("@tree local.txt  6 B  [?]", restored)
        self.assertNotIn("@tree   new.txt", restored)
        self.assertNotIn("@tree first.txt", restored)

    def review_selection(self, rows="1:2", extra="", args=()):
        steps = (f"open:{self.folder},wait:branch,commits,wait:history,commits:select:{rows},"
                 "commits:review,wait:patch")
        return self.launch(steps=steps + extra, args=args)[1]

    def test_review_combines_change_then_delete_against_original(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("src/lib/item.txt", "before\n")
        self.commit("Start")
        path.write_text("after\n")
        earlier = self.commit("Change file")
        path.unlink()
        latest = self.commit("Remove file")
        state = self.review_selection(args=("-treeCompactFolders", "NO", "-treeDetail", "size"))
        self.assertIn("@tree src/  [•M]\n@tree   lib/  [•M]", state)
        self.assertEqual(state.count("@tree     item.txt"), 1)
        self.assertIn("@tree     item.txt  7 B  [D]  <", state)
        self.assertIn(f"@review {earlier}…{latest} D src/lib/item.txt", state)
        self.assertIn(" | 1/1\n", state)
        self.assertIn("@review before", state)
        self.assertNotIn("@review after", state)
        self.assertFalse(path.exists())

    def test_review_combines_revisions_and_drops_reverted_paths(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("file.txt", "before\n")
        undo = self.fixture("undo.txt", "unchanged\n")
        self.commit("Base")
        path.write_text("temporary\n")
        undo.write_text("temporary\n")
        temp = self.fixture("temp.txt", "temporary\n")
        earlier = self.commit("First change")
        path.write_text("final\n")
        undo.write_text("unchanged\n")
        temp.unlink()
        latest = self.commit("Last change")
        path.write_text("working copy\n")
        state = self.review_selection(extra=",treedo:doubleclick,review:older,wait:350")
        self.assertEqual(state.count("@tree file.txt"), 1)
        self.assertNotIn("@tree undo.txt", state)
        self.assertNotIn("@tree temp.txt", state)
        self.assertIn("@caption 2 commits\n", state)
        self.assertIn(f"@tabs first.txt | [file.txt — {earlier}…{latest}]\n", state)
        self.assertIn(" | 1/1\n", state)
        self.assertIn("@review before\n@review final", state)
        self.assertNotIn("temporary", state)
        self.assertEqual(path.read_text(), "working copy\n")

    def test_review_combines_root_and_rename(self):
        self.git("init", "-q", "-b", "fixture")
        self.fixture("old.txt", "original\n")
        earlier = self.commit("Base")
        self.git("mv", "old.txt", "a.txt")
        latest = self.commit("Rename")
        state = self.review_selection()
        self.assertNotIn("@tree old.txt", state)
        self.assertIn(f"@review {earlier}…{latest} A a.txt", state)
        self.assertIn("@review original", state)

    def test_review_follows_a_rename_through_rewrite_and_name_reuse(self):
        self.git("init", "-q", "-b", "fixture")
        self.fixture("old.txt", "original\n")
        self.commit("Start")
        self.git("mv", "old.txt", "a.txt")
        earlier = self.commit("Move")
        self.fixture("a.txt", "rewritten\n")
        self.fixture("old.txt", "unrelated\n")
        latest = self.commit("Rewrite")
        state = self.review_selection()
        self.assertIn(f"@review {earlier}…{latest} R a.txt", state)
        self.assertIn("old.txt → a.txt", state)
        self.assertIn("@review original\n@review rewritten", state)
        self.assertNotIn("@review unrelated", state)
        self.assertIn(f"@review {latest} A old.txt", state)

    def test_review_skips_unselected_edits_to_the_same_path(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("note.txt", "a\n1\nb\n2\nc\n")
        self.commit("Base")
        path.write_text("A\n1\nb\n2\nc\n")
        self.commit("First")
        path.write_text("A\n1\nSKIPPED\n2\nc\n")
        self.commit("Skipped")
        path.write_text("A\n1\nSKIPPED\n2\nC\n")
        self.commit("Last")
        index = (self.folder / ".git/index").read_bytes()
        state = self.review_selection("1:3")
        self.assertEqual(state.count("@tree note.txt"), 1)
        self.assertIn("@review a\n@review A", state)
        self.assertIn("@review b\n", state)
        self.assertIn("@review c\n@review C", state)
        self.assertNotIn("SKIPPED", state)
        self.assertNotIn("Showing selected patches separately", state)
        self.assertEqual((self.folder / ".git/index").read_bytes(), index)

    def test_review_overlapping_skipped_edits_keep_both_patches_in_one_tab(self):
        self.git("init", "-q", "-b", "fixture")
        path = self.fixture("note.txt", "zero\n")
        self.commit("Base")
        for value in ["one", "two", "three"]:
            path.write_text(value + "\n")
            self.commit(value)
        state = self.review_selection("1:3")
        self.assertEqual(state.count("@tree note.txt"), 1)
        self.assertIn("Showing selected patches separately", state)
        self.assertIn("@review zero\n@review one", state)
        self.assertIn("@review two\n@review three", state)
        self.assertEqual(state.splitlines().count("@review two"), 1)  # Only the old line in the last patch.

    def test_history_browses_local_remote_and_tag_without_changing_checkout(self):
        self.git("init", "-q", "-b", "fixture")
        base = self.commit("Root")
        self.git("switch", "-qc", "feature/editor/theme")
        self.fixture("Editor/Theme.swift", "let theme = 1\n")
        theme = self.commit("New theme")
        self.git("tag", "-a", "v1.0", "-m", "Annotated")
        self.git("update-ref", "refs/remotes/origin/feature/editor/theme", "HEAD")
        self.git("switch", "-q", "fixture")
        self.fixture("other.txt", "work\n")
        other = self.commit("Other branch")
        self.fixture("other.txt", "uncommitted\n")
        before = self.git("status", "--porcelain")
        steps = f"open:{self.folder},wait:branch,commits,wait:history"
        _, state = self.launch(steps=steps)
        self.assertIn(f"{theme} New theme", state)
        self.assertIn(f"{other} Other branch", state)
        for ref in ("feature/editor/theme", "origin/feature/editor/theme", "v1.0"):
            with self.subTest(ref=ref):
                _, state = self.launch(steps=steps + f",commits:ref:{ref},wait:history")
                self.assertIn(f"@commits * {theme} New theme", state)
                self.assertIn(f"@commits - {base} Root", state)
                self.assertNotIn(f"{other} Other branch", state)
        _, state = self.launch(steps=steps + f",commits:ref:v1.0,wait:history,commits:{theme},wait:history,"
                               "commits:review,wait:patch,wait:250")
        self.assertIn(f"@reference {theme}", state)
        self.assertIn(f" | {base} | -", state)
        self.assertEqual(self.git("branch", "--show-current"), b"fixture\n")
        self.assertEqual(self.git("status", "--porcelain"), before)
        self.assertEqual((self.folder / "other.txt").read_text(), "uncommitted\n")

    def test_history_search_finds_merged_commits_by_message_or_hash(self):
        self.git("init", "-q", "-b", "fixture")
        start = self.commit("Root")
        self.git("switch", "-qc", "fix/search")
        self.fixture("Editor/[query].swift", "let q = 1\n")
        self.git("add", "Editor")
        self.git("commit", "--author", "Mia Chen <mia@example.org>", "-qm", "Handle spaces")
        side = self.git("rev-parse", "HEAD").decode()[:8]
        self.git("switch", "-q", "fixture")
        self.fixture("other.txt", "another\n")
        self.commit("Other")
        self.git("merge", "-q", "--no-ff", "fix/search", "-m", "Merge search")
        steps = f"open:{self.folder},wait:branch,commits,wait:history,commits:ref:fixture,wait:history"
        _, state = self.launch(steps=steps)
        self.assertIn("Merge search", state)
        self.assertIn(f"{start} Root", state)
        self.assertIn(f"{side} Handle spaces", state)
        for query in ("HANDLE spaces", side):
            with self.subTest(query=query):
                _, state = self.launch(steps=steps + f",commits:{query},wait:history")
                self.assertIn(f"@commits * {side} Handle spaces", state)
                self.assertNotIn(f"{start} Root", state)
                self.assertNotIn("Merge search", state)

    def test_history_message_search_and_double_click(self):
        self.git("init", "-q", "-b", "fixture")
        self.commit("Start")
        self.fixture("old.txt", "move me\n")
        self.commit("Plan [v2]")
        self.git("mv", "old.txt", "new.txt")
        renamed = self.commit("Ship [v2]")
        self.fixture("other.txt", "other\n")
        self.commit("Other task")
        steps = f"open:{self.folder},wait:branch,commits,commits:absent,commits:SHIP [v2],wait:history"
        _, meta = self.launch(steps=steps + ",commits:double:1,wait:patch")
        self.assertIn(f"@review {renamed} R new.txt", meta)
        self.assertIn("old.txt → new.txt", meta)
        self.assertIn("@review No text changes", meta)
        self.assertNotIn("@review diff --git", meta)

    def test_history_jumps_both_ways_on_a_folded_branch(self):
        self.git("init", "-q", "-b", "trunk")
        data = "".join(f"commit refs/heads/trunk\nmark :{i+1}\ncommitter Test <t@example.com> {1600000000+i} +0000\n"
                       f"data 8\nRow {i:04d}\n\n" for i in range(18))
        data += "commit refs/heads/work\ncommitter Test <t@example.com> 1600000100 +0000\ndata 4\nWork\nfrom :1\n\n"
        subprocess.run(["git", "fast-import", "--quiet"], input=data.encode(), cwd=self.folder, check=True)
        self.git("update-ref", "refs/remotes/origin/trunk", "trunk")
        self.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        self.git("switch", "-q", "work")
        start = f"open:{self.folder},wait:branch,commits,wait:history,commits:select:3,commits:hover:2:1"
        for steps, selected in [("", "Row 0016"), (",commits:jump:2:1", "Row 0000"),
                                (",commits:jump:2:1,wait:200,commits:jump:18:1", "Work")]:
            with self.subTest(selected=selected):
                _, state = self.launch(steps=start + steps)
                rows = [line for line in state.splitlines() if line.startswith("@commits *")]
                self.assertEqual(len(rows), 1)
                self.assertTrue(rows[0].endswith(selected), rows)
        self.assertEqual(self.git("branch", "--show-current"), b"work\n")

    def test_history_loads_more_on_scroll_and_keeps_selection(self):
        self.git("init", "-q", "-b", "fixture")
        data = "".join(f"commit refs/heads/fixture\ncommitter Test <t@example.com> {1600000000+i} +0000\n"
                       f"data 8\nRow {i:04d}\n\n" for i in range(110))
        subprocess.run(["git", "fast-import", "--quiet"], input=data.encode(), cwd=self.folder, check=True)
        _, meta = self.launch(steps=f"open:{self.folder},wait:branch,commits,wait:history,commits:select:2:5,"
                                    "commits:bottom,wait:history,commits:bottom,wait:history")
        rows = [line for line in meta.splitlines() if line.startswith(("@commits -", "@commits *"))]
        self.assertEqual(len(rows), 110)
        self.assertTrue(rows[-1].endswith("Row 0000"))
        self.assertEqual([i for i, line in enumerate(rows) if line.startswith("@commits *")], [1, 4])

    def test_changed_files_button_is_dimmed_outside_a_repository(self):
        _, meta = self.launch(steps=f"open:{self.folder},wait:400")
        self.assertEqual(self.head(meta), f"@treehead {self.folder}  dimmed: changes")

    def test_typing_immediately_after_up_searches_the_parent_tree(self):
        active = self.fixture("Work/main.txt", "keep this text")
        self.fixture("Notes/readme.txt", "notes")
        steps = f"open:{active.parent},wait:300,folderup,press:n,press:o,press:t,wait:400"
        text, meta = self.launch(active, steps=steps, autosave=False)
        self.assertEqual(text, "keep this text")
        self.assertIn("@treesearch not\n", meta)
        self.assertIn("@tree {Not}es/  <", meta)

    def test_slow_folder_shows_progress_only_while_open_and_reading(self):
        self.fixture("Work/readme.txt", "notes")
        self.fixture("Other/second.txt", "other")
        args = ("-treeCompactFolders", "NO")

        def expand(delay):
            return f"open:{self.folder},wait:450,treedo:delayread:{delay},treedo:disclose:Work,wait:300"

        _, loading = self.launch(steps=expand(2500), args=args)
        self.assertIn("@tree Work/  [loading]", loading)
        self.assertNotIn("@tree Other/  [loading]", loading)
        self.assertNotIn("readme.txt", loading)
        _, closed = self.launch(steps=expand(2500) + ",treedo:disclose:Work,wait:200", args=args)
        self.assertNotIn("[loading]", closed)
        self.assertNotIn("readme.txt", closed)
        _, settled = self.launch(steps=expand(650) + ",treedo:disclose:Work,wait:600", args=args)
        self.assertNotIn("[loading]", settled)
        self.assertNotIn("readme.txt", settled)
        _, finished = self.launch(steps=expand(300) + ",wait:350", args=args)
        self.assertNotIn("[loading]", finished)
        self.assertIn("@tree   readme.txt", finished)

    def test_disclosure_edges_expand_nested_folders_and_focus_search(self):
        self.fixture("Work/Notes/readme.txt", "notes")
        steps = (f"open:{self.folder},wait:400,treedo:discloseLeft:Work,wait:350,"
                 "treedo:discloseRight:Work/Notes,wait:350,press:r,press:e,press:a,wait:250")
        text, meta = self.launch(steps=steps, args=("-treeCompactFolders", "NO"), autosave=False)
        self.assertEqual(text, "notes")
        self.assertIn("@treesearch rea\n", meta)
        self.assertIn("@tree     {rea}dme.txt", meta)

    def test_disclosure_click_routes_typing_to_tree_search(self):
        self.fixture("Work/Notes/readme.txt", "notes")
        steps = f"open:{self.folder},wait:350,treedo:disclose:Work,press:n,press:o,press:t,wait:400"
        text, meta = self.launch(steps=steps, args=("-treeCompactFolders", "NO"), autosave=False)
        self.assertEqual(text, self.first.read_bytes().decode())
        self.assertIn("@treesearch not\n", meta)
        self.assertIn("@tree   {Not}es/  <", meta)
        steps = f"open:{self.folder},wait:350,tree:Work,wait:300,treedo:disclose:Work,press:w,wait:250"
        text, meta = self.launch(steps=steps, args=("-treeCompactFolders", "NO"), autosave=False)
        self.assertEqual(text, self.first.read_bytes().decode())
        self.assertIn("@tree {W}ork/  <", meta)
        self.assertNotIn("Notes/", meta)

    def test_backspace_dismisses_tree_search_and_clears_the_last_highlight(self):
        self.fixture("Work/main.txt", "unchanged")
        steps = f"open:{self.folder},wait:300,treedo:focus,press:w,press:o,press:backspace,press:backspace,wait:200"
        text, meta = self.launch(steps=steps, autosave=False)
        self.assertEqual(text, self.first.read_bytes().decode())
        self.assertNotIn("@treesearch ", meta)
        self.assertIn("@tree Work/  <", meta)
        _, meta = self.launch(steps=steps + ",press:s,press:e,press:c,wait:250", autosave=False)
        self.assertIn("@treesearch sec\n", meta)
        self.assertIn("@tree {sec}ond.json", meta)

    def test_up_offers_the_way_back_and_back_takes_it(self):
        sub = self.fixture("src/lib.txt", "ok").parent
        _, meta = self.launch(steps=f"open:{sub},wait:400,folderup,wait:400")
        self.assertEqual(self.head(meta), f"@treehead {self.folder}  back: src  dimmed: changes")
        _, meta = self.launch(steps=f"open:{sub},wait:400,folderup,wait:400,folderback,press:l,wait:400", autosave=False)
        self.assertEqual(self.head(meta), f"@treehead {sub}  dimmed: changes")
        self.assertIn("@treesearch l\n", meta)
        _, meta = self.launch(steps=f"open:{sub},wait:400,folderup,wait:400,press:a,wait:300", autosave=False)
        self.assertEqual(self.head(meta), f"@treehead {self.folder}  dimmed: changes")   # any key forgets the way back

    def test_a_folder_becomes_the_root(self):
        self.fixture("src/lib.txt", "ok")
        _, meta = self.launch(steps=f"open:{self.folder},wait:400,treedo:root:src,press:l,wait:400", autosave=False)
        self.assertIn(f"@folder {self.folder / 'src'}\n", meta)
        self.assertIn("@tree {l}ib.txt", meta)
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


def png(width, height, pixel=lambda x, y: (200, 60, 40, 255)):
    """A PNG file's bytes: RGBA, a pixel from `pixel(x, y)`."""
    rows = b"".join(b"\0" + b"".join(bytes(pixel(x, y)) for x in range(width)) for y in range(height))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


class ModelTests(AppTestCase):
    RENDER = ("-renderMarkdown", "YES", "-statusBar", "YES")
    USD = """#usda 1.0
(
    defaultPrim = "Group"
    upAxis = "Y"
    startTimeCode = 0
    endTimeCode = 48
    timeCodesPerSecond = 24
)
def Xform "Group" {
    def Cube "Box" {
        double size = 1.4
        double xformOp:rotateY.timeSamples = {
            0: 0,
            48: 180,
        }
        uniform token[] xformOpOrder = ["xformOp:rotateY"]
    }
}
"""

    def test_usda_source_and_rendered_geometry(self):
        path = self.fixture("scene.usda", self.USD)
        text, meta = self.launch(path, steps="wait:1100", args=self.RENDER)
        self.assertIn("@model 1 meshes,", meta)
        self.assertIn("USDA, 100%", meta)
        self.assertIn("@render button", meta)
        self.assertEqual(text, self.USD)
        text, meta = self.launch(path, steps="wait:250", args=("-renderMarkdown", "NO"))
        self.assertIn("@model off", meta)
        self.assertIn("@render button", meta)
        self.assertEqual(text, self.USD)

    def test_model_controls_and_animation_dont_edit_the_source(self):
        path = self.fixture("animated.usda", self.USD)
        steps = ("wait:1100,model:orbit:0.2:0.3,model:pan:30:25,model:closer,"
                 "toolbarpress:modelwire,model:play,wait:200,model:play,wait:100")
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        self.assertIn("USDA, 125% yaw 0.75 pitch 0.65", meta)
        self.assertRegex(meta, r"wireframe paused 0\.[1-9]\d/2.00")
        _, meta = self.launch(path, steps=steps + ",model:reset,toolbarpress:modelmaterials,wait:100", args=self.RENDER)
        self.assertIn("USDA, 100% yaw 0.55 pitch 0.35 pan 0.000 0.000 materials paused", meta)
        self.assertEqual(path.read_text(), self.USD)

    def test_solid_dark_background_and_reset_are_independent(self):
        path = self.fixture("mesh.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n")
        steps = ("wait:1000,model:orbit:0.2:0.3,model:closer,toolbarpress:modeldark,"
                 "toolbarpress:modelsolid,wait:200,press:0,wait:150")
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        self.assertIn("OBJ, 100% yaw 0.55 pitch 0.35 pan 0.000 0.000 solid dark", meta)

    def test_glb_and_external_gltf_use_the_same_viewer(self):
        vertices = struct.pack("<9f", 0, 0, 0, 1, 0, 0, 0, 1, 0)
        scene = dict(asset={"version": "2.0"}, scenes=[{"nodes": [0]}], nodes=[{"mesh": 0}],
                     meshes=[{"primitives": [{"attributes": {"POSITION": 0}}]}],
                     buffers=[{"byteLength": len(vertices)}], bufferViews=[{"buffer": 0, "byteLength": len(vertices)}],
                     accessors=[{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3",
                                 "min": [0, 0, 0], "max": [1, 1, 0]}])
        chunk = json.dumps(scene).encode()
        chunk += b" " * (-len(chunk) % 4)
        glb = self.folder / "triangle.GLB"
        glb.write_bytes(struct.pack("<4s3I4s", b"glTF", 2, 28 + len(chunk) + len(vertices), len(chunk), b"JSON")
                        + chunk + struct.pack("<I4s", len(vertices), b"BIN\0") + vertices)
        _, meta = self.launch(glb, steps="wait:1100,toolbarpress:modelwire", args=("-renderMarkdown", "NO"))
        self.assertIn("@model 1 meshes, 3 vertices, GLB", meta)
        self.assertIn("wireframe light", meta)
        self.assertIn("@render no button", meta)

        scene["buffers"][0]["uri"] = "mesh.bin"
        (self.folder / "mesh.bin").write_bytes(vertices)
        gltf = self.fixture("triangle.gltf", json.dumps(scene))
        # A forced -renderMarkdown would override the toolbar. Toggle twice to restore the initial mode.
        text, initial = self.launch(gltf, steps="wait:1100")
        _, switched = self.launch(gltf, steps="wait:300,toolbarpress:render,wait:1100")
        self.launch(gltf, steps="wait:300,toolbarpress:render,wait:200")
        preview, source = (switched, initial) if "@model off" in initial else (initial, switched)
        self.assertIn("@model 1 meshes, 3 vertices, GLTF", preview)
        self.assertIn("@render button", preview)
        self.assertIn("@model off", source)
        self.assertIn("@language json", source)
        self.assertEqual(text, gltf.read_text())

    def test_binary_stl_shows_the_model_even_with_formatting_off(self):
        path = self.folder / "triangle.stl"
        data = bytes(80) + struct.pack("<I12fH", 1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0)
        path.write_bytes(data)
        _, meta = self.launch(path, steps="wait:1000,press:a,wait:150", args=("-renderMarkdown", "NO"))
        self.assertIn("@model 1 meshes, 3 vertices, STL", meta)
        self.assertIn("@render no button", meta)
        self.assertEqual(path.read_bytes(), data)

    def test_model_goes_away_with_its_tab_and_late_imports_are_ignored(self):
        path = self.fixture("mesh.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n")
        steps = f"wait:900,open:{self.first},wait:250,tab:1,wait:900"
        _, meta = self.launch(path, steps=steps, args=self.RENDER)
        self.assertIn("@model 1 meshes, 3 vertices, OBJ", meta)
        _, meta = self.launch(path, steps=f"open:{self.first},wait:850", args=self.RENDER)
        self.assertIn("@model off", meta)
        self.assertIn("@render no button", meta)

    def test_empty_scene_keeps_its_source_accessible(self):
        path = self.fixture("empty.usda", "#usda 1.0\n")
        text, meta = self.launch(path, steps="wait:950", args=self.RENDER)
        self.assertIn("@model failed", meta)
        self.assertIn("@render button", meta)
        self.assertEqual(text, path.read_text())


class DatabaseTests(AppTestCase):
    def database(self):
        path = self.folder / "ledger.sqlite"
        db = sqlite3.connect(path)
        db.executescript("""
            CREATE TABLE ledger(id INTEGER PRIMARY KEY, label TEXT, payload TEXT);
            WITH RECURSIVE seq(id) AS (SELECT 1 UNION ALL SELECT id+1 FROM seq WHERE id < 10001)
            INSERT INTO ledger SELECT id, CASE id%2 WHEN 0 THEN 'Blue' ELSE 'Orange' END, '{"n":1}' FROM seq;
            CREATE VIEW first_row AS SELECT * FROM ledger WHERE id=1;
        """)
        db.close()
        return path

    def test_cell_preview_skips_scalars_and_keeps_explicit_view_value(self):
        path = self.database()
        for column, preview in [(0, False), (1, False), (2, True)]:
            with self.subTest(column=column):
                _, meta = self.launch(path, steps=f"wait:db,db:open:{column},wait:db")
                self.assertIn(f"cell 0:{column} ", meta)
                self.assertEqual("@cellPreview" in meta, preview)
        _, meta = self.launch(path, steps="wait:db,db:open:1,db:view,wait:db")
        self.assertIn("@cellPreview", meta)

    def test_previous_page_from_a_single_row_tail_in_a_wide_table(self):
        path = self.folder / "wide.sqlite"
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE wide(id INTEGER PRIMARY KEY," + ",".join(f"c{i}" for i in range(512)) + ")")
            db.executemany("INSERT INTO wide(id) VALUES (?)", [(i,) for i in range(1, 1002)])
        db.close()
        steps = "wait:db,db:pagesize:500,db:page:3,wait:200,wait:db,db:previous,wait:200,wait:db"
        _, meta = self.launch(path, steps=steps)
        self.assertIn("@database wide data 1001x513 page 2 / 3", meta)
        self.assertIn("cell 500:0 501", meta)

    def test_page_sizes_keep_the_current_record_and_fetch_only_visible_blocks(self):
        path = self.database()
        with sqlite3.connect(path) as db:
            db.execute("""WITH RECURSIVE seq(id) AS (SELECT 10002 UNION ALL SELECT id+1 FROM seq WHERE id < 250001)
                          INSERT INTO ledger(id) SELECT id FROM seq""")
        db.close()
        steps = "wait:db,db:pagesize:100000,db:next,wait:200,wait:db"
        _, meta = self.launch(path, steps=steps)
        self.assertIn("page 2 / 3 cached [389, 390, 391] cell 100000:0 100001", meta)
        self.assertIn("@pageSize 100000", meta)
        _, meta = self.launch(path, steps=steps + ",db:pagesize:10000,db:previous,wait:150,wait:db,db:pagesize:5000")
        self.assertIn("page 19 / 51", meta)
        self.assertIn("cell 90000:0 90001", meta)
        self.assertIn("@pageSize 5000", meta)

    def test_page_size_stays_with_the_database_tab(self):
        path = self.database()
        # A database opened over a blank document yields that tab to the next text file.
        steps = f"open:{path},wait:db,db:pagesize:500,open:{self.second},wait:200,tab:1,wait:db"
        _, meta = self.launch(self.first, steps=steps)
        self.assertIn("page 1 / 21", meta)
        self.assertIn("@pageSize 500", meta)

    def test_reverse_direction_and_refilter_during_sorted_page_loads(self):
        path = self.database()
        steps = ("wait:db,db:sort:0,db:sort:0,wait:db,db:page:9,wait:60,db:page:2,wait:60,"
                 "db:where:id % 2 = 0,wait:db,db:page:4,wait:150,wait:db")
        _, meta = self.launch(path, steps=steps)
        self.assertIn("ledger data 5000x3 page 4 / 5 cached [10, 11, 12] cell 3000:0 4000", meta)

    def test_pagination_evicts_old_pages_and_keeps_source_intact(self):
        path = self.database()
        original = path.read_bytes()
        _, meta = self.launch(path, steps="wait:db,db:page:11,wait:100,wait:db", args=("-statusBar", "YES"))
        self.assertRegex(meta, r"@database ledger data 10001x3 page 11 / 11 cached \[(37, )?38, 39\] cell 10000:0 10001")
        self.assertIn("Read-only", meta)
        self.assertEqual(path.read_bytes(), original)
        self.assertFalse(Path(str(path) + "-wal").exists())

    def test_filter_sort_and_scroll_share_one_result(self):
        path = self.database()
        _, meta = self.launch(path, steps="wait:db,db:where:label = 'Orange',db:where:label = 'Blue',db:sort:0,db:sort:0,wait:db,"
                                          "db:page:3,wait:100,wait:db")
        self.assertIn("@database ledger data 5000x3 page 3 / 5", meta)
        self.assertIn("cell 2000:0 6000", meta)
        _, meta = self.launch(path, steps="wait:db,db:scroll:8000,wait:100,wait:db")
        self.assertIn("page 9 / 11 cached [30, 31, 32]", meta)

    def test_switch_table_cancels_pending_filter_and_shows_schema(self):
        path = self.database()
        _, meta = self.launch(path, steps="wait:db,db:where:label = 'absent',db:table:first_row,wait:db,db:structure,wait:250")
        self.assertIn("@database first_row data 1x3 page 1 / 1 cached [0] cell 0:0 1", meta)
        self.assertIn("@structure id\tINTEGER | label\tTEXT | payload\tTEXT", meta)

    def test_header_visibility_survives_paging_sort_filter_and_structure(self):
        path = self.database()
        original = path.read_bytes()
        _, meta = self.launch(path, steps="wait:db,db:hide:0,db:toggle:2,db:hide:1,db:where:label = 'Blue',wait:db,"
                                          "db:sort:0,wait:db,db:page:2,wait:db,db:structure,wait:100",
                              args=("-statusBar", "YES"))
        self.assertIn("1 column | 1001:1 | Read-only", meta)
        self.assertIn("@database ledger data 5000x3 page 2 / 5", meta)
        self.assertIn("cell 1000:1 Blue hidden [0, 2]", meta)
        self.assertIn("@structure id\tINTEGER | label\tTEXT | payload\tTEXT", meta)
        self.assertIn("payload\tTEXT", meta)
        _, meta = self.launch(path, steps="wait:db,db:where:id < 0,wait:db")
        self.assertIn("@database ledger data 0x3", meta)
        _, meta = self.launch(path, steps="wait:db,db:toggle:0,db:toggle:2,db:toggle:0,db:where:id < 0,wait:db,"
                                          "db:where:label = 'Blue',wait:db")
        self.assertIn("@database ledger data 5000x3", meta)
        self.assertIn("cell 0:0 2 hidden [2]", meta)
        self.assertEqual(path.read_bytes(), original)

    def test_reset_columns_and_switch_tables(self):
        path = self.database()
        _, meta = self.launch(path, steps="wait:db,db:hide:0,db:hide:2,db:show")
        self.assertNotIn(" hidden ", next(line for line in meta.splitlines() if line.startswith("@database ")))
        _, meta = self.launch(path, steps="wait:db,db:hide:0,db:structure,db:table:first_row,wait:db")
        self.assertNotIn("@structure ", meta)
        self.assertIn("@database first_row data 1x3", meta)
        self.assertNotIn(" hidden ", next(line for line in meta.splitlines() if line.startswith("@database ")))

    def test_structure_on_empty_table_shows_only_names_and_types(self):
        path = self.folder / "empty.sqlite"
        db = sqlite3.connect(path)
        db.execute("CREATE TABLE places(id INTEGER, code TEXT NOT NULL DEFAULT 'ES', PRIMARY KEY(code, id))")
        db.close()
        _, meta = self.launch(path, steps="wait:db,db:structure,wait:100")
        self.assertIn("@database places data 0x2", meta)
        self.assertIn("@structure id\tINTEGER | code\tTEXT", meta.splitlines())

    def test_structure_omits_indexes_and_keeps_untyped_fields(self):
        path = self.database()
        db = sqlite3.connect(path)
        db.executescript("""
            CREATE UNIQUE INDEX by_label ON ledger(label, id DESC);
            CREATE INDEX active ON ledger(lower(label)) WHERE id > 10;
            CREATE TABLE notes(title, cost DECIMAL(8,2) DEFAULT 0);
        """)
        db.close()
        steps = "wait:db,db:hide:1,db:structure,wait:db"
        _, meta = self.launch(path, steps=steps)
        self.assertIn("@structure id\tINTEGER | label\tTEXT | payload\tTEXT", meta.splitlines())
        _, meta = self.launch(path, steps=steps + ",db:table:notes,wait:db,db:structure,wait:db")
        self.assertIn("@structure title | cost\tDECIMAL(8,2)", meta.splitlines())

    def test_structure_switches_to_stored_sql_and_back(self):
        path = self.database()
        db = sqlite3.connect(path)
        db.execute("""CREATE TABLE notes (
            id INTEGER PRIMARY KEY, -- external ID
            label TEXT DEFAULT 'café' CHECK (length(label) < 80)
        )""")
        definition = db.execute("SELECT sql FROM sqlite_schema WHERE name = 'notes'").fetchone()[0]
        db.close()
        original = path.read_bytes()
        steps = "wait:db,db:table:notes,wait:db,db:structure,wait:db,db:structure:sql"
        _, meta = self.launch(path, steps=steps + ",wait:300")
        self.assertIn("@structureSwitch top 10 right 10", meta)
        self.assertIn("@schemaSQL " + definition.replace("\n", " | "), meta)
        self.assertRegex(meta, r"@schemaColors ([3-9]|[1-9][0-9]+)\b")
        _, meta = self.launch(path, steps=steps + ",db:structure:summary,wait:300")
        self.assertIn("@structureSwitch top 10 right 10", meta)
        self.assertIn("@structure id\tINTEGER | label\tTEXT", meta)
        self.assertNotIn("@schemaSQL", meta)
        _, meta = self.launch(path, steps=steps + ",db:table:first_row,wait:db,db:structure,wait:db,db:structure:sql")
        self.assertIn("@schemaSQL CREATE VIEW first_row AS SELECT * FROM ledger WHERE id=1", meta)
        self.assertEqual(path.read_bytes(), original)

    def test_header_menu_adds_reverses_and_removes_secondary_sort(self):
        path = self.database()
        original = path.read_bytes()
        first = "wait:db,db:sortmenu:1:Sort Ascending,wait:db"
        second = first + ",db:sortmenu:0:Add to Sort (Descending),wait:db"
        # Blue (even IDs) before Orange (odd IDs), largest ID first inside each group.
        _, meta = self.launch(path, steps=second)
        self.assertIn("cell 0:0 10000", meta)
        _, meta = self.launch(path, steps=second + ",db:page:2,wait:100,wait:db")
        self.assertIn("cell 1000:0 8000", meta)
        _, meta = self.launch(path, steps=second + ",db:sortmenu:0:Sort Ascending,wait:db")
        self.assertIn("cell 0:0 2", meta)
        _, meta = self.launch(path, steps=second + ",db:sortmenu:1:Remove from Sort,wait:db")
        self.assertIn("cell 0:0 10001", meta)
        _, meta = self.launch(path, steps=second + ",db:sortmenu:1:Clear Sorting,wait:db")
        self.assertIn("cell 0:0 1", meta)
        self.assertEqual(path.read_bytes(), original)

    def test_manual_where_with_sort_across_pages(self):
        path = self.database()
        original = path.read_bytes()
        steps = ("wait:db,db:where:WHERE id BETWEEN 20 AND 9999 AND label LIKE 'Bl%',"
                 "db:sort:1,db:then:0,db:then:0,wait:db,db:page:2,wait:100,wait:db")
        _, meta = self.launch(path, steps=steps)
        self.assertIn("@database ledger data 4990x3 page 2 / 5", meta)
        self.assertIn("cell 1000:0 7998", meta)
        _, meta = self.launch(path, steps=steps + ",db:where:id BETWEEN 20 AND 9999,wait:db,db:structure,db:structure,wait:db")
        self.assertNotIn("@structure ", meta)
        self.assertIn("@database ledger data 9980x3", meta)
        self.assertIn("cell 0:0 9998", meta)
        _, meta = self.launch(path, steps="wait:db,db:where:id < 5,wait:db,db:clear,wait:db")
        self.assertIn("@database ledger data 10001x3", meta)
        self.assertEqual(path.read_bytes(), original)

    def test_where_error_correction_and_table_reset(self):
        path = self.database()
        steps = "wait:db,db:hide:1,db:where:no_such_column = 1,wait:db"
        _, meta = self.launch(path, steps=steps)
        self.assertIn("no such column", meta)
        _, meta = self.launch(path, steps=steps + ",db:where:label = 'Blue' AND id < 8,wait:db")
        self.assertIn("@database ledger data 3x3", meta)
        self.assertIn("cell 0:0 2 hidden [1]", meta)
        _, meta = self.launch(path, steps="wait:db,db:where:label IS NULL,wait:db")
        self.assertIn("No matching rows", meta)
        _, meta = self.launch(path, steps="wait:db,db:where:id > 10,wait:db,db:table:first_row,wait:db")
        self.assertIn("@database first_row data 1x3", meta)

    def test_text_database_extension_stays_editable(self):
        path = self.fixture("notes.db", "ordinary text")
        text, meta = self.launch(path, steps="goto:1:1,type:X")
        self.assertEqual(text, "Xordinary text")
        self.assertNotIn("@database", meta)


class FontPreviewTests(AppTestCase):
    fonts = Path("/System/Library/Fonts")

    def test_collection_face_and_sample_leave_file_untouched(self):
        path = self.folder / "Collection.TTC"
        original = (self.fonts / "Helvetica.ttc").read_bytes()
        path.write_bytes(original)
        _, meta = self.launch(path, steps="wait:font,font:sample:Привет Modest!,font:face:2", args=("-statusBar", "YES"))
        self.assertIn("@status Helvetica · Bold · ", meta)
        self.assertRegex(meta, r"glyphs \| face 2/\d+ \| specimen \| top 0 \| Привет Modest!")
        self.assertIn("@render no button", meta)
        self.assertEqual(original, path.read_bytes())

    def test_variable_font_weight_changes_the_rendered_specimen(self):
        path = self.fonts / "NewYork.ttf"
        def render(weight):
            snapshot = self.work / f"weight-{weight}"
            _, meta = self.launch(path, steps=f"wait:font,font:weight:{weight}", MODEST_SNAPSHOT=str(snapshot))
            self.assertIn(f"New York · {weight} · ", meta)
            return Path(str(snapshot) + ".font.png").read_bytes()
        self.assertNotEqual(render(500), render(800))

    def test_sample_field_updates_as_you_type_and_clearing_restores_default_specimen(self):
        path = self.fonts / "Monaco.ttf"

        def render(name, steps):
            snapshot = self.work / name
            _, meta = self.launch(path, steps="wait:font" + steps, MODEST_SNAPSHOT=str(snapshot))
            self.assertNotIn("@asked", meta)
            return Path(str(snapshot) + ".font.png").read_bytes()

        default = render("default", "")
        self.assertNotEqual(default, render("custom", ",font:sample:Modest"))
        self.assertEqual(default, render("cleared", ",font:sample:Modest,font:sample:"))

    def test_glyph_grid_scrolls_and_keeps_the_sample_when_returning_to_the_specimen(self):
        path = self.fonts / "Monaco.ttf"
        _, meta = self.launch(path, steps="wait:font,font:glyphs,font:end")
        self.assertRegex(meta, r"@font Monaco .*glyphs \| top [1-9]")
        _, meta = self.launch(path, steps="wait:font,font:sample:Example,font:glyphs,font:end,font:specimen")
        self.assertIn("specimen | top 0 | Example\n", meta)

    def test_font_in_the_tree_gives_way_to_text(self):
        path = self.folder / "a.ttf"
        path.write_bytes((self.fonts / "Apple Braille.ttf").read_bytes())
        steps = f"open:{self.folder},wait:400,tree:a.ttf,wait:font"
        _, meta = self.launch(steps=steps)
        self.assertRegex(meta, r"@font Apple Braille .*\| glyphs \|")
        text, meta = self.launch(steps=steps + ",tree:first.txt,wait:300")
        self.assertIn("@font off", meta)
        self.assertEqual(text, "Alpha beta\r\nalpha\r\n")

    def test_oversize_font_is_rejected_without_registration(self):
        path = self.folder / "large.ttf"
        path.write_bytes((self.fonts / "Monaco.ttf").read_bytes())
        with path.open("r+b") as file:
            file.truncate((128 << 20) + 1)
        _, meta = self.launch(path, steps="wait:font")
        self.assertIn("@font failed", meta)

    def test_bad_font_does_not_open_as_editable_text(self):
        path = self.fixture("broken.woff2", "invalid font")
        text, meta = self.launch(path, steps="wait:font")
        self.assertIn("@font failed", meta)
        self.assertEqual(text, "")
        self.assertEqual(path.read_text(), "invalid font")


class PictureTests(AppTestCase):
    """A picture file shown as the picture: its size and zoom, the chessboard and the grid, and what is not a picture after all."""
    # (the toggles are remembered: every run starts from the same two, whatever the last one left)
    BAR = ("-statusBar", "YES", "-pictureChessboard", "YES", "-pictureGrid", "NO")

    def picture(self, meta):
        return next(l for l in meta.splitlines() if l.startswith("@picture "))[9:]

    def show(self, path, steps="wait:100", **more):
        _, meta = self.launch(path, steps="wait:600," + steps + ",wait:300", args=more.pop("args", self.BAR), **more)
        return meta

    def test_a_picture_file_is_shown_whole_and_no_larger_than_it_is(self):
        small = self.folder / "small.png"
        small.write_bytes(png(40, 20))
        meta = self.show(small)
        self.assertTrue(self.picture(meta).startswith("40x20 PNG | 100% | fit | chessboard"), self.picture(meta))
        self.assertIn("@status 40 × 20 | PNG, 100%", meta)
        self.assertIn("@tabs [small.png]", meta)
        large = self.folder / "large.png"
        large.write_bytes(png(6000, 3000))
        shown = self.picture(self.show(large))
        self.assertTrue(shown.startswith("6000x3000 PNG | "), shown)
        self.assertIn("| fit |", shown)
        self.assertLess(float(shown.split(" | ")[1].rstrip("%")), 100)   # narrowed to the window
        self.assertRegex(shown, r"at (0,\d+|\d+,0) ")  # touches at least two edges

    def test_zoom_steps_actual_size_and_fit(self):
        path = self.folder / "p.png"
        path.write_bytes(png(40, 20))
        zoom = lambda steps: self.picture(self.show(path, steps)).split(" | ")[1]
        self.assertEqual(zoom("picture:in"), "150%")
        self.assertEqual(zoom("picture:in,picture:in"), "200%")
        self.assertEqual(zoom("picture:out"), "67%")
        self.assertEqual(zoom("picture:zoom:800,picture:actual"), "100%")
        self.assertEqual(zoom("picture:zoom:999999"), "6400%")          # kept within the range
        self.assertEqual(zoom("picture:zoom:0.001"), "2%")
        shown = self.picture(self.show(path, "picture:zoom:800,picture:fit"))
        self.assertIn("100% | fit", shown)
        self.assertNotIn("| fit", self.picture(self.show(path, "picture:in")))   # a zoom of one's own no longer follows the window

    def test_the_fit_button_goes_between_the_whole_picture_and_its_real_size(self):
        path = self.folder / "large.png"
        path.write_bytes(png(6000, 3000))
        self.assertIn(" | 100% | ", self.picture(self.show(path, "picture:toggle")))
        self.assertIn("| fit |", self.picture(self.show(path, "picture:toggle,picture:toggle")))
        self.assertIn(" | 100% | ", self.picture(self.show(path, "toolbarpress:picturefit")))
        small = self.fixture_png("s.png", 40, 20)
        self.assertNotIn("chessboard", self.picture(self.show(small, "toolbarpress:picturechess")))
        self.assertIn("grid", self.picture(self.show(small, "toolbarpress:picturegrid")))
        self.assertIn("chessboard", self.picture(self.show(small, "toolbarpress:picturechess,toolbarpress:picturechess")))

    def fixture_png(self, name, w, h):
        path = self.folder / name
        path.write_bytes(png(w, h))
        return path

    def test_chessboard_and_grid_are_switched_on_the_spot(self):
        path = self.fixture_png("p.png", 6, 4)
        self.assertIn("chessboard", self.picture(self.show(path)))
        self.assertNotIn("chessboard", self.picture(self.show(path, "picture:chess")))
        self.assertIn("grid (too small to show)", self.picture(self.show(path, "picture:grid")))
        self.assertIn("| grid |", self.picture(self.show(path, "picture:zoom:1600,picture:grid")))
        self.assertNotIn("grid", self.picture(self.show(path, "picture:zoom:1600")))

    def test_a_zoomed_picture_is_panned_and_drawn_from_what_is_in_sight(self):
        path = self.fixture_png("large.png", 6000, 3000)
        shown = self.picture(self.show(path, "picture:actual,picture:pan:-99999:-99999,picture:pan:500:300"))
        at = shown.split("at ")[1].split(" | ")[0]
        self.assertEqual(at, "-500,-300")
        w, h = map(int, shown.split("tile ")[1].split(" | ")[0].split("x"))
        self.assertLess(w * h, 6000 * 3000 / 2)                         # not the whole picture: what the view shows, and a margin
        self.assertEqual(self.picture(self.show(path, "picture:actual,picture:pan:-99999:-99999")).split("at ")[1].split(" | ")[0], "0,0")

    def test_pictures_walked_through_in_the_tree_take_one_tab(self):
        a, b = self.fixture_png("a.png", 10, 10), self.fixture_png("b.png", 30, 10)
        _, meta = self.launch(steps=f"open:{self.folder},wait:400,tree:a.png,wait:500,tree:b.png,wait:600")
        self.assertTrue(self.picture(meta).startswith("30x10 PNG"), self.picture(meta))
        self.assertIn("@tabs [b.png]", meta)
        text, meta = self.launch(steps=f"open:{self.folder},wait:400,tree:a.png,wait:500,tree:first.txt,wait:400")
        self.assertEqual(text, "Alpha beta\r\nalpha\r\n")                # and a text file after it is the editor again
        self.assertIn("@picture off", meta)

    def test_arrows_in_the_tree_stay_the_trees_over_a_picture(self):
        self.fixture_png("a.png", 10, 10), self.fixture_png("b.png", 30, 10)
        walk = f"open:{self.folder},wait:400,tree:a.png,wait:500,treedo:focus,treedo:down,wait:600"
        _, meta = self.launch(steps=walk)
        self.assertTrue(self.picture(meta).startswith("30x10 PNG"), self.picture(meta))
        self.assertNotIn("keys", self.picture(meta))                     # the picture shown did not take the keyboard
        _, meta = self.launch(steps=walk + ",press:down,wait:600")
        self.assertIn("@picture off", meta)                              # and the next arrow went on down the tree, to a text file
        self.assertIn("keys", self.picture(self.show(self.fixture_png("c.png", 10, 10))))   # opened by itself, it has them

    def test_info_tells_the_file_and_the_image(self):
        meta = self.show(self.fixture_png("p.png", 6, 4))
        info = next(l for l in meta.splitlines() if l.startswith("@info "))
        self.assertIn("File: Name = p.png; Kind = PNG; Size = ", info)
        self.assertIn("Image: Dimensions = 6 × 4 px", info)
        self.assertIn(" | PNG: ", info)                                  # the file's own block of metadata, as it is
        self.assertNotIn("@info shown", meta)
        self.assertIn("@info shown ", self.show(self.folder / "p.png", steps="toolbarpress:pictureinfo"))
        self.assertNotIn("@info shown", self.show(self.folder / "p.png", steps="toolbarpress:pictureinfo,toolbarpress:pictureinfo"))

    def test_the_render_button_is_for_a_drawing_and_not_for_a_raster_picture(self):
        note = self.folder / "note.md"
        note.write_text("# Note\n")
        self.fixture_png("b.png", 30, 10)
        _, meta = self.launch(note, steps=f"open:{self.folder},wait:400,tree:b.png,wait:600")
        self.assertTrue(self.picture(meta).startswith("30x10 PNG"), self.picture(meta))
        self.assertIn("@render no button", meta)                         # though the tab under the picture is Markdown's
        _, meta = self.launch(note, steps=f"open:{self.folder},wait:400,tree:b.png,wait:500,tree:note.md,wait:500")
        self.assertIn("@render button", meta)
        drawing = self.folder / "d.svg"
        drawing.write_text('<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10"/></svg>')
        self.assertIn("@render button", self.show(drawing))

    def test_oversize_picture_is_rejected_on_launch_and_open(self):
        path = self.folder / "large.png"
        path.write_bytes(png(40, 20))
        with path.open("r+b") as file:
            file.truncate((256 << 20) + 1)
        for initial, steps in [(path, "wait:500"), (self.first, f"open:{path},wait:500")]:
            with self.subTest(initial=initial.name):
                _, meta = self.launch(initial, steps=steps)
                self.assertIn("@picture off", meta)
                self.assertIn("@notice large.png:", meta)
                self.assertEqual(path.stat().st_size, (256 << 20) + 1)

    def test_a_file_that_is_no_picture_says_it_is_not_text(self):
        path = self.folder / "broken.png"
        path.write_bytes(b"\x89PNG\r\n\x1a\n\0\0\0\0garbage\0\0")
        meta = self.show(path)
        self.assertIn("@picture off", meta)
        self.assertIn("@notice broken.png:", meta)

    def test_typing_changes_nothing_and_the_file_is_as_it_was(self):
        path = self.fixture_png("p.png", 40, 20)
        before = path.read_bytes()
        meta = self.show(path, "press:x,press:return,save")
        self.assertEqual(path.read_bytes(), before)
        self.assertIn("@tabs [p.png]", meta)

    SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="120" height="80" fill="teal"/></svg>\n'

    def test_svg_is_its_picture_while_rendering_is_on_and_its_text_otherwise(self):
        path = self.fixture("mark.svg", self.SVG)
        text, meta = self.launch(path, steps="wait:700", args=("-renderMarkdown", "YES"))
        self.assertEqual(text, self.SVG)
        shown = self.picture(meta)
        self.assertRegex(shown, r"^(120x80|240x160) SVG \| 100% \| fit")   # a point of it to a point of the screen
        _, meta = self.launch(path, steps="wait:700", args=("-renderMarkdown", "NO"))
        self.assertIn("@picture off", meta)
        self.assertIn("@language xml", meta)


if __name__ == "__main__":
    unittest.main()
