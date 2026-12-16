# Specification test coverage

The suite includes 339 XCTest cases in `Tests/`, 138 integration tests in `scripts/test-integration.py`, and seven pixel test scenes in `scripts/test-render.py`. The integration tests drive the app with `MODEST_DO` and read its state with `MODEST_DUMP`. The pixel tests cover the editor, Markdown page, and table. Run the full suite with `scripts/test.sh`. A rule counts as covered only when a test checks its result.

The table records a review on December 15, 2026. At that point there were 201 unit tests, 68 integration tests, and six pixel scenes. The percentages are estimates from that review. The next section lists coverage added afterward.

| Chapter | Estimated coverage | Well tested | Gaps at the time of review |
|---|---|---|---|
| [documents.md](documents.md) | ≈ 45 % | auto-save, merging external changes, encodings, Back/Forward history | questions on close, reading state on launch |
| [editor.md](editor.md) | ≈ 40 % | buffer model, search and replace, undo, line commands | mouse, clipboard, search bar |
| [syntax.md](syntax.md) | ≈ 35 % | language selection, light modes, folding blocks | YAML aliases, error texts, editing thresholds |
| [views.md](views.md) | ≈ 35 % | table model (≈ 60 %), Markdown parsing (≈ 65 %) | Markdown page except parsing, view selection |
| [../tabs.md](../tabs.md) | ≈ 30 % | preview tab, external changes | group close, tab recovery |
| [tree.md](tree.md) | ≈ 25 % | line order and filters, folder reading | line above tree, ± mode, Open as Root, sidebar width |
| [rendering.md](rendering.md) | ≈ 15 % | six pixel frame baselines for editor | frame schedule, scrolling, caret, startup |
| [window.md](window.md) | ≈ 10 % | menu rebuild, folder search masks | Run, toolbar, settings, popups, window layout |

## Coverage added in the first batch

- **Editor clipboard** — `ClipboardTests`: whole line without selection, multiple carets, line per caret, undo.
- **Read-only** — `ReadOnlyTests`: 21 edit commands with and without selection, for inaccurately read, non-writable, and lazy-loaded files; same for table.
- **Indent and Line Comment** — `IndentTests`: step and tabs per file, language convention, marker position, removal, Markdown.
- **Run** — `RunnerTests` and `RunTests`: command, quotes, `package.json`, Makefile, `.command`, save before run.
- **Table** — `SheetTests`: CRLF through all edits, uneven files, one undo step for clear and paste; `ViewTests`: view selection, write to file in cp1251 and CRLF, sort does not touch file, header via tab switch, search.
- **Markdown page** — `ViewTests`: blocks, copy text, file links, anchor and network, size; keys do not change file. `MarkdownBlocksTests`: reference links and their definitions, footnotes and their numbering, alerts, pictures in a line, character references, HTML tags' parts; files named as agents name them (`@path`, `path:line`, a file's name in code); `ViewTests`: such a file opened at its line, found in the folder above, a missing one left text; a footnote's link and ↩, a code label left out of a copy, a table's wrapped cells. Pixel baselines `markdown` (page) and `table`.
- **Go to File** — `FileQueryTests`: word beginnings, adjacent letters, output order, folders, line and column.
- **Session recovery** — `SessionTests`: tabs, folder, caret, lazy read of background tab, missing file.
- **Questions** — `QuestionTests`: unsaved on tab close (Save, Don't Save, cancel, group close until first 'no'), Reload from Disk, Reopen with Encoding, Save in UTF-8, cancel Convert, Go to Line, trash, table lines; `DocumentTests`: Overwrite and Recreate. Became possible after moving questions from `NSAlert` to `Popup.Question` with answers from `MODEST_ANSWER`.
- **Pictures** — `PictureInfoTests`: the file's, the image's and the camera's rows, names in words, values as text; `PictureTests`: the info line and its popup, the formatting button for SVG only, fitting and zoom steps, actual size and fit, chessboard and grid, panning and a texture of only what is in sight, one tab while walking the tree, the tree's arrows staying the tree's, an unreadable file, SVG as a picture and as text.
- **Block guide and tag pair** — `GuideTests`: YAML and Python by indent, JSON between braces, XML and HTML by tags (including no indent and single line), Swift, CSS, Ruby, absence in prose (lines `@guide` and `@pair` in dump).
- **Tree** — `TreeHeadTests`: `@treehead`, ↑ and ↩, root, ± mode. `AliasTests`: YAML aliases.

## Not tested at all

- Steps `sidebarwidth:`, `click:` exist but are not used; `@peek` does not read any test.
- Moving to Trash (the test does not place files there) and the fact that it closes tabs.
- Real mouse, cursors, caret blinking, toolbar glass, smooth scrolling.

## Major Gaps

List at the time of verification, by risk: first, loss or corruption of text. Closed by the first batch — higher up.

**Verified by XCTest without a window**
1. Editor clipboard: Cut without selection deletes a line, Paste with multiple carets. Need to extract text from `NSPasteboard`, like `chosenText` / `paste(_:)` for a table.
2. Read-only for all edit paths (commands on lines, replace, color selection; in a table — cell, column name, clear, insert) and prohibition of editing during load. Currently only typing is verified.
3. Table on a file with CRLF and non-UTF-8: all `SheetTests` go to `\n` and UTF-8.
4. Undo steps for clearing and inserting a range in a table; deleting and inserting a column in an uneven file.
5. `Runner.command(for:firstLine:)` and `targets(for:text:)`: incorrect command or quotes will execute in the terminal.
6. Disk conflict: Reload leaves edits in Undo, Keep Mine → Save asks Overwrite; clean tab accepts external version; file disappeared and reappeared.
7. `detectIndent`: incorrect step or tabs corrupt indentation in the entire file.
8. Line Comment: current test will pass with any marker and insertion point.
9. Folding during edits (block shift, unfolding affected, caret inside folded), merging typing in undo.
10. Rollback Lines for added and deleted lines; syntax errors (silent SQL and Groovy, texts, limit 300).
11. Ranking and limits for folder search; IDEA keymap table as data; geometry of `ScrollBar`.

**Verified only by integration run (`MODEST_DO`)**
1. Move to Trash closes tabs, including those with unsaved text.
2. Reopen with Encoding and Reload from Disk lose edits and undo.
3. Session restoration: tabs, folder, caret after launch (writing side covered).
4. View selection: which file becomes a table or page, file larger than 1 MB, table header via tab switch.
5. Markdown page: copy text, links and anchors, size — and pixel reference `.page.png`.
6. File tree: `@treehead`, ± mode, ↩ stack, Open as Root, minimum sidebar.
7. Go to Declaration: YAML, Java and Groovy aliases, `tsconfig`, `node_modules`; fixtures are in `output/navigation-lab/`.
8. Search bar: counter, selection as query or area, Replace.

**Not automated**
- Real mouse, cursors, caret blinking, toolbar glass, smooth scrolling; appearance of popups themselves (only by screenshot of a real window).
- Question on exit and window close: no step for them.
