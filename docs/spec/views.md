# File views for CSV, TSV, and Markdown

Modest can show a CSV or TSV file as an editable table (`Sheet`) and a Markdown file as a read-only page (`Page`). Both use the text in the editor buffer. Editing a cell changes that text through the editor. The Metal renderer draws both views. The table uses `SheetCanvas` and the page uses `PageCanvas`. Both inherit from `MetalCanvas`.

See the [editor](editor.md), [rendering and scrollbars](rendering.md), [syntax highlighting and the disabled inline Markdown mode](syntax.md) (`EditorView.inlineMarkdown`), [file tree](tree.md), [documents and encodings](documents.md), and [toolbar and popups](window.md).

## Mode Switching

- **One setting for both views and all files**: `Settings.renderMarkdown` (defaults key `renderMarkdown`). The default is on.
- **Toggled by**: toolbar button `render` and View → **Render Markdown** menu item (checkmark = enabled; no default shortcut). Both call `toggleRenderMarkdown`: the setting flips, the button redraws, and the view changes immediately.
- **Button and menu item exist only for files with something to show** (`EditorView.hasRendering`: Markdown language or detected CSV/TSV delimiter); for others, the button is hidden and the menu item is disabled.
- **Button appearance depends on the file**: for CSV/TSV — `tablecells`, filled (`tablecells.fill`) while the table is shown; for Markdown — crossed-out markup angle brackets while the page is shown. Table tooltips: 'The file is shown as a table: click to see its text' / 'The file is shown as text: click to show it as a table'. Markdown tooltips remain from the previous mode ('…shown without its markup…').
- **How Modest chooses the view** (`showSheet()`, called with each `updateTitle` and on switch):
  - mode enabled, file not rejected (`refused == nil`) and fully loaded (`loading == nil`) — otherwise no view;
  - editor has a delimiter (`editor.separator`) → table;
  - otherwise file language is Markdown and tab is not empty (`!doc.vacant`) → page;
  - otherwise view is removed, focus returns to the editor.
- **Files larger than 1 MB are shown as text while loading**, and become a table or page after full load (`loading == nil`).
- **The view lives as long as the same editor is on screen.** Switching tabs recreates the table or page: sorting, hidden columns, stretched widths, cell cursor, scroll position, and page selection are not preserved. Only 'first row is header' (`EditorView.sheetHasHeader`) survives tab switching.
- **Focus**: the new view immediately receives focus (`focus()`). The editor underneath is hidden (`isHidden`), and focus given to the hidden editor moves to the view (`EditorView.focusProxy`, on the next event loop iteration).
- **Text changed without view** (input in editor before switching, undo, re-reading from disk): `editor.onChange` calls `changed()` view — table recalculates columns and rows, page is re-parsed and laid out.
- **Find** works on the editor buffer. The editor caret, moved by search, file structure, or Go to Line, drives the view: table sets cursor on cell (`Sheet.follow`), page scrolls to block of that line (`Page.reveal`). The table highlights search matches. The Markdown page scrolls to the result without highlighting it.
- **Status bar**: left of position — “total count”: for table `N rows, M columns`, otherwise `N lines`. Position for table is written by `Sheet.positionStatus`, for page — by editor (its hidden caret).

How it works: `AppDelegate.showSheet()` puts view in `RootView.table` (same rectangle as editor); `textIsShown()` remembers buffer and its edit counter (`buffer.edits`) from which view was read. Why: `showSheet` comes with each `updateTitle`, and page layout is longer than frame — re-reading on each call caused scroll janks.

## Table: what counts as a table

- **TSV** — extension `.tsv` or `.tab`: separator is always tab.
- **CSV** — extension `.csv`: separator is whichever of “comma, semicolon, tab” is most frequent in first line of file; on tie — in this order; none present — comma. Why: “CSV” from spreadsheets often uses semicolon. Separator is recalculated with each `updateTitle`; if changed — table is rebuilt.
- Other extensions do not become tables.
- **Table row — file line.** No line break inside quotes: such cell is split into two table rows.
- **Quotes** (`Delimited`): separator inside `"…"` is part of cell (each `"` toggles “inside quotes”). Cell is read without surrounding quotes, `""` inside — single quote.
- **Writing value** (`Delimited.written`): only value with separator, quote, or space/tab at edges is quoted; internal quotes are doubled; line break is replaced by space.
- **Empty line at end of file** (after last `\n`) is not counted as table row.

## Table: header, columns, widths

- **First line of file — column names** (by default). Right-click on header → **First Row Is Header** disables this: first line becomes normal, columns are named `C1`, `C2`… (as in IDEA).
- **Number of columns** — maximum number of cells among first 300 lines of file (minimum one). Cells to the right of this number in longer lines are not shown.
- **Column width** — the longest cell in the sample: the first 300 rows plus up to ~300 rows at equal intervals throughout the rest of the file. No less than 3 characters, no more than 48 characters; the header name adds 2 characters for the sort arrow. Why sample the whole file: in long files, numbers grow towards the end.
- **Overflowing text** is truncated with an ellipsis (`TableLook.kept`); a tab in a cell is rendered as a space, wide characters and emojis occupy two cells.
- **Custom width** is set by dragging the right edge of the column name (zone ±4 pt, cursor ↔; no less than 4 characters). Double-clicking the edge resets the width to fit the text. Changing the font resets all custom widths.
- **Dimensions** (`TableLook`, shared with Markdown tables): cell padding 7 pt, row height — font cell + 6 pt, header 2 pt higher, lines — hairline. Font — editor's.
- **Left — file line numbers**, not table row indices: with a header, the first data row is 2. The line number strip and header do not scroll with the cells.

## Table: cursor and selection

- Cursor — one cell in a border of the theme's link color; its row is highlighted as the editor's current row. Selection — rectangle from anchor to cursor; its column names and row numbers are highlighted. In an inactive window, the border and fill are paler.
- **Mouse**: click — cursor to cell; ⇧-click and drag — selection to it; double-click — edit cell. Clicking a line number selects the entire row, dragging line numbers — multiple rows. ⌥-click on a column name selects the column (normal click — sort).
- **Keys**: arrows move the cursor, with ⇧ — extend selection; Tab / ⇧Tab — right / left; start and end of line (`moveToBeginningOfLine:` / `moveToEndOfLine:`) — first and last column; start and end of document — first and last row in the same column; Page Up / Page Down — one screen of rows. Esc collapses selection to cursor. ⌘A selects all rows entirely.
- Cursor hits table edges and skips hidden columns.
- **Go to Line** (⌘L) in a table accepts `file line:column`; if no row with that number exists in the table (e.g., it's a header) — signal.
- Cursor movement scrolls the table just enough to bring the cell out from under the header, line numbers, and edges.

## Table: cell editing

- **Open**: double-click, Return, or F2 (like in IDEA) — field with current value; typing a character on the cursor — field with that character instead of the value, caret at the end.
- **Finish**: Return — save and move to the line below; Tab / ⇧Tab — save and move right / left; Esc — cancel. Clicking another cell, scrolling, sorting, or any command on the table saves the current entry.
- **Write** — replaces a part of a file line via `EditorView.replace`: same undo, same dirty state and saving. If the value hasn't changed, no edit is made. Lines shorter than the required column are padded with delimiters up to it (`1` → `1,,x`).
- **Delete / Forward Delete** clear selected cells, lines remain. If lines are selected entirely (by number or ⌘A) — this deletes lines with a confirmation prompt.
- **Undo / Redo** (⌘Z / ⇧⌘Z) — editor undo; the open field closes without saving.
- **Read-only file**: editing a cell, column name, duplication, moving, keyboard deletion, and column operations — signal; text doesn't change (editor rejects any write).
- While the field is open, text changes from the table side aren't re-read.

How it works: field — `NSTextField` over the cell, editor font, lives for typing seconds (`Sheet.open`); `put` → `write` → `editor.replace`, during its write the table sets `applying` to not accept it as foreign. One cell — one editor edit; clearing and inserting a range go per cell per edit, but as one undo step (`EditorView.asOneStep`): the cleared or inserted range is restored entirely.

## Table rows

Line commands are taken from the editor with the same selectors — keys come from the keymap (below — default IDEA keymap).

| Action | How | What happens |
|---|---|---|
| Add below | ⇧Return (`startNewLine:`), «+» button in toolbar, right click → **Add Row Below** | line of delimiters after the cursor line in the file; cursor on it |
| Add above | ⌥⌘Return (`startNewLineBefore:`), **Add Row Above** | same, before the cursor line |
| Duplicate | ⌘D (`duplicateLine:`) | copy of each selected line below it in the file; cursor on the last copy |
| Move | ⌥⇧↑ / ⌥⇧↓ (`moveLineUp:` / `moveLineDown:`) | selected lines swap with the neighbor in the file; selection moves with them |
| Delete | ⌘⌫ (`deleteLine:`), Delete when lines are selected entirely | prompt, then file lines are deleted |
| Delete from menu | right click → **Delete Rows** | deletes selected lines immediately, without prompt |

- **«+» button** (`addRow`) visible in the toolbar, only while the table is shown.
- **In a table without lines** (one header) a new line is appended to the end of the file.
- **Movement does not go** beyond the header and the last line and **does not work in a sorted table** (signal): the order is not file-based, there is nowhere "above".
- **Confirmation before deletion** — `Popup.Question` below the selected lines: "Delete N rows?", Cancel and Delete buttons; Return — yes, Esc or click outside — no. Why not `NSAlert`: system alert — glass over the entire window.
- Deleting the last line of a file without a trailing `\n` also removes the line break before it.
- Right-click on a cell outside the selection first places the cursor on it; on a line number outside the selection — selects that line.

## Table: columns and sorting

- **Click on column name** (like in IDEA): ascending → descending → as in file. Click on the corner (above line numbers) clears sorting. The sorted column name is bold, with an arrow ↑ or ↓.
- **Sorting — view only** (`order`: table row → file row): no file row moves, left numbers remain file-based, cell editing goes to its file row.
- **How comparison works**: if all non-empty values in the column are numbers (comma is treated as decimal point), then as numbers, empty ones first when ascending; otherwise as text, by `localizedStandardCompare` (like Finder). Equal items remain in file order.
- After editing a cell, the row does not jump: order is recalculated on the next rebuild (adding a line, undo, editing from the side).
- **Header menu** (right-click on column name):
  - **Sort Ascending**, **Sort Descending** (checkmark for current), **Clear Sorting**;
  - **Rename Column** — field in place of the name; edits the cell of the first file row. Only with a header;
  - **Insert Column Left / Right** — empty column: extra separator in each line;
  - **Delete Column** — cell and its separator from each line. The last column cannot be deleted;
  - **Hide Column** — view only, width 0, file intact. The last visible column cannot be hidden;
  - **Show All Columns**;
  - **First Row Is Header** (checkmark). Right-click on the corner gives the same without specific column items.
- Inserting and deleting a column shifts sorting, hidden columns, and their widths behind it; deleting a sorted column clears sorting. Empty file lines remain empty.

How it works: inserting and deleting a column rewrites the entire text in one edit (`Sheet.rewrite`). Why: by `replace` per line — that's 200 thousand undo steps; this way — one.

## Table: clipboard, search, status bar, scrolling

- **Copy** (⌘C) — selected cells as read (without quotes): cells separated by tab, rows by `\n`. **Cut** (⌘X) — copy and clear.
- **Paste** (⌘V) — from the top-left cell of the selection right and down: text line — table row, tab — cell. Content exceeding the last row or column is discarded; no new rows are created. Values are written according to quoting rules.
- **Search results** are highlighted by the table itself via `editor.matches`: background fill under the matched part of the cell, file line position recalculated to cell position (`Delimited.shown`: surrounding and doubled quotes do not count). Match is clipped at the cell edge.
- **Editor caret drives cursor** (`Sheet.follow`): next Find match or undo places cursor on the cell where the caret ended up. Caret on header line does not move cursor.
- **Status bar** (`Sheet.positionStatus`): `file line:column`; when selecting — ` (R × C cells)`; if no more than 20,000 cells are selected, all non-empty are numbers and there is more than one — `Sum … Avg …` (up to 4 decimal places, average of non-empty). If any cell is non-numeric, no sum. Why the limit: line is calculated on every cursor move.
- **Scrolling**: gesture and wheel read common `WheelAxis` (one touch — one axis), bars — common `ScrollBar`, vertical and horizontal; frames — from display link. Mouse wheel steps by line. One empty line remains below the last line.
- **Large files**: only visible rows and columns are laid out, regardless of total row count; widths are calculated from a sample (~600 rows), sum — up to 20,000 cells. Sorting reads the entire column.

Architecture: model — `Sheet` (editor buffer, `order`, `head`/`anchor`, `hidden`, `sorted`), screen — `SheetCanvas` (all in pixels, common atlas `EditorView.atlas`, pass `GPU.pass`). Model covered by `Tests/SheetTests.swift` — no window, via `Sheet(editor:separator:)` and buffer text.

## Markdown page

- **Read-only page.** Text set, Return and Backspace — signal; space scrolls down one screen. To edit — return to text with the same button.
- Source — editor buffer: blocks parsed by own `MarkdownParser` (not syntax tree), laid out and drawn by `PageCanvas`. Page does not go to network.
- Supported: everyday part of CommonMark and tables, GitHub tasks and strikethrough.

## Page: blocks

Block is checked in this order; first match wins.

- **Front matter**: file starts with line `---`, closed by `---` or `...` — shown as YAML code block.
- **HTML comment**: block starting with `<!--`, skipped until line with `-->`. Comment in middle of paragraph remains text.
- **Fenced code block**: ``` or `~~~`, three or more characters, indent less than 4. Language is the first word after the fence. Closed by a fence of the same character, no shorter, with no words after. Unclosed fences extend to the end. The fence's indent is stripped from code lines.
- **Heading `#`…`######`**: space or end of line after hashes (`#hashtag` is a paragraph). Trailing `#`, separated by space, are discarded.
- **Thematic break**: three or more identical `-`, `*`, or `_`, with optional spaces between them.
- **Blockquote** `>`: contains any blocks, including nested blockquotes. A paragraph continues with a line without `>`.
- **List**: markers `-`, `*`, `+`, or a number (up to 9 digits) with `.` or `)`.
  - One list continues as long as indent and type (unordered or ordered) match; changing `-` to `*` or `+` does not break the list. Empty lines between items are also allowed.
  - An ordered list starts with the first item's number and counts automatically: `7.`, `8.` → 7, 8; numbers of other items are ignored. The `)` sign is displayed as a dot.
  - An item contains everything indented under its text: paragraphs, code, nested lists. A nested list is accepted with an indent smaller than the item's text but larger than its marker.
  - **Task**: an item starting with `[ ] `, `[x] `, or `[X] `.
  - A paragraph is interrupted only by an item with text, and an ordered list only by an item with number 1.
- **Table**: a line with `|`, followed by a separator line (`---`, `:--`, `:-:`, `--:`) with the same number of cells. Lines continue until an empty line or a line without `|`; short lines are padded, extra cells are trimmed. `\|` is the cell separator; `|` inside `` `code` `` does not split the cell.
- **Indented code block**: four or more spaces (tab advances to the next multiple of four). Does not interrupt a paragraph.
- **Paragraph**: lines up to an empty line or the start of another block, joined by a space. Two spaces or `\` at the end of a line preserve the line break.
  - A line of `=` under a paragraph makes it a level 1 heading; a line of two or more `-` makes it level 2.
  - A paragraph consisting of a single image — `![alt](path)` or `[![alt](path)](link)` — becomes an image block.

## Page: inline markup

- **Emphasis**: `*…*` and `_…_` for italic, `**…**` and `__…__` for bold, `***…***` for both; they can be nested. Opening marker must precede a non-space, closing marker must follow a non-space; `_` inside a word does not count (`snake_case_name`). Unmatched markers remain as text (`2 * 3 * 4`).
- **Strikethrough**: `~~…~~`; a single `~` is text.
- **Inline code**: a sequence of backticks is closed by a sequence of the same length; one space is stripped from each edge; markup inside is not parsed. An unclosed backtick is text.
- **Escaping**: `\` before an ASCII punctuation mark yields the literal character.
- **Entities**: only `&amp;` `&lt;` `&gt;` `&quot;` `&apos;` `&nbsp;` `&copy;` `&mdash;` `&ndash;` `&hellip;` `&#39;`; others remain as written.
- **Line breaks**: `<br>`, `<br/>`, `<br />`.
- **Links**: `[text](url "title")` — text is parsed as a string (bold inside works), brackets in it are paired, title is discarded, address can be taken in `<…>`. `<http://…>`, `<https://…>`, `<mailto:…>` and address `http(s)://`, written in text, are self-references; trailing `.,;:!?)` of the written address are not included.
- **Inline image** `![alt](path)` is not rendered: at its place “🖼 alt” as a link to the file.

## Page: what is missing

Remains text as written:

- footnote links `[text][ref]` and their definitions `[ref]: …`;
- footnotes `[^1]`;
- HTML inline and in blocks (`<span>…</span>` visible with tags), except `<br>` and comments;
- other entities, including numeric (except `&#39;`).

Also missing: code block language label, text wrapping in table cells (only truncation), editing anything, loading images from the network, highlighting search results.

## Page: layout

- **Size** — custom, `Settings.pageSize`: 11–24 pt, default 15. Everything is calculated from it; editor font size does not affect the page.
- **Fonts**: prose — system proportional (bold is semibold); code, in blocks and inline, — editor font at 0.9 size. Why smaller: monospace reads larger than proportional.
- **Text column width**: window minus 18 pt margins on each side and scrollbar space, but no wider than 55 text sizes (825 pt at 15) and no narrower than 240 pt. Column is flush left, not centered. Top 18 pt, bottom 40 pt.
- **Spacing**: prose line — 1.32 font height; between blocks — 0.85 text size; between list items and blocks inside an item — one third of that; before heading (not first) — another two thirds.
- **Headings**: bold, size multipliers h1 ×2, h2 ×1.5, h3 ×1.25, h4 ×1.1, h5 and h6 ×1 (h6 lighter). Under h1 and h2 — hairline across full width, like on GitHub.
- **Code block**: fill with 6 pt rounded corners (`smoothFill`), 10 pt inner padding. Long line wraps anywhere, no horizontal scrolling. Tab — 4 spaces. Line spacing and ligatures — as in editor settings.
- **Code colors** — same as these lines in the editor: `EditorView.kinds(ofLine:)` of the same file, same theme and styles. When file parsing finishes later, the page is repainted.
- **Inline code**: stepped fill (`roundedFill`, 2 pt) no higher than letters, so adjacent lines do not merge; thin space on sides.
- **Quote**: 3 pt left bar, 14 pt indent, faded text.
- **List**: markers cycle by level `•`, `◦`, `▪`; numbers aligned by dot; task is `☐` or `☑`, completed text is faded. Continuation aligns with item text.
- **Table** — view `TableLook`, shared with CSV: bold header on a line, hairline borders. Column width matches widest content, 24 to 420 pt. If it doesn't fit the page, all columns shrink proportionally, cell text is truncated with ellipsis. Alignment follows the separator line.
- **Line**: 2 px, with half spacing above and below.
- **Block image**: path is relative to file folder (or absolute), `%20` is decoded, `#…` is discarded. Displayed at native size; if wider than page, shrinks proportionally; never enlarges. Format: any supported by `NSImage` (PNG, SVG…). Loaded off-main-thread; while loading, a gray rectangle of correct size is shown.
  - If file is missing, unreadable, or network address (`://`) — shows '🖼 alt' as link (if no alt, shows path).
  - For linked image `[![alt](path)](url)`, the image is shown; the address is ignored.

For each view width, `PageCanvas.compose()` lays out the page in pixels from the top (`rows`, `grounds`, `pictures`, `spots`). CoreText (`CTTypesetter`) breaks lines and positions glyphs. Metal draws them. Each prose glyph has its own rectangle in `ProseAtlas`. Each image has its own texture at its display size (`GPU.Batch`).

## Page: selection and copying

- **Mouse**: drag selects text; dragging past top or bottom edge scrolls page with cursor. ⇧-click extends selection. Double-click selects word (letters, digits, `_`), triple-click selects layout line.
- **⌘A** selects whole page, **Esc** clears selection, **⌘C** or right-click → **Copy** copies (without selection, beeps, item disabled).
- **Copied text is plain**, without markup:
  - wrapped lines of same paragraph are joined;
  - horizontally adjacent items (table cells, marker and item text) are separated by tab;
  - adjacent lines are separated by `\n`, blocks with visible spacing are separated by empty line;
  - thin spaces around inline code are not included in text.
- Images are not selectable.
- Selection is preserved if page is re-rendered to same lines (e.g., code highlighting), and cleared if line count changes (different width, different text).

How it works: selection is by layout lines (`Place`: line and its text character); `CTLine` for each line is stored for this purpose.

## Page: links

- Cursor over a link is a hand, over text is an I-beam. Click without drag triggers: press and release on the same link.
- `#name` — scrolls to this page's heading. Name is the heading text in lowercase, spaces → `-`, letters, digits, `-` and `_` remain. For duplicate headings, the last one wins.
- `http://`, `https://`, `mailto:` — opened by the system (`NSWorkspace`).
- The rest is a file path relative to the current file's folder: the window opens it via `open(_:)` (see [documents.md](documents.md)). Another scheme with `://` or a file without a folder is a signal.

## Page: size, scrolling, re-layout

- **Bigger / Smaller / Actual Size** from View (`zoomIn:` / `zoomOut:` / `zoomReset:`) on the page change its size, not the editor font: ±1 pt within 11–24, reset is 15. Default keys are ⌃⇧. / ⌃⇧, / ⌘0. Same in Settings → **Markdown Text Size**. One setting for all pages.
- **Scrolling**: gesture and wheel (`WheelAxis`), bar (`ScrollBar`), ↑/↓ — by one editor line, Page Up / Page Down — by screen minus two lines, start and end of document.
- **Editor caret leads the page**: file structure, Find and Go to Line scroll to the block starting on this file line or earlier.
- **Re-layout** — only when: different text, different view width, theme, font, screen scale or page size changed, new code colors arrived. Code recoloring is batched with a 0.15 s delay and skipped on pages without code.
- **Cost.** The measured Markdown document took 15 ms to lay out. Drawing a frame took 0.1 ms. The renderer finds the first visible line by binary search and draws only visible lines.

## Verification

- Mode: argument `-renderMarkdown YES|NO` (not a toggle step: launch writes to shared defaults); button press is `toolbarpress:render`, «+» is `toolbarpress:addrow`.
- Table, line `@table` in dump: number of rows and columns, names, sorting, `no header`, `hidden`, cursor and anchor, top line, first 4 rows. Steps: `cell:R:C:text`, `cellgo:R:C[:+]`, `celledit:R:C`, `tablesort:C`, `tablerow:add|del|dup|up|down:R`, `tablerow:ask:R[:R2]`, `tablecol:insert|delete|hide|rename:C[:name]`, `tablecol:show`, `tablecol:header:on|off`, `tablecopy`, `tableclear`, `tablescroll:R`, `tablebar:N`. Snapshot — `<png>.table.png`. Edit field and deletion prompt visible only in the real window. Fixtures — `output/csv-lab/`.
- Page, line `@page`: number of blocks and lines, text size, images, links, height, scrolling, `opened …`, `selected "…"`, first 12 blocks. Steps: `pageline:N`, `pagelink:N`, `pageselect:R:C:R:C|all`. Snapshot — `<png>.page.png`. `MODEST_PAGE_BENCH=1` appends frame, layout and parsing times. Debug run does not open browser. Fixtures — `output/page-lab/demo.md`, `fences.md`; all at once — `samples/markdown-showcase.md`.
- Status bar — `-statusBar YES` and line `@status`.
- Tests without window: `Tests/SheetTests.swift`, `Tests/MarkdownBlocksTests.swift`.
- Hooks invoke actions, not clicks: they do not check for drag, right-click, ⌥-click, or keys.
