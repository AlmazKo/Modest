# File views

Modest shows CSV and TSV files as editable tables, SQLite databases as read-only tables, Markdown as read-only pages, images as pictures, fonts as specimens or glyph grids and 3D files as interactive models. These views use the Metal canvas. HTML pages use WebKit. Cell edits change the underlying text through the editor.

See the [editor](editor.md), [rendering and scrollbars](rendering.md), [syntax highlighting and the disabled inline Markdown mode](syntax.md) (`EditorView.inlineMarkdown`), [file tree](tree.md), [documents and encodings](documents.md), and [toolbar and popups](window.md).

## Mode Switching

- **One setting for all text previews**: `Settings.renderMarkdown` (defaults key `renderMarkdown`). The default is on.
- **Toggled by**: toolbar button `render` and View → **Show Preview** menu item (checked when enabled, ⇧⌘V in the VS Code keymap). Both call `toggleRenderMarkdown`: the setting flips, the button redraws, and the view changes immediately.
- **Button and menu item exist only for files with something to show** (Markdown, HTML, CSV, TSV, SVG or a text model); for others, the button is hidden and the menu item is disabled.
- **Button appearance depends on the file**: for CSV/TSV — `tablecells`, filled (`tablecells.fill`) while the table is shown; for Markdown — crossed-out markup angle brackets while the page is shown. Table tooltips: 'The file is shown as a table: click to see its text' / 'The file is shown as text: click to show it as a table'. Markdown tooltips remain from the previous mode ('…shown without its markup…').
- **How Modest chooses the view** (`showSheet()`, called with each `updateTitle` and on switch):
  - the mode is enabled and the file is accepted (`refused == nil`).
  - a text model begins importing immediately. Other previews wait for the full text (`loading == nil`).
  - HTML opens in WebKit once the document is loaded. Large HTML files default to source mode as described below.
  - SVG opens its picture preview.
  - editor has a table format (`editor.sheetFormat`) → table;
  - otherwise file language is Markdown and tab is not empty (`!doc.vacant`) → page;
  - otherwise view is removed, focus returns to the editor.
- **Files larger than 1 MB, except 3D previews, are shown as text while loading**, and switch to the selected preview after full load (`loading == nil`).
- The table and page are recreated when switching tabs. The tab keeps its table format and header setting. For unchanged text and format it also restores the sort, hidden columns and selection. Widths and scroll position are restored with the same font. The Markdown page loses its selection and scroll position.
- **Table to text** places one caret at the start of the active value, inside an opening quote. An existing caret inside the value keeps its exact position. The location follows the file record even after sorting. Missing fields map to the record end.
- **Text to table** selects and reveals the field at the caret, including a hidden column or a continuation of a quoted field. A caret on a separator belongs to the field on its left. A header or final empty line leaves the table cursor alone.
- **Focus**: the new view immediately receives focus (`focus()`). The editor underneath is hidden (`isHidden`), and focus given to the hidden editor moves to the view (`EditorView.focusProxy`, on the next event loop iteration).
- **Text changed without view** (input in editor before switching, undo, re-reading from disk): `editor.onChange` calls `changed()` view — table recalculates columns and rows, page is re-parsed and laid out.
- **Find** searches the visible text of a rendered Markdown page. In a CSV table it searches the editor buffer, moves the table cursor to the matching cell and highlights matches.
- **Status bar**: left of position — “total count”: for table `N rows, M columns`, otherwise `N lines`. Position for table is written by `Sheet.positionStatus`, for page — by editor (its hidden caret).

How it works: `AppDelegate.showSheet()` puts view in `RootView.table` (same rectangle as editor); `textIsShown()` remembers buffer and its edit counter (`buffer.edits`) from which view was read. Why: `showSheet` comes with each `updateTitle`, and page layout is longer than frame — re-reading on each call caused scroll janks.

## HTML preview

- Open an `.html`, `.htm` or `.xhtml` file to view the current buffer in a nonpersistent `WKWebView`. A spinner covers the initial load. Use the source button to edit, then the globe to see the result without saving.
- Files in the lightweight HTML syntax mode (4 MiB or more on disk) open as source. The preview switch for these files affects only the current tab. If WebKit cannot load the document, Modest returns to its source.
- Each preview has a fresh nonpersistent website data store. Cookies, local storage and session storage are isolated even when two previews display the same file.
- The page loads stylesheets, fonts and images from the document folder and its subfolders. Inline styles and embedded images are supported. Remote resources, form submissions and navigation away from the document are disabled. Fragment links stay on the page.
- Open **HTML Preview Options** with the sliders beside the source button or from the **View** menu. **Use Page Styles** and **Show Images** start on. Turn them off independently to block stylesheet and font loads, inline CSS or image loads. Inline SVG markup remains part of the document.
- **Enable JavaScript** starts off. Enable it only for trusted pages and local dependencies. It runs inline scripts, event handlers and local `.js` and `.mjs` files. The toolbar button is highlighted while scripts are enabled.
- Changing an option recreates the preview with a fresh data store. Switching tabs preserves the options. Editing the HTML disables scripts. Changing the path, reopening the document or applying an external edit resets the options. These permissions are never saved in session state.
- The first load after enabling JavaScript records SHA-256 digests of the local scripts served to WebKit. When that load finishes or the preview closes, the list closes. A changed or newly requested script is denied and the preview restarts with scripts off. Enable scripts again to approve the current dependencies.
- A preview opens local files beneath a pinned document directory without following symbolic links. It reads one at a time and cancels stopped requests between chunks. The limits are 32 MiB for the UTF-8 document or any one asset, 128 MiB of responses and 4,096 asset requests per preview, with at most 256 requests pending.
- Enabling scripts keeps the content security policy for network requests, frames and workers. Camera, microphone and location access remain disabled. The preview has no script bridge to editor commands.
- ⌘F uses WebKit to find visible text. Match Case, Next and Previous work in preview. Switch to source for a result count, whole words, regular expressions and replacement.
- Zoom commands change the page scale. Actual Size resets both page zoom and pinch magnification. Switching tabs closes the preview and leaves the editor buffer and undo history intact.

## SQLite databases

- Open a file with the SQLite 3 signature to browse its tables and views. A text file named `.db` still opens as text. The viewer reads through the system SQLite library and never writes to the database.
- Pick a table or view on the left. Click ⓘ next to its name to open **Table Structure**. The scrollable popup lists only field names and declared types in schema order, including columns hidden in the grid. Fields without a declared type show only their name. Its text is selectable. Press Escape or click outside to dismiss it. The grid keeps its selection, scroll position, filter and sort order.
- The source button stays in the upper-right corner as the popup resizes or scrolls. Click it to see the CREATE TABLE or CREATE VIEW statement from `sqlite_schema.sql` and click again to return to the fields. The read-only text uses lightweight SQL highlighting and preserves comments and spacing as returned by SQLite. You can select and copy it. Modest hides the button if no definition is available. The definition is cached until you switch tables or reload.
- Right-click a heading to **Hide Column**, toggle individual columns in **Columns**, or **Show All Columns**. The top-left corner also offers the list and reset. At least one column stays visible. Switching tables or reloading restores all columns. Hiding columns preserves widths, sorting and pagination. The status bar counts visible columns.
- Type a SQLite expression such as `status = 'Ready' AND weight > 25` in the **WHERE** field and press Return. A leading `WHERE` and a final semicolon are optional. SQL tokens are colored as you type for expressions up to 16 KiB. Coloring does not execute the expression. The field accepts one condition without SQL comments or unbound parameters. Clear it to show all rows. The grid refreshes as soon as the filtered rows arrive, even when the pointer stays still. SQLite errors appear in the grid and the expression stays editable.
- Hidden columns can still be used in a condition. Picking another table or reloading clears it.
- Click a heading to cycle through ascending, descending and original order. To break ties, right-click another heading and choose **Add to Sort (Ascending)** or **Add to Sort (Descending)**. For example, sort by state, then add amount descending to see the largest amount first within each state. Shift-click also adds, reverses or removes a key. Arrows show direction and superscript numbers show priority.
- Right-click an active heading to change its direction without changing priority. **Remove from Sort** drops just that column when several keys are active. **Clear Sorting** or a click on the top-left corner clears all keys. An ordinary click starts a new single-column sort when several keys are active. Filtering and sorting happen before pagination.
- **Copy SQL** on a heading or cell copies a read-only SELECT for the visible columns, applied WHERE condition and sort order across all pages. Hidden columns still participate in filters and sorting. The query has no page limit or offset.
- Scroll continuously, use the arrows or click the page number to jump. The small down chevron beside the page number opens **Rows per Page**. Only the menu shows the selected size, marked with a check. It offers 500, 1,000 (default), 5,000, 10,000 and 100,000 rows. Changing the size updates the page number without moving the viewport or selection. The size stays with the open database across table changes, reloads and tab switches.
- The last page may contain just one row. An explicit jump keeps the requested page number until the next vertical scroll, even when the viewport also shows earlier rows.
- The grid caches SQLite data in blocks of up to 256 rows, fewer for wide tables, regardless of page size. Only visible blocks and their immediate neighbors are cached. Adjacent missing blocks share one query. A scroll keeps a pending query if any of its blocks are still needed and drops obsolete blocks when the query completes. Sorting runs in SQLite and the reload button shows progress if the first block takes longer than 150 ms. The initial rows appear before the full count finishes. SQLite uses LIMIT and OFFSET, so deep jumps and sorts without indexes can be slower. Changing tables or filters cancels pending reads.
- Data grid colors follow the active theme. Text and numbers share the normal foreground, SQL NULL uses the comment color and BLOB labels use the folded text color. Text that looks like a SQL statement, a JSON object or array, or XML shows syntax colors both inline and in the full preview. The page reader scans only the displayed prefix for inline colors. Incomplete values can still be colored. Highlighting builds no syntax tree and reports no errors.
- Select and copy visible cells as TSV, including across page boundaries. Double-click, Return and F2 open a read-only preview only for JSON objects and arrays, multiline text or text wider than 36 display columns (the automatic text width limit). Other cells stay selected. Choose **View Value** from the context menu to inspect any value, including BLOBs.
- Compact single-line JSON objects and arrays up to 256 KiB are indented for display when nesting and expanded size permit. Keys, escapes and numbers retain their original spelling and order. The grid still copies the stored value. Supported image BLOBs open in the picture renderer. Other BLOBs show a hex prefix. Copy uses the BLOB size label. A grid cell shows up to 320 bytes of text. Full text reads are limited to 4 MiB per cell, BLOB previews to 16 MiB and 16 megapixels, copies to 100,000 cells and 16 MiB.
- The system SQLite library opens the database read-only. In WAL mode Modest reads a private temporary copy of the database and log to keep sidecars out of the source directory. The database and log must fit within 8 GiB together for this copy. SQLite checks cancellation and a 15-second deadline every 2,000 virtual machine steps. Use Reload to take a fresh snapshot. If the file changes during a direct read, reload before continuing.

CSV, TSV and SQLite share `GridCanvas` for layout, drawing, scrolling, selection, resizing, menus, sorting controls and keyboard navigation. Each `GridSource` supplies the visible cells and applies the requested order. CSV and TSV reorder displayed records. SQLite translates the ordered keys to SQL and reloads the first page. The shared cell editor handles typing, previews, confirmation and cancellation. Sources opt into value edits with `GridEditing` and can add row operations with `GridRowEditing` and schema operations with `GridColumnEditing`. Only `Sheet` enables these capabilities. SQLite stays read-only and adds value previews and **Copy SQL**. `GridPages` retains visible pages plus one on each side and cancels obsolete loads. `DatabaseView` uses that cache while `SQLiteFile` reads rows on background tasks.

## Table: what counts as a table

- **Table Format** opens from the sliders in the toolbar or the header context menu. It changes how the current tab reads the same bytes. The toolbar menu includes **First Row Is Header**. In the header context menu this option appears once, directly below the format submenu. Closing the tab forgets the choices.
- **Automatic** uses a tab for `.tsv` and `.tab`. For `.csv` it samples up to eight records in the first 32 lines and ignores punctuation inside quoted fields. It prefers a separator present in more records, then more occurrences, then comma, semicolon, tab and pipe in that order. Detection runs on load and on a format choice. Typing does not switch formats.
- **Separator** can be set to comma, semicolon, tab or pipe for any of the three extensions. Other extensions do not become tables.
- **Quote character** defaults to double quotes. Single quotes and **None** are also available. A quote opens at the start of a field. Two matching quotes inside it stand for one literal quote. With **None**, quotes are ordinary text.
- **A row is one record.** Separators and newlines inside quotes belong to the value. The grid shows a newline as ↵. Row numbers identify the first physical line. Go to Line also accepts a continuation line. Row and column commands operate on whole records.
- An unclosed quote makes the table read-only. The status bar and format menu show a warning. Fix it in the source or change the quote setting.
- **Writing a value** quotes it when it contains a separator, quote, newline or surrounding whitespace. Embedded quotes are doubled. When quoting is disabled, an edit or paste requiring an embedded separator or newline is rejected as a whole.
- **Empty line at end of file** (after last `\n`) is not counted as table row.

## Table: header, columns, widths

- **First line of file — column names** (by default). Right-click on header → **First Row Is Header** disables this: first line becomes normal, columns are named `C1`, `C2`… (as in IDEA).
- **Number of columns** uses the widest record in the file, with at least one column. Staged loads prepare the record index on the background queue.
- **Column width** — the longest cell in the sample: the first 300 rows plus up to ~300 rows at equal intervals throughout the rest of the file. No less than 3 characters, no more than 48 characters; the header name adds 2 characters for the sort arrow. Why sample the whole file: in long files, numbers grow towards the end.
- **Overflowing text** ends with an ellipsis. Tabs render as spaces. Wide characters and emoji occupy two cells. The CSV and SQLite grid reuses a glyph buffer and stops at the first glyph that does not fit, keeping wide glyphs intact.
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

- **Typing** replaces every selected visible cell with the same text. This works for a single cell, a rectangle, whole rows and whole columns. The grid previews the text as you type. Hidden columns stay unchanged. Esc cancels the entire entry and keeps the selection. One Undo restores the previous values.
- **Double-click, Return or F2** opens a single cell with its existing value.
- **Finish**: Return — save and move to the line below; Tab / ⇧Tab — save and move right / left; Esc — cancel. Clicking another cell, scrolling, sorting, or any command on the table saves the current entry.
- **Write** — replaces the full field, possibly spanning several lines, via `EditorView.replace`: same undo, same dirty state and saving. If the value hasn't changed, no edit is made. Lines shorter than the required column are padded with delimiters up to it (`1` → `1,,x`).
- **Delete / Forward Delete** clear selected visible cells and leave hidden values intact. If lines are selected entirely (by number or ⌘A) — this deletes lines with a confirmation prompt.
- **Undo / Redo** (⌘Z / ⇧⌘Z) — editor undo; the open field closes without saving.
- **Read-only file**: editing a cell, column name, duplication, moving, keyboard deletion, and column operations — signal; text doesn't change (editor rejects any write).
- While the field is open, text changes from the table side aren't re-read.

How it works: field — `NSTextField` over the cell, editor font, lives for typing seconds (`GridCanvas.open`); `put` → `write` → `editor.replace`, during its write the table sets `applying` to not accept it as foreign. Typing over a selection writes contiguous runs of file records from bottom to top so multiline edits leave subsequent offsets valid. A fill, clear or paste uses one undo group (`EditorView.asOneStep`). Bulk edits and their undo or redo refresh search, document observers and the status bar after the batch, including when sorted rows are scattered across the file.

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

- Click a heading to cycle through ascending, descending and file order. Shift-click another heading to break ties, or right-click and choose **Add to Sort (Ascending)** or **Add to Sort (Descending)**. Arrows show direction and superscript numbers show priority.
- Shift-click an active heading to cycle its direction or remove it. In the header menu, **Sort Ascending** and **Sort Descending** keep the priority of an active key. **Remove from Sort** drops just that key. A plain click starts a new single-column sort when several keys are active. Click the top-left corner or choose **Clear Sorting** to reset all keys.
- **Sorting — view only** (`order`: table row → file row): no file row moves, left numbers remain file-based, cell editing goes to its file row.
- CSV and TSV scroll continuously. Small sorts run immediately (up to 512 lines, 1,024 record/key pairs and 65,536 UTF-16 units across passes). Larger sorts run in the background. The format button shows a spinner after 150 ms. The grid stays usable, a new sort supersedes the pending one and the result waits for an active cell edit to finish.
- Sorting keeps the selected records together when they still form a rectangle. If sorting splits the selection into disjoint runs, only the active cell remains selected. Dragging on a header does not start a cell selection.
- **How comparison works**: if all non-empty values in the column are numbers (comma is treated as decimal point), then as numbers, empty ones first when ascending; otherwise as text, by `localizedStandardCompare` (like Finder). Records equal across all keys remain in file order. The grid sorts one column at a time, starting with the lowest priority. For large columns with many repeated labels, it orders distinct labels once and uses their ranks for that pass. Equal labels keep the order established by earlier passes.
- After editing a cell, the row does not jump: order is recalculated on the next rebuild (adding a line, undo, editing from the side).
- **Header menu** (right-click on column name):
  - **Sort Ascending**, **Sort Descending** (checkmark for current), **Clear Sorting**;
  - **Rename Column** — field in place of the name; edits the cell of the first file row. Only with a header;
  - **Insert Column Left / Right** — empty column: extra separator in each line;
  - **Delete Column** — cell and its separator from each line. The last column cannot be deleted;
  - **Hide Column** — view only, width 0, file intact. The last visible column cannot be hidden;
  - **Columns** toggles individual columns. **Show All Columns** restores all of them. Hidden columns retain their sort priority.
  - **First Row Is Header** (checkmark). Right-click on the corner gives the same without specific column items.
- Inserting and deleting a column shifts sorting, hidden columns, and their widths behind it; deleting a sorted column removes just that key. Undo and redo restore the affected column’s visibility, width and sort priority. Empty file lines remain empty.

How it works: inserting and deleting a column rewrites the entire text in one edit (`Sheet.rewrite`). Why: by `replace` per line — that's 200 thousand undo steps; this way — one.

## Table: clipboard, search, status bar, scrolling

- **Copy** (⌘C) writes the selected visible values as TSV with double quotes to preserve embedded tabs, quotes and line breaks. **Cut** (⌘X) copies and clears.
- **Paste** (⌘V) reads quoted TSV from the top-left cell of the selection right and down. Paste skips hidden columns. Values outside the table are discarded. The selected file format governs how the values are written.
- **Search results** are highlighted by the table itself via `editor.matches`: background fill under the matched part of the cell, file line position recalculated to cell position (`Delimited.shown`: surrounding and doubled quotes do not count). Match is clipped at the cell edge.
- **Editor caret drives cursor** (`Sheet.follow`): next Find match or undo places cursor on the cell where the caret ended up. Caret on header line does not move cursor.
- **Status bar** (`Sheet.positionStatus`): `file line:column`; when selecting — ` (R × C cells)`; if no more than 20,000 cells are selected, all non-empty are numbers and there is more than one — `Sum … Avg …` (up to 4 decimal places, average of non-empty). Hidden columns are excluded from the count and calculations. If any visible cell is non-numeric, no sum. The sum is computed on each selection change. It scans only through the last selected visible column and skips hidden fields.
- **Scrolling**: gesture and wheel read common `WheelAxis` (one touch — one axis), bars — common `ScrollBar`, vertical and horizontal; frames — from display link. Mouse wheel steps by line. One empty line remains below the last line.
- **Large files** — only visible rows and columns are laid out. During drawing the CSV and TSV grid scans each record up to the last visible column and reads visible fields directly from UTF-16, collapsing doubled quotes as needed. Widths are sampled from about 600 rows. Summation covers up to 20,000 cells. Sorting reads the entire column.

Architecture: model — `Sheet` (editor buffer, `order`, `head`/`anchor`, `hidden`, `sortOrder`), screen — `GridCanvas` (all in pixels, common atlas `EditorView.atlas`, pass `GPU.pass`). Model covered by `Tests/SheetTests.swift` — no window, via `Sheet(editor:separator:)` and buffer text.

## Markdown page

- **Read-only page.** Text set, Return and Backspace — signal; space scrolls down one screen. To edit — return to text with the same button.
- `MarkdownParser` reads the editor buffer. Block and inline nesting stop at 64 levels and deeper text stays literal. `PageCanvas` loads images only within the document folder, without following symbolic links. Each file is limited to 32 MiB and each image to 16 million pixels. Neither HTML nor remote images start a web preview.
- Supported: everyday part of CommonMark and tables, GitHub tasks and strikethrough.

## Page: blocks

Block is checked in this order; first match wins.

- **Front matter**: file starts with line `---`, closed by `---` or `...` — shown as YAML code block.
- **HTML comment**: block starting with `<!--`, skipped until line with `-->`. Comment in middle of paragraph remains text.
- **Fenced code block**: ``` or `~~~`, three or more characters, indent less than 4. Language is the first word after the fence. Closed by a fence of the same character, no shorter, with no words after. Unclosed fences extend to the end. The fence's indent is stripped from code lines.
- **Heading `#`…`######`**: space or end of line after hashes (`#hashtag` is a paragraph). Trailing `#`, separated by space, are discarded.
- **Thematic break**: three or more identical `-`, `*`, or `_`, with optional spaces between them.
- **Blockquote** `>`: contains any blocks, including nested blockquotes. A paragraph continues with a line without `>`.
- **Alert** (GitHub): a blockquote whose first line is `[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]`, alone on it, any case. Any other `[!…]`, or text after it on the line, leaves an ordinary quote.
- **Reference link definition** `[label]: address "title"` (address may be in `<…>`, title in `"…"`, `'…'` or `(…)`): not on the page; the links that name it take its address. Labels match ignoring case and runs of white space; of two with the same label, the first counts. A definition stands only where a paragraph cannot go on — at the start, after a blank line, a heading, a rule or another definition — and not in fenced code; inside a quote or list it stays text.
- **Footnote definition** `[^label]: text`: not where it is written. Its text goes on in lines indented by four, with blank lines between paragraphs, and lazily in the next unindented lines of its paragraph. The notes referred to stand at the page's foot, under a line, numbered in the order they are first referred to (a note's own text may refer to another, numbered after); each ends with ↩, a link back to its first mark. A note never referred to is not shown.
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
- **Character references**: every named one of HTML5 (2125, `MarkdownEntities`) and numbered ones, decimal `&#8212;` (up to 7 digits) and hex `&#x1F600;` (up to 6); `&#0;`, a surrogate or beyond Unicode give U+FFFD. An unknown name stays as written. Not in code.
- **Line breaks**: `<br>`, `<br/>`, `<br />`.
- **Links**: `[text](url "title")` — text is parsed as a string (bold inside works), brackets in it are paired, title is discarded, address can be taken in `<…>`. `<http://…>`, `<https://…>`, `<mailto:…>` and address `http(s)://`, written in text, are self-references; trailing `.,;:!?)` of the written address are not included.
- **Files named as agents name them** are links when the file is there:
  - `@path` — Claude Code's import (`@AGENTS.md`, `@~/dotfiles/a.md`): at a word's start, with a dot or a slash in it; `me@x.io` and `@alex` are text.
  - `path:line` and `path:line:column` in prose (`Sources/Page.swift:120:7`, `main.swift:42`), and a path with a folder and an extension (`docs/spec/views.md`); a full stop after it is the sentence's.
  - inline code that is wholly a file's name, with or without a line (`` `Page.swift:12` ``) — still set as code, in the link color.
  - The file is looked for beside the page, then in each folder above it (up to eight; agents name files from the repository's root); `~/` and absolute paths as they are. A folder or a missing file leaves text. Followed, the file opens at that line and column, the line flashing (`EditorView.goTo`). Inside a link's text nothing is looked for.
- **Reference links**: `[text][label]`, `[text][]` and `[text]` take the address of a definition with that label (for the last two — the text). `![alt][label]` is a picture by reference. Without such a definition they stay text.
- **Footnote mark** `[^label]`: its number, smaller and raised, in the link color, without underline; a click goes to the note. Every mark of the same note has its number. Without a definition — text.
- **Picture in a line** `![alt](path)`: a picture beside the file is set in the line at its own size (no wider than the column), standing on the baseline; the line grows as tall as it needs. In a link's text (`[![badge](b.svg)](url)`) it is a link to `url`, without underline. One on the web or missing is “🖼 alt”, a link to the link's address or else to the picture.
- **HTML** is not laid out: tags and comments stay as written, colored as code — tag names and brackets like the editor's keywords, attribute names like its metadata, values like strings, comments like comments. A tag is `<name …>`, `</name>`, `<name/>` with attributes after a space; `a < b` and `<3` are text. Only `<br>` breaks the line.

## Page: what is missing

- HTML is not laid out (it is colored, see above); `<details>` does not fold.
- Emoji shortcodes `:rocket:`, math, Mermaid diagrams.
- Definitions inside quotes and list items; a definition's title on the next line.

Editing and loading images from the network are also unavailable.

## Page: Find

- **⌘F** uses the [file search bar](editor.md#find-and-replace-in-file). A selection within one logical line fills the query. Case, whole words, regular expressions, the counter and forward/backward navigation work as in the text editor.
- Search reads each heading, paragraph, table cell and code line as it appears. Soft wraps, emphasis, links and inline code do not split a phrase. Hidden Markdown delimiters, link destinations, code language badges, picture placeholders and extra spacing around inline code are excluded. Literal punctuation in code and decoded entities remain searchable.
- All matches are highlighted. The current one is selected for copying and scrolled into view. Resizing repositions matches without searching again. The source caret and file stay unchanged.
- Replace is available only in the source. Switching views with Find open runs the query against the new view.
- `PageCanvas` uses each typeset string once, maps search offsets back to its wrapped rows and draws highlights with the page. It builds the text index on demand and releases it when the query is cleared or Find closes.

## Page: layout

- **Size** — custom, `Settings.pageSize`: 11–24 pt, default 15. Everything is calculated from it; editor font size does not affect the page.
- **Fonts**: prose — system proportional (bold is semibold); code, in blocks and inline, — editor font at 0.9 size. Why smaller: monospace reads larger than proportional.
- **Text column width**: window minus 18 pt margins on each side and scrollbar space, but no wider than 55 text sizes (825 pt at 15) and no narrower than 240 pt. Column is flush left, not centered. Top 18 pt, bottom 40 pt.
- **Spacing**: prose line — 1.32 font height; between blocks — 0.85 text size; between list items and blocks inside an item — one third of that; before heading (not first) — another two thirds.
- **Headings**: bold, size multipliers h1 ×2, h2 ×1.5, h3 ×1.25, h4 ×1.1, h5 and h6 ×1 (h6 lighter). Under h1 and h2 — hairline across full width, like on GitHub.
- **Code block**: fill with 6 pt rounded corners (`smoothFill`), 10 pt inner padding. The language after the fence is a small faded label in the top right corner; when the first line would run within 16 pt of it, the code starts under it. The label is not selected or copied. Long line wraps anywhere, no horizontal scrolling. Tab — 4 spaces. Line spacing and ligatures — as in editor settings.
- **Code colors** — same as these lines in the editor: `EditorView.kinds(ofLine:)` of the same file, same theme and styles. When file parsing finishes later, the page is repainted.
- **Inline code**: stepped fill (`roundedFill`, 2 pt) no higher than letters, so adjacent lines do not merge; thin space on sides.
- **Quote**: 3 pt left bar, 14 pt indent, faded text.
- **Alert**: 3 pt bar and a bold title ("Note", "Tip", "Important", "Warning", "Caution") in GitHub's color for it, darker on a light page and lighter on a dark one (`alertColor`); its text is not faded.
- **Footnotes**: a hairline across the column, then the notes as a numbered list at the page's size; a following ↩ or mark scrolls as a heading link does (12 pt above the place).
- **List**: markers cycle by level `•`, `◦`, `▪`; numbers aligned by dot; task is `☐` or `☑`, completed text is faded. Continuation aligns with item text.
- **Table** — view `TableLook`, shared with CSV: bold header on a line, hairline borders. Its text is 1 pt smaller than the page's. Column width matches widest content, 24 to 420 pt. If the table doesn't fit the page, columns are narrowed as a browser narrows them — none under its longest word while there is room for that, the rest of the width shared by how much more each would take — and cell text wraps inside the cell; the row is as tall as its longest cell. Cell text is never cut. Copied, a wrapped cell is one piece: cells are tabs apart, rows are lines apart. Alignment follows the separator line.
- **Line**: 2 px, with half spacing above and below.
- **Block image**: the resolved path must stay in the document folder, `%20` is decoded, `#…` is discarded. Displayed at native size; if wider than page, shrinks proportionally; never enlarges. Format: any supported by `NSImage` (PNG, SVG…). Loaded off-main-thread; while loading, a gray rectangle of correct size is shown.
  - If file is missing, unreadable, or network address (`://`) — shows '🖼 alt' as link (if no alt, shows path).
  - For linked image `[![alt](path)](url)`, the image is shown; the address is ignored.

How it works: `PageCanvas.compose()` once per width lays out everything in pixels from top of page (`rows`, `grounds`, `pictures`, `spots`); breaks lines and places glyphs via CoreText (`CTTypesetter`), renders with Metal: prose glyphs are bitmaps in `ProseAtlas` (one rect per glyph), image is its own texture at display size (`GPU.Batch`).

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
- `#L120`, `#L120C7` or GitHub's `#L120-L130` after a file's path opens it at that line (and column); the page's own file names lead there the same way. In the dump `opened <path>:<line>:<column>`.

## Page: size, scrolling, re-layout

- **Bigger / Smaller / Actual Size** from View (`zoomIn:` / `zoomOut:` / `zoomReset:`) on the page change its size, not the editor font: ±1 pt within 11–24, reset is 15. Default keys are ⌃⇧. / ⌃⇧, / ⌘0. Same in Settings → **Markdown Text Size**. One setting for all pages.
- **Scrolling**: gesture and wheel (`WheelAxis`), bar (`ScrollBar`), ↑/↓ — by one editor line, Page Up / Page Down — by screen minus two lines, start and end of document.
- **Editor caret leads the page**: file structure and Go to Line scroll to the block starting on this file line or earlier.
- **Re-layout** — only when: different text, different view width, theme, font, screen scale or page size changed, new code colors arrived. Code recoloring is batched with a 0.15 s delay and skipped on pages without code.
- **Cost**: layout longer than a frame — 15 ms per `AGENTS.md`; frame is 0.1 ms, containing only visible lines (first found by binary search).

## Picture

A picture file is shown as the picture in the editor's place (`PictureCanvas`, the same Metal renderer as the table and the page). It is for looking: nothing here changes the file.

- **What counts as a picture** is decided by extension: `png`, `jpg`, `jpeg`, `gif`, `heic`, `heif`, `webp`, `tiff`, `tif`, `bmp`, `ico`, `icns`, `svg`. The system reads them (ImageIO; `NSImage` for SVG). There are no decoders or dependencies of our own. PDF is not opened.
- **A raster file is not text**, so it has no document. The picture stands where an unreadable file's "not text" notice stands, over the current tab, and the tab takes the picture's name. The next picture or file from the tree takes the same place, so walking through pictures in the tree uses one tab. A picture has no tab of its own.
- Modest checks the first 8 KiB for binary content before the full text read, including at launch. Text with a picture extension stays editable. A picture that fails to load, exceeds 256 MiB on disk or exceeds 64 million pixels shows the usual unreadable-file notice. A single bitmap tile has the same pixel limit. For files with over 4,096 frames, the info panel shows only the count instead of extracting each frame. Nested metadata stops at 32 levels.
- **SVG is text**: it opens in the editor as XML in its own tab. While "formatting" is on (the same button and `renderMarkdown` setting as Markdown and CSV), the picture stands in the editor's place; off, the source does. The picture is read from the file on disk, so unsaved edits are not in it.
- **Reading is off the main thread**, and the picture is turned as its EXIF says. A GIF shows its first frame ("GIF (1/12)" in the status bar); there is no animation. An icon (`icns`, `ico`) shows its first image.
- **Zoom** is screen pixels to one pixel of the picture; for SVG, 100% is a point of the drawing to a point of the screen.
  - On opening, **Fit** uses the full canvas without padding and caps the zoom at 100%. The picture stays centered and keeps its aspect ratio as the window changes size. Transparent pixels count toward its dimensions.
  - **Zoom In / Zoom Out** (View menu, the keymap's keys, `+` and `−` typed) step through 2, 5, 10, 25, 33, 50, 67, 100, 150, 200, 300, 400, 600, 800, 1200, 1600, 2400, 3200, 6400%.
  - **Actual Size** (Zoom Reset, `1`) is 100%; `0` fits.
  - **Pinch** and scrolling with ⌘ zoom smoothly about the pointer, between 2% and 6400%.
  - **Double-click** and the picture toolbar's first button go between "fit" and 100%.
  - A zoom of one's own stops the picture following the window until it is fitted again.
- **Moving**: two-finger scrolling both ways, dragging with the mouse, arrows (40 pt), Page Up/Down and Space, and the shared scroll bars (`ScrollBar`) on the right and at the bottom. A picture smaller than the window stands in its middle. The picture takes the keyboard from the editor it replaced or on a click; shown by arrows walking the tree, it leaves the keys to the tree.
- **Chessboard** under the clear parts: 8 pt squares from the picture's corner, moving with it. On by default (`Settings.pictureChessboard`); off, the page's colour is under the picture.
- **Pixel grid** (`Settings.pictureGrid`, off): a line at every pixel's edge. Shown from 800%; below that it is not drawn.
- Both toggles are remembered for the next pictures.
- **Toolbar** while a picture is on screen: one island of four — "100% / fit" (the symbol shows what a press gives), chessboard, grid, info. Chessboard and grid stay pressed while they are on. There are no zoom buttons: stepping is the View menu's, the keys' and the gestures'.
- **The formatting button** is shown for SVG only: a raster picture has no source to show, so over it the button is hidden, whatever the tab under the picture holds (line `@render` in the dump).
- **Info** (ⓘ) drops a popup under the island (`Popup.Drop`, `PictureInfoController`) with everything known about the file; a second press, Esc or a click elsewhere closes it. The text is selectable, to copy from. It is read when the button is pressed (`PictureInfo.read`), not with the picture.
  - **File**: name, kind, size (short and in bytes), folder, created, modified.
  - **Image**: dimensions in pixels (and megapixels from 1 MP), resolution, color model, depth, alpha, color profile, orientation when turned; a GIF's frames and their time, an icon's sizes. For SVG — its size in points only.
  - **Every metadata block the file carries**, as ImageIO reads it (Exif, TIFF, GPS, IPTC, PNG, JFIF, maker notes…): one section per block, rows by name, the format's names spelled in words ("ExposureTime" — "Exposure Time"). Nothing is chosen from or left out. Shutter time, aperture and focal length read as a camera's ("1/250 s", "f/2.8", "35 mm"); GPS gets a "Place" row with both coordinates, a link: a click opens that point in Apple Maps with a pin (`maps://?ll=…&q=…`, south and west below zero; a debug run opens nothing, `@info` shows the address after `->`); binary values show their size; lists and nested blocks longer than 300 characters are cut.
- **Status bar**: the size in pixels ("1920 × 1080"), then the format and the zoom ("PNG, 100%").
- Save, while a picture or a notice stands in the editor's place, beeps: the document under them is not what is on screen.

How it works: the renderer draws a picture texel for texel and does not scale it, so the part in sight at the current zoom (with a quarter of the window more on each side) is set into a texture — a `Tile` — by CoreGraphics; a new one is made when the zoom changes or the view leaves it. Above its real size a picture is not smoothed: its pixels are what is looked at. The texture is at most about 2.25 times the window's area however large the picture; the decoded picture itself is in memory whole while it is shown (8000 × 6000 is about 190 MB).

## Image comparison

[Commit review](window.md#git-read-only) reads pictures from Git. Before is the version in the first parent of the earliest selected change to this file. After is the result of its last selected change. An added or deleted picture shows the available version with its dimensions. A single raster image uses the full canvas without a comparison bar. SVG also offers **Source** for the searchable text diff when Git reports text.

- The toolbar offers the same Fit/100%, chessboard, pixel grid and Info controls as a regular picture. Info reads each available Git blob on demand and omits working-copy timestamps.
- In **Fit**, Wipe, Split and Overlay center both versions within the same bounds and preserve each aspect ratio. When the two scales differ, the status bar lists them in Before / After order.
- **Wipe** opens first. Drag the divider to reveal Before on the left and After on the right. When the whole picture fits, drag anywhere on it.
- **Split** shows Before and After side by side. Zooming or panning either pane moves both to the same part of the picture.
- **Overlay** blends the two versions. Opacity controls how much of After to show, from 0% (Before) to 100% (After).
- **Diff** marks changed pixels in pink over a muted view of After. Raise Threshold to ignore smaller differences. The percentage in the status bar covers the entire image at the chosen threshold, independent of zoom and pan. The other modes report the percentage at zero threshold.
- Hold **Before** or **After** for a temporary preview, then release to restore the comparison. With the canvas focused, hold Space for Before or Shift-Space for After. The selected comparison mode carries over to the next picture pair in this review.
- **Actual Size**, manual zoom and **Diff** use the original pixel coordinates. Both versions share a top-left origin and use the larger width and height. Missing pixels are transparent. The difference is the largest absolute channel change in premultiplied sRGB including alpha. A pixel counts when this exceeds the threshold rounded to an 8-bit value. SVG is measured at screen density. Animated images use the first frame.
- The visual comparison requires a continuous sequence of versions, at most 64 MiB per blob and at most 64 × 1024 × 1024 pixels on the combined canvas. Unreadable pictures, unsupported revisions and gaps caused by unselected changes fall back to the ordinary Git patch or binary notice.

## Fonts

- Open a TTF, OTF, TTC, OTC, WOFF or WOFF2 file to preview it over the current editor. Core Text reads the file in the background without registering the font. An unreadable font shows an error. The preview never writes to the file.
- **Specimen** shows the family name, supported Latin and Cyrillic letters, digits and punctuation. The sample appears at 12, 16, 20, 28, 36 and 48 pt. The input above the specimen stays visible while scrolling. Typing replaces the alphabets and default phrase with the custom sample at all six sizes. Clearing the field restores the default specimen. The field is hidden in the glyph grid and keeps its text when switching views or faces. A message explains when the sample needs characters missing from the font.
- **Glyphs** shows every glyph in file order, including alternates and ligatures. Each cell shows the first Unicode code point mapped to that glyph, or its glyph ID when unmapped. Fonts with fewer than eight Latin and Cyrillic capitals combined open in this view. Only visible rows are rasterized. Both views use the Markdown page's scrolling and navigation keys.
- The **Font Preview** toolbar menu switches views and offers **Typeface** for files with multiple faces and **Weight** for fonts with a weight axis. The status bar shows the family, style or selected weight, and total glyph count.

Font previews accept files up to 128 MiB.

## 3D models

- Modest opens USDA, USD, USDC, USDZ, OBJ, STL, PLY, Alembic (binary ABC), Collada (DAE) and SceneKit (SCN) through the native macOS importer. The preview needs a scene with geometry and finite, nonzero bounds. Empty or unsupported scenes show a message.
- The same viewer opens glTF 2.0 through `cgltf` in the on-demand import bundle. Binary `.glb` files open directly in the viewer. Text `.gltf` files switch between the preview and editable JSON. Unsaved drafts resolve relative resources from the original directory.
- The importer reads the default scene (or the first scene), node transforms, shared meshes, triangle lists, strips and fans, vertex colors, normals and UVs. Materials include base color, metallic and roughness channels, normal maps, occlusion, emission and unlit surfaces. Skinning, morph targets and animation are not applied. Unsupported required extensions such as Meshopt or KTX2/Basis prevent preview.
- The 512 MiB import budget counts each retained buffer at its actual byte length, including unused bytes, alongside expanded geometry and textures.
- GLB and glTF support Draco-compressed triangle meshes (`KHR_draco_mesh_compression`, Draco bitstream 2.2). Each primitive can combine compressed attributes with ordinary accessors. If optional Draco data fails to decode, the viewer tries the ordinary geometry. The viewer prefers WebP textures (`EXT_texture_webp`) and uses the standard texture source when the WebP image is missing or unreadable.
- Buffers and images can be embedded, base64-encoded or stored alongside the file or in subfolders. Remote, absolute and parent paths are rejected. Missing buffers prevent import. Missing textures fall back to material colors. Individual files and the budget for buffers, expanded geometry and decoded textures are limited to 512 MiB each. Texture dimensions are limited to 8192 pixels per side.
- A centered spinner and “Loading 3D model…” appear while the importer prepares the scene. The first model frame or an error message replaces them. For large text models, the importer reads the saved file while the editor finishes decoding its text. Finishing that background read keeps the current preview.
- For text models the cube opens the preview. The source button returns to the editable text, even after an import failure. Unsaved changes are previewed from a temporary copy. Save first if the scene depends on relative file references that the importer cannot resolve from that copy.
- Binary models open directly in the read-only preview regardless of the formatting setting. View changes never modify the file.
- The grid button opens a single menu with the current mode checked. **Materials** shows the original appearance, **Solid** shades every surface in neutral gray and **Wireframe** shows only triangle edges. A separator sits above the independent **Dark background** toggle.
- The first frame shows the original materials on a light background. The camera centers the projected bounds of visible meshes, accounting for perspective and excluding hidden groups. The orbit pivot stays fixed as the camera moves. Dark background changes only the model canvas. Wireframe draws white lines on dark and black lines on light. Switching modes or background preserves the camera.
- Drag to rotate. Shift-drag, Option-drag, middle-drag or scroll with two fingers to pan. A mouse wheel, pinch or ⌘-scroll zooms around the pointer. Double-click or press 0 to reset the camera while keeping the display mode and background. The arrow keys rotate and +/− zoom. Space plays or pauses an imported animation, which starts paused.
- The status bar shows vertex count, file format and zoom. Closing the preview releases its scene and camera.
- A separate sandboxed worker loads `ModelImport.bundle` and runs SceneKit. It can read the model, its asset folder, the application and system resources. It cannot access the network, write ordinary files or start external tools. A failed worker has no fallback inside the editor.
- The editor submits camera and style changes asynchronously. It displays the latest completed frame and passes only fixed-size commands, scene counts, timing and BGRA pixels across the process boundary. Model files are limited to 512 MiB and the shared frame to 128 MiB. Import waits up to 15 seconds for a response and a frame waits up to 5 seconds.

## Verification

- SQLite uses `wait:db`, `db:table:name`, `db:structure`, `db:structure:sql`, `db:structure:summary`, `db:structure:end`, `db:sort:C`, `db:then:C`, `db:where:expression`, `db:clear`, `db:hide:C`, `db:toggle:C`, `db:show`, `db:page:N`, `db:next`, `db:previous`, `db:scroll:R`, `db:open:C`, `db:reload`. Pages start at one, rows and columns at zero. Inspect `@database`, `@structureSwitch`, `@structure` or `@schemaSQL` and `@schemaColors` while the popup is open, and `<png>.table.png`.
- Mode: argument `-renderMarkdown YES|NO` (not a toggle step: launch writes to shared defaults); button press is `toolbarpress:render`, «+» is `toolbarpress:addrow`.
- Table, line `@table` in dump: number of rows and columns, names, sorting, `no header`, `hidden`, cursor and anchor, top line, first 4 rows. Steps: `cell:R:C:text`, `cellgo:R:C[:+]`, `celledit:R:C`, `tablesort:C[:+]`, `tableformat:auto|comma|semicolon|tab|pipe|double|single|none`, `tablerow:add|del|dup|up|down:R`, `tablerow:ask:R[:R2]`, `tablecol:insert|delete|hide|rename:C[:name]`, `tablecol:show`, `tablecol:header:on|off`, `tablecopy`, `tableclear`, `tablescroll:R`, `tablebar:N`. Snapshot — `<png>.table.png`. Edit field and deletion prompt visible only in the real window. Fixtures — `output/csv-lab/`.
- Page, line `@page`: number of blocks and lines, text size, images, links, height, scrolling, `opened …`, `selected "…"`, first 12 blocks. Steps: `pageline:N`, `pagelink:N`, `pageselect:R:C:R:C|all`. Snapshot — `<png>.page.png`. `MODEST_PAGE_BENCH=1` appends frame, layout and parsing times. Debug run does not open browser. Fixtures — `output/page-lab/demo.md`, `fences.md`; all at once — `samples/markdown-showcase.md`.
- Status bar — `-statusBar YES` and line `@status`.
- Tests without window: `Tests/SheetTests.swift`, `Tests/MarkdownBlocksTests.swift`.
- Hooks invoke actions, not clicks: they do not check for drag, right-click, ⌥-click, or keys.
- Font state appears in `@font` and the snapshot is `<png>.font.png`. Use `wait:font` then `font:glyphs`, `font:end`, `font:specimen`, `font:face:N` (one-based), `font:weight:N`, `font:sample:Hello` or `font:sample:` to clear the field.
- Model state appears in `@model` and the snapshot is `<png>.model.png`. Use `toolbarpress:modelmaterials|modelsolid|modelwire|modeldark`, `model:orbit:dx:dy` (radians), `model:pan:dx:dy` (points) or `model:closer|farther|fit|reset|play` after waiting for import.
- Picture, line `@picture`: size, format, zoom, `fit`, `chessboard`, `grid`, where the picture stands and the texture's size. Steps: `picture:in|out|actual|fit|toggle|chess|grid`, `picture:zoom:N` (percent), `picture:pan:dx:dy`, `toolbarpress:picturefit|picturechess|picturegrid|pictureinfo`. Line `@info`: the info's sections and rows (`shown` — the popup is open). Snapshot — `<png>.picture.png`. The steps do not write the chessboard and grid to the settings.
