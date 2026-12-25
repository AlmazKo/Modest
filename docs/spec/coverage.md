# Specification test coverage

The suite includes 477 XCTest cases in `Tests/`, 232 integration tests in `scripts/test-integration.py`, and seven pixel test scenes in `scripts/test-render.py`. The integration tests drive the app with `MODEST_DO` and read its state with `MODEST_DUMP`. The pixel tests cover the editor, Markdown page, and table. Run the full suite with `scripts/test.sh`. A rule counts as covered only when a test checks its result.

The full suite also runs the sanitizer checks. Use `scripts/test.sh --sanitizers` for just these two builds. AddressSanitizer and UndefinedBehaviorSanitizer run together on the full XCTest suite. ThreadSanitizer runs separately on file handling, asynchronous parsing, previews and SQLite. The test hosts use separate bundle identifiers and build directories.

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

## Safety regression tests

- **Document versions.** `DocumentTests` uses a startup barrier to replace the file after the initial read, restores the exact timestamp after an in-place write, and renames a file during staged decoding. The tests verify disk contents and unsaved state, including the final line beyond the first megabyte.
- **Network isolation.** `ViewTests` starts a loopback HTTP server on an ephemeral port. A control request must reach the server. Images, stylesheets, scripts, frames, form posts and fetch must produce no requests in either JavaScript mode. The script-enabled case also checks the rejected fetch.
- **Sandbox profiles.** `DirectoryTests` runs each production profile with a test shell as the sole allowed executable. The shell must start successfully and its attempts to fork or replace itself with another executable must fail.
- **Resource budgets.** `HTMLPreviewTests` checks shared page bytes, request counts, pending slots and cancellation. `SQLiteTests` checks WAL snapshot size and query interruption. `ModelTests` checks frame bounds and incomplete worker replies. Picture and font tests cover oversized files and image allocation limits.

## Coverage added in the first batch

- **Editor clipboard** — `ClipboardTests`: whole line without selection, multiple carets, line per caret, undo.
- **Read-only** — `ReadOnlyTests`: 21 edit commands with and without selection, for inaccurately read, non-writable, and lazy-loaded files; same for table.
- **Indent and Line Comment** — `IndentTests`: step and tabs per file, language convention, marker position, removal, Markdown.
- **File safety** — `AutosaveTests` checks snapshot identity, in-place changes with restored mtime and dirty tabs behind previews. `DocumentTests` covers failed Reload and Reopen and reapproval of changed JavaScript. `DirectoryTests` covers directory replacement, symlink rejection, input limits and a denied Git config write inside a disposable directory.
- **Preview limits** — `MarkdownBlocksTests` exercises deep nesting. `ModelTests` imports and renders through the sandboxed worker, including unsaved models.
- **Run** — `RunnerTests` and `RunTests`: command, quotes, `package.json`, Makefile, `.command`, save before run.
- **Atlas** — `EditorCommandTests` checks distinct glyph slots at 48 pt with triple spacing and the default allocation for small text.
- **Table** — `SheetTests`: CRLF through all edits, uneven files, one undo step for clear and paste, appearance changes that refresh glyphs and preserve column widths; `ViewTests`: view selection, write to file in cp1251 and CRLF, sort does not touch file, header via tab switch, search.
- **Language coverage** — `GrammarEditTests` checks incremental edits and undo across all 40 parsers, representative tokens in the new grammars and JSON in compact and multiline HTTP bodies. `FileTypeTests` checks Nginx path detection.
- **Lexical highlighting** — `LineLexerTests` checks Metal, GLSL and HLSL tokens, USDA multiline strings, materials, ignore patterns, file icons, Markdown fences and both sides of shader diffs.
- **HTML preview** — `HTMLPreviewTests` checks cancellable chunked resource reads, local CSS, SVG, UTF-8, opt-in JavaScript, menu actions, independent image and style controls, restricted APIs, local resource boundaries and isolation of cookies, local storage and session storage. `ViewTests` checks combined preview options, rendered search, switching tabs, previewing unsaved edits and opening large HTML as source. `ViewTests` and `DocumentTests` check that script permission stays with one open document and resets on close or external replacement.
- **Markdown page** — `ViewTests`: blocks, copy text, file links, anchor and network, size, rendered text search across formatting and wraps, hidden link targets, literal punctuation in code, search options and navigation, read-only search. Keys leave the file unchanged. `MarkdownBlocksTests`: reference links and their definitions, footnotes and their numbering, alerts, pictures in a line, character references, HTML tags' parts; files named as agents name them (`@path`, `path:line`, a file's name in code); `ViewTests`: such a file opened at its line, found in the folder above, a missing one left text; a footnote's link and ↩, a code label left out of a copy, a table's wrapped cells. Pixel baselines `markdown` (page) and `table`.
- **Go to File** — `FileQueryTests`: word beginnings, adjacent letters, output order, folders, line and column.
- **Settings** — `SettingsWindowTests` checks section switching, the controls in General and Editor, numeric precision, arrow steps and limits, focus changes, Return and Escape. Integration snapshots cover all three sections.
- **Tab strip** — `TabStripTests` checks that hovering a partially visible tab leaves both rounded corners transparent at either end of the strip.
- **Search panel** — `ReadOnlyTests` checks that attaching and hiding the preview preserves the transparent shadow margin.
- **Session recovery** — `SessionTests`: tabs, folder, caret, lazy read of background tab, missing file.
- **Questions** — `QuestionTests`: unsaved on tab close (Save, Don't Save, cancel, group close until first 'no'), Reload from Disk, Reopen with Encoding, Save in UTF-8, cancel Convert, Go to Line, trash, table lines; `DocumentTests`: Overwrite and Recreate. Became possible after moving questions from `NSAlert` to `Popup.Question` with answers from `MODEST_ANSWER`.
- **Fonts** — `FontPreviewTests` checks collection faces, status, live sample input, clearing the field, a rendered weight change, glyph grid scrolling, navigation back to text and corrupt files.
- **3D models** — `ModelTests` checks actual glTF buffer budgets, format detection, first-frame color and centering, camera limits, pointer zoom, synthetic mouse events, display menu checkmarks, unsaved draft import and replacement of the loading indicator on success and failure. GLB fixtures cover texture orientation, material restoration, Draco attribute mapping and fallback, WebP textures and PNG fallback, truncated streams, mismatched counts and invalid indices. External glTF fixtures load Draco buffers and WebP files. glTF drafts exercise relative and embedded resources and reject paths outside the model folder. Integration tests cover GLB and glTF routing, JSON source toggling, text and model views, display modes, dark background, camera reset, animation, binary STL, tab changes and empty scenes.
- **Pictures** — `PictureInfoTests`: the file's, the image's and the camera's rows, names in words, values as text; `PictureTests`: the info line and its popup, the formatting button for SVG only, fitting and zoom steps, actual size and fit, chessboard and grid, panning and a texture of only what is in sight, one tab while walking the tree, the tree's arrows staying the tree's, an unreadable file, SVG as a picture and as text.
- **Block guide and tag pair** — `GuideTests`: YAML and Python by indent, JSON between braces, XML and HTML by tags (including no indent and single line), Swift, CSS, Ruby, absence in prose (lines `@guide` and `@pair` in dump).
- **Side by Side** — `SplitDiffTests` checks line pairing across separate hunks, change highlights, wrapped row heights, copying without gaps, search navigation, scroll and caret restoration, and the View command. `TreeHeadTests` exercises both context menus, the View toggle, other files in the same review, synchronized scrolling with and without wrapping, shared search counts and returning to a rendered SVG.
- **Image comparison** — `ImageComparisonTests` checks pixels in all four modes, synthetic divider dragging, synchronized zoom and pan, hold previews, threshold changes, alpha, edge-to-edge fitting of resized versions, native top-left alignment, transparent padding and a single changed pixel at fit size. `TreeHeadTests` checks Git revisions with a modified working copy, selected and skipped changes, added and deleted images, picture toolbar actions, committed metadata, invalid blobs, SVG source search and leaving review.
- **Commit review** — `EditingTests` checks line numbers across hunks, missing newline markers, syntax from each revision, language changes on rename, tab alignment and copying source text without Git headers or line prefixes. `KeymapTests` checks the minus key’s display and stored binding. `TreeHeadTests` covers paging with retained selection, message and hash search, synthetic double-click, renames, root commits, nonadjacent selection, sidebar hashes, historical content and returning to unsaved edits. It compares ± and review rows and checks compact paths, combined edits and deletions, reverted paths, root additions, renames with name reuse, skipped edits, overlapping patches in a single tab, tree navigation, and restoration of the previous filter. It also checks preview reuse, keeping and closing diff tabs, closing individual documents and all other tabs while viewing an image diff, switching back to a document, Find in a diff, the sidebar date and time to the minute, single-commit subject, selection count and tooltip, opening details with the info button or caption, tags and branch tips, stepping through a selection or the branch after a hash search, reopening history, and revealing the active document when exiting through the sidebar. `DirectoryTests` checks that cancelling a history query terminates its process and prevents further commands.
- **Tree** — `ProjectTests` verifies that Compact Folders skips full listings of subfolders containing a single file. `DirectoryTests` checks the shared sidebar and Markdown outline layout, disclosure width and indentation. `TreeHeadTests`: `@treehead`, ↑ and ↩, root, ± mode, slow folder progress during expansion and collapse, clicks near both edges of disclosure buttons on nested folders, Git island spacing and last-row clearance, status and diff bar heights at minimum sidebar width, scope selection during history and review, Git filter visibility during review and reset on root changes, file navigation wrapping in both directions, immediate typing after ↑ and disclosure clicks, clearing the last search character and starting a new query. `AliasTests`: YAML aliases.

## CSV and TSV

`SheetTests` covers multiline edits, undo, visible field slices with custom quotes, search highlights across multiline fields and hidden columns, truncation of wide glyphs and emoji, quoted clipboard values, literal quotes, column colors, selection through sorting, multi-key sorting, repeated labels in Finder order, stable ties, decimal commas, batched search and document notifications on edit and undo, key, width and visibility remapping through column undo and redo, asynchronous sorting during edits and tab changes, row menu actions, and hidden columns during copy, paste, clear and summation, synthetic mouse events on a header, the single header toggle in each menu and source positions. `ViewTests` covers keyboard entry across a selection, cancellation, undo, autosave and status after clearing scattered rows, the format menu, multi-key sorting with a hidden column, tab restoration, the render button round trip, CRLF edits and late columns in a staged load.

## SQLite

`SQLiteTests` checks the page size menu and its checkmark, and verifies that the shared grid exposes no mutation commands for read-only databases.

`GridPagesTests` checks combined reads, separate cache gaps, partially overlapping requests, cancellation and eviction after a jump in a virtual 100-million-row grid. `SQLiteTests` checks quoted names, metadata, unabridged table and view definitions, declared types, untyped and generated columns, views, WHERE expressions, coloring during editing, caret stability and statement boundaries, SQL, JSON and XML snippet colors, highlight.js SQL word groups, call context, SQLite parameters, incomplete values, neutral scalars, preview eligibility, CRLF offsets and JSON formatting in read-only previews, exported SQL, multi-column sorting, copying visible columns across pages, long text, BLOBs, changed files and active WAL snapshots. `DatabaseTests` checks automatic and explicit cell previews, all five page sizes, tab retention, navigation from a single-row last page, block eviction, rapid changes of scroll direction and filter, applying and clearing WHERE conditions, recovery after SQL errors, combined sorts across pages, changing and removing keys through the header menu, column visibility and reset, changing tables during a query, the structure popup on filtered and empty tables, the pinned source button, switching between fields and highlighted SQL, omitting constraints and indexes and text files with a database extension.

## Not tested at all

- The `click:` step is unused and `@peek` does not read any test.
- Moving files into the system Trash. Unit tests cover the choice to close a clean tab or retain a dirty one.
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
1. Cancelling Move to Trash leaves the file and its tab intact.
2. Reopen with Encoding and Reload from Disk request confirmation. A failed read preserves unsaved text and the close prompt.
3. Session restoration: tabs, folder, caret after launch (writing side covered).
4. View selection: which file becomes a table or page, file larger than 1 MB, table header via tab switch.
5. Markdown page: copy text, links and anchors, size — and pixel reference `.page.png`.
6. File tree: `@treehead`, ± mode, ↩ stack, Open as Root, minimum sidebar.
7. Go to Declaration: YAML, Java and Groovy aliases, `tsconfig`, `node_modules`; fixtures are in `output/navigation-lab/`.
8. Search bar: counter, selection as query or area, Replace.

**Not automated**
- Real mouse, cursors, caret blinking, toolbar glass, smooth scrolling; appearance of popups themselves (only by screenshot of a real window).
- Question on exit and window close: no step for them.
