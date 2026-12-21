# Specification test coverage

The suite includes 388 XCTest cases in `Tests/`, 197 integration tests in `scripts/test-integration.py`, and seven pixel test scenes in `scripts/test-render.py`. The integration tests drive the app with `MODEST_DO` and read its state with `MODEST_DUMP`. The pixel tests cover the editor, Markdown page, and table. Run the full suite with `scripts/test.sh`. A rule counts as covered only when a test checks its result.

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
- **HTML preview** — `HTMLPreviewTests` checks local CSS, SVG, UTF-8, opt-in JavaScript, menu actions, independent image and style controls, restricted APIs, local resource boundaries and isolation of cookies, local storage and session storage. `ViewTests` checks combined preview options, rendered search, switching tabs, previewing unsaved edits and opening large HTML as source. `ViewTests` and `DocumentTests` check that script permission stays with one open document and resets on close or external replacement.
- **Markdown page** — `ViewTests`: blocks, copy text, file links, anchor and network, size, rendered text search across formatting and wraps, hidden link targets, literal punctuation in code, search options and navigation, read-only search. Keys leave the file unchanged. `MarkdownBlocksTests`: reference links and their definitions, footnotes and their numbering, alerts, pictures in a line, character references, HTML tags' parts; files named as agents name them (`@path`, `path:line`, a file's name in code); `ViewTests`: such a file opened at its line, found in the folder above, a missing one left text; a footnote's link and ↩, a code label left out of a copy, a table's wrapped cells. Pixel baselines `markdown` (page) and `table`.
- **Go to File** — `FileQueryTests`: word beginnings, adjacent letters, output order, folders, line and column.
- **Tab strip** — `TabStripTests` checks that hovering a partially visible tab leaves both rounded corners transparent at either end of the strip.
- **Search panel** — `ReadOnlyTests` checks that attaching and hiding the preview preserves the transparent shadow margin.
- **Session recovery** — `SessionTests`: tabs, folder, caret, lazy read of background tab, missing file.
- **Questions** — `QuestionTests`: unsaved on tab close (Save, Don't Save, cancel, group close until first 'no'), Reload from Disk, Reopen with Encoding, Save in UTF-8, cancel Convert, Go to Line, trash, table lines; `DocumentTests`: Overwrite and Recreate. Became possible after moving questions from `NSAlert` to `Popup.Question` with answers from `MODEST_ANSWER`.
- **3D models** — `ModelTests` checks format detection, first-frame color and centering, camera limits, pointer zoom, synthetic mouse events, display menu checkmarks, unsaved draft import and replacement of the loading indicator on success and failure. Integration tests cover text and model views, display modes, dark background, camera reset, animation, binary STL, tab changes and empty scenes.
- **Pictures** — `PictureInfoTests`: the file's, the image's and the camera's rows, names in words, values as text; `PictureTests`: the info line and its popup, the formatting button for SVG only, fitting and zoom steps, actual size and fit, chessboard and grid, panning and a texture of only what is in sight, one tab while walking the tree, the tree's arrows staying the tree's, an unreadable file, SVG as a picture and as text.
- **Block guide and tag pair** — `GuideTests`: YAML and Python by indent, JSON between braces, XML and HTML by tags (including no indent and single line), Swift, CSS, Ruby, absence in prose (lines `@guide` and `@pair` in dump).
- **Side by Side** — `SplitDiffTests` checks line pairing across separate hunks, change highlights, wrapped row heights, copying without gaps, search navigation, scroll and caret restoration, and the View command. `TreeHeadTests` exercises both context menus, the View toggle, other files in the same review, synchronized scrolling with and without wrapping, shared search counts and returning to a rendered SVG.
- **Image comparison** — `ImageComparisonTests` checks pixels in all four modes, synthetic divider dragging, synchronized zoom and pan, hold previews, threshold changes, alpha, edge-to-edge fitting of resized versions, native top-left alignment, transparent padding and a single changed pixel at fit size. `TreeHeadTests` checks Git revisions with a modified working copy, selected and skipped changes, added and deleted images, picture toolbar actions, committed metadata, invalid blobs, SVG source search and leaving review.
- **Commit review** — `EditingTests` checks line numbers across hunks, missing newline markers, syntax from each revision, language changes on rename, tab alignment and copying source text without Git headers or line prefixes. `KeymapTests` checks the minus key’s display and stored binding. `TreeHeadTests` covers paging with retained selection, message and hash search, synthetic double-click, renames, root commits, nonadjacent selection, sidebar hashes, historical content and returning to unsaved edits. It compares ± and review rows and checks compact paths, combined edits and deletions, reverted paths, root additions, renames with name reuse, skipped edits, overlapping patches in a single tab, tree navigation, and restoration of the previous filter. It also checks preview reuse, keeping and closing diff tabs, closing individual documents and all other tabs while viewing an image diff, switching back to a document, Find in a diff, the sidebar date and time to the minute, single-commit subject, selection count and tooltip, opening details with the info button or caption, tags and branch tips, stepping through a selection or the branch after a hash search, reopening history, and revealing the active document when exiting through the sidebar. `DirectoryTests` checks that cancelling a history query terminates its process and prevents further commands.
- **Tree** — `ProjectTests` verifies that Compact Folders skips full listings of subfolders containing a single file. `DirectoryTests` checks the shared sidebar and Markdown outline layout, disclosure width and indentation. `TreeHeadTests`: `@treehead`, ↑ and ↩, root, ± mode, slow folder progress during expansion and collapse, clicks near both edges of disclosure buttons on nested folders, Git island spacing and last-row clearance, status and diff bar heights at minimum sidebar width, scope selection during history and review, Git filter visibility during review and reset on root changes, file navigation wrapping in both directions, immediate typing after ↑ and disclosure clicks, clearing the last search character and starting a new query. `AliasTests`: YAML aliases.

## CSV and TSV

`SheetTests` covers multiline edits, undo, quoted clipboard values, literal quotes, column colors, selection through sorting, synthetic mouse events on a header, the single header toggle in each menu and source positions. `ViewTests` covers keyboard entry across a selection, cancellation, undo, the format menu, tab restoration, the render button round trip, CRLF edits and late columns in a staged load.

## Not tested at all

- The `click:` step is unused and `@peek` does not read any test.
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
