# Editor

This chapter covers editing in `EditorView`, from moving the caret to finding text and folding blocks. Where a command differs from its IntelliJ IDEA equivalent, the section describes the difference.

See [rendering and scrolling](rendering.md), [syntax highlighting and navigation](syntax.md), [documents and encodings](documents.md), [CSV and Markdown views](views.md), and [window controls](window.md) for related behavior.

## Buffer and lines

- Text is an array of lines, a line is an array of UTF-16 units. Position is `Pos(line, col)`, `col` is counted in UTF-16 units, not in characters and not in cells. The buffer always has at least one line; a file ending with a newline has a last empty line.
- One unit is one grid cell. Exceptions: tab extends to the next position divisible by 4 (`tabWidth`, not configurable); wide characters (CJK, emoji in `wideRanges`) occupy two cells; a surrogate pair is two units and two cells, drawn as one glyph; a character with selector U+FE0F after it is drawn as an emoji on two cells.
- Line breaks are not stored in the buffer. CRLF is determined by the first line of the file and remembered in `buffer.crlf` — so the file is written back. `\r` before `\n` is discarded when reading; when inserting any text `\r` is always discarded. A single `\r` in the file does not split a line.
- The only modification operation is `TextBuffer.replace(a, b, with:)`: replaces a range, returns the removed text and the end of insertion. All editing, undo, replacement and reload from disk go through it.
- Movement by characters (←/→, ⌫, ⌦) steps over a surrogate pair as a whole.
- “Word” for all commands is `isWordUnit`: `_`, digits, Latin letters and any unit with code > 127. Three character classes: space/tab, word, rest (punctuation).

Implementation details: `TextBuffer`, `TextLines` (copy on write at two levels — `LineBlocks`, blocks of 256 lines), `Pos`, `visualCol` / `col(line:visual:)` convert units to cells and back.

## Caret and selection

- Selection is a pair `anchor`/`head`; the caret is at `head`. Without a selection, the caret line is highlighted, and the line number in the gutter uses the text color.
- Caret shape is `Settings.caret`: `bar` (2 pt bar before the character, default), `underline`, `block` (translucent, alpha 0.4). It blinks without fading on a 1.06 s cycle. Moving the caret restarts the cycle. The caret is visible only when the window is key, the editor is focused, and no IME input is in progress.
- **←/→** with a selection place the caret at its start/end; without a selection, they move by one character. At the start of a line, ← moves to the end of the previous line; at the end, → moves to the start of the next line.
- **↑/↓** move by screen lines (wrapped lines are traversed line by line) and maintain the target column (`goalCol`) while moving vertically. Above the first line is the start of the file; below the last line is the end.
- **By words** (`moveWordLeft/Right`): skip spaces, then traverse one run of characters of the same class. A word does not cross a line boundary: from column 0, it moves to the end of the previous line; from the end, to the start of the next line.
- **To start of line** (`moveToLeftEndOfLine`, `moveToBeginningOfLine`): first to the first non-space character, then repeatedly to column 0. With wrapping, this refers to the start and end of the entire file line, not the screen line. `moveToBeginningOfParagraph` always goes to column 0.
- **Page Up/Down** moves by the view height minus one line; the caret moves accordingly.
- Variants with ⇧ (`…AndModifySelection`) move `head`, leaving `anchor` unchanged.
- **⌘A** selects all text; the caret ends up at the end of the file, and the view scrolls to it.
- **Extend Selection (⌥↑)**: word at caret → syntax node around selection (expression, statement, block, function…) → without tree, entire line → entire file. **Shrink Selection (⌥↓)** reverses these steps. Any other caret movement resets the step stack. The view does not jump.
- A caret entering a folded block (via search, navigation, or arrow) unfolds it.
- Movement keys not in `Keymap` are handled by standard macOS system commands (`interpretKeyEvents` → `doCommand(by:)`); the Modest keymap is checked first, so ⌥↑/⌥↓, ⌥⇧↑/⌥⇧↓, ⌘⇧↑/⌘⇧↓, and ⌘⌫ are bound to IDEA commands, not system ones.

How it works: `EditorView.move(_:select:from:keepGoal:)` is the only movement path: it locks the position in the buffer, removes extra carets, resets the Extend Selection stack and undo merge, and scrolls to the caret.

## Mouse

- **Click** places the caret (at the nearest character boundary); **⇧-click** drags the selection from `anchor`. A click more than 10 lines away from the caret is recorded in the Back/Forward history.
- **Double-click** selects a run of characters of the same class under the cursor: word, whitespace, or punctuation. At the end of a line, the last character is taken.
- **Triple-click** selects the line including the line break (up to the start of the next); the last line is selected up to the end.
- **Drag** selects character by character from `anchor` — and after both double-click and triple-click (does not drag by words or lines). The view scrolls only while the pointer moves: there is no auto-scroll timer.
- **⌥-click and drag** — column of carets; **⌥⇧-click** — add or remove a caret (see below).
- **⌘-click** on a name or link — Go to Declaration ([syntax.md](syntax.md)); if there is nowhere to go under the cursor, this is a normal click.
- **Right-click** opens the menu: Cut, Copy, Paste — Go to Declaration — Reveal in Finder. A click outside the selection first places the caret there and removes other carets; a click inside the selection preserves it.
- **In the gutter** a click does not start selection: in the chevron column (± cell) it folds a block or opens the color panel; on a change marker — a change popup ([window.md](window.md)); on a folded line, a click anywhere in the gutter or on «…» to the right of the line end unfolds the block.
- Click and drag on the minimap and scrollbar scroll and do not touch the caret ([rendering.md](rendering.md)).
- Cursor: I-beam over text, arrow over gutter, minimap, and scrollbar, hand over a clickable chevron or square and over a link. While typing, the cursor hides until mouse movement.

How it works: `mouseDown` / `mouseDragged` / `mouseUp`; `dragSelects` prevents drag from selecting after clicking in the gutter — why: text shifts after folding, and a jittery cursor would select from the caret to the new position.

## Multiple Carets

- Main caret — `anchor`/`head`, others are in `others`; each has its own selection and target column.
- **⌥⇧-click**: on free space — new caret (it becomes main); on another caret or its selection — it disappears; on the main caret — the last added becomes main. The only caret is not removed.
- **⌥-drag**: on each screen line from the start of the drag to the pointer — a caret with selection between two columns; where the line is shorter — just a caret at its end. Main — the one under the pointer.
- **⌥⌥ + ↑/↓** (⌥ pressed twice within 0.4 s and held, as in IDEA): another caret below (above) in the main column. Arrow in the opposite direction removes the last one.
- **Add Selection for Next Occurrence (⌃G)**: without selection — highlights the word at the caret (and subsequently searches only for whole words); with selection — adds a caret at the next occurrence of the selected text, wrapping around the end of the file. Comparison is exact and case-sensitive. If all occurrences are already selected, the selection is multiline, or there is no word under the caret — Modest beeps.
- **Unselect Occurrence (⌃⇧G)** removes the last added selection; **Select All Occurrences (⌃⌘G)** selects all.
- **What applies to all carets**: text input, system movement, deletion, insertion, and scrolling commands (names on `move…`, `delete…`, `insert…`, `page…`), Cut and Paste, Duplicate Line, Delete Line, Start New Line (both), Join Lines, Toggle Case. Carets are processed from top to bottom; pending carets shift together with the text.
- **What works only at the main caret**: Toggle Comment, Toggle Block Comment, Move Line Up/Down, Move Statement Up/Down, Reformat — these operate at the main caret; other carets remain and shift with the text.
- Delete Line and Join Lines first merge carets whose lines intersect: a line with two carets is deleted only once.
- Carets that meet (at the same position or with intersecting selections) merge into one.
- **Back to a single caret**: Esc, click, navigation, search, Extend Selection, ⌘A, IME input, Undo/Redo (these restore carets to their state before the undone command).
- The status bar shows the number of carets instead of the position when multiple carets are present.

How it works: `EditorView.eachCaret` runs the command written for a single caret on each; edits receive a common number `group` and are undone together. A menu command starts with `if atEachCaret(#selector(…)) { return }`. `mergeCarets`, `toggleCaret`, `selectColumn`, `cloneCaret`, `occurrence(of:from:)`.

## Text Input and Auto-indent

- Typed text replaces the selection. Automatic insertion of paired brackets and quotes is not supported.
- **File indentation is determined on load** (and when the language changes), and is not recalculated later: from the first 3000 lines, lines starting with a tab and indent increments of 2, 3, 4, and 8 spaces are counted. The most frequent increment is chosen (if tied, the smaller one). Tabs are used if lines with tabs are not fewer than lines with that increment; if there are no indents in the file at all — tabs for Go and Makefile. If no data is available — the language default: 2 for JSON, YAML, TOML, HTML, XML, CSS, SCSS, Ruby, Lua, Scala, R, HCL, and non-code; 4 for other code.
- **Tab**: with multiline selection, shifts lines to the right; otherwise, inserts a tab or spaces to the next position multiple of the step (calculated by screen column).
- **⇧Tab** shifts selection lines (or the caret line) left: removes one tab or up to the space step.
- Right shift ignores empty lines. Selection ending at column 0 excludes the last line. After shifting, lines are fully selected; a single caret stays on its character.
- **Return** repeats the line's indent (the part left of the caret). Plus level — after `{`, `[`, `(`, and in YAML and Python after `:` (spaces before the caret don't count); between a pair `{}`, `[]`, `()`, the closing bracket goes to its own line with the previous indent, caret — to the line between them. Minus level — in Python after a line starting with `return`, `pass`, `break`, `continue`, `raise`, when the caret is at the end of the line. Inside string literals and comments, brackets and `:` don't change the indent.
- **Closing bracket on an empty line**: `)`, `]`, or `}`, typed without selection on a line of only spaces and tabs (not in column 0), aligns under the indent of the line where its opening bracket is — if found above and of the same kind. Backward search is limited to 2,000,000 units.
- **⌫ in indent**: if only spaces are left of the caret and the column is a multiple of the step, a whole step is removed.
- **⌥⌫ / ⌥⌦** delete to the word boundary, `deleteToBeginningOfLine` — to column 0 (from column 0 — newline), `deleteToEndOfLine` — to the end of the line (from the end — newline). With selection, any deletion removes the selection.
- **IME**: composed text is inserted at one caret and replaced at each step; the result is one undo step. While composing, the caret is not drawn.
- **Toggle Case (⇧⌘U)**: selection or word at the caret — to uppercase; if already uppercase — to lowercase.
- **Reformat (⌥⌘L)** works only in Markdown: aligns columns of all file tables in one undo step. In other languages — a signal.

How it works: `insertText`, `insertNewline`, `insertTab` / `insertBacktab` → `shiftLines`, `detectIndent`, `deleteBackward`; whether the code under the caret is 'live' — `Highlighter.isInert`.

## Line Commands

Command lines are selection lines (`selectedLines`); selection ending at column 0 doesn't take the last one.

- **Duplicate Line (⌘D)**: without selection, duplicates the line down, caret moves to the copy at the same column; with selection, inserts a copy of the selected text right after it and selects the copy.
- **Delete Line (⌘⌫)**: deletes lines entirely; the caret stays in the same column on the line that took its place. The last line goes with the newline before it, the only one — is cleared.
- **Move Line Up/Down (⌥⇧↑/⌥⇧↓)**: swaps the line with the adjacent one; the selection moves with them. Does nothing at the file edge.
- **Move Statement Up/Down (⌘⇧↑/⌘⇧↓)**: swaps the construct under the caret (statement, function, JSON member, list element) with the adjacent one, regardless of how many lines each occupies; commas between list members stay in place. Where the file tree does not provide such a pair, performs a standard line shift.
- **Start New Line (⇧↩)**: inserts a new line below the current one, regardless of caret position, following Return rules. **Start New Line Before Current (⌥⌘↩)**: inserts a line above the current one with its indentation.
- **Join Lines (⌃⇧J)**: joins the caret line with the next one (or all selected lines): trailing spaces of the first and indentation of the next are replaced by a single space; empty lines are removed. One edit, one undo step. Does nothing on the last line and leaves no undo step.
- **Comment with Line Comment (⌘/)**: places the language marker and a space at the minimal indentation of non-empty lines (markers in one column); if all non-empty lines already start with the marker, removes it and the following space. Empty lines are untouched. Without selection, the caret moves down one line — repetition proceeds through the file; with selection, entire lines are selected. The language is taken from the line: a code block in Markdown has its own. For plain text, the marker is `#`. Where only block comments exist (plain Markdown text — `<!-- -->`), each line is wrapped in them. If the caret is inside `/* … */`, not closed by line comments, ⌘/ removes it.
- **Comment with Block Comment (⌥⌘/, also ⇧⌘/ and ⌃⇧/)**: wraps the selection in a block comment with internal spaces or removes it. Without selection, removes the comment around the caret; otherwise, wraps the line text (without indentation and trailing spaces). If the language has no block comment, signals an error.

How it works: `duplicateLine`, `deleteLine`, `moveLines`, `moveStatement` (`Highlighter.statement`), `startNewLine`, `startNewLineBefore`, `joinLines`, `toggleComment`, `toggleBlockComment`, `commentMarkers`. Each command is one edit `edit`, so one undo step.

## Clipboard

- **Copy (⌘C)** without selection copies the entire caret line with a newline, as in IDEA. With multiple carets, copies the selection or line for each, in text order, separated by newlines.
- **Cut (⌘X, ⇧⌦)**: same copying, then the selection is deleted; without selection, the line is deleted.
- **Paste (⌘V)** inserts text as-is (indentation is not adjusted), replacing the selection. With multiple carets: if the clipboard has exactly as many lines as there are carets, one line per caret; otherwise, the entire text for each.
- Only plain text is placed into and retrieved from the clipboard.

Implementation: `cut`, `copy`, `paste` above `NSPasteboard.general`; the text and editing are `copiedText`, `removeCopied()`, `paste(text:)`, referred to as tests (`ClipboardTests`), without touching the system clipboard.

## Undo and Redo

- **Undo (⌘Z)** and **Redo (⇧⌘Z, ⌥⇧⌫)** — an edit stack per editor (tab). Each edit remembers deleted, inserted, and selection before and after; undo restores the selection.
- **Typing is coalesced** into one step: consecutive single characters typed without selection, each immediately following the previous. Coalescing is broken by a newline, any caret movement, any other command, and saving the file (subsequent typing must not modify the saved step).
- **A command with multiple carets** is undone entirely, carets return to their previous state. Typing with multiple carets is coalesced the same way as with one.
- **One step** also includes: Replace All, the entire series of choices in the color panel, reloading a file from disk, editing a CSV table cell.
- A new edit after undo clears the redo stack.
- **«Modified»** — stack depth differs from the depth at the time of saving (`isDirty`): undoing to the saved state makes the file clean. If a new edit is made after undo and the saved state remains on the cleared branch, returning to «clean» via undo is no longer possible.
- In «read-only» mode, Undo and Redo emit a signal. Loading different text into the editor clears the stack.

Implementation: `Edit`, `undoStack` / `redoStack`, `coalesce`, `savedDepth`, `markSaved`, `undoOnce` / `redoOnce`.

## Folding

- **What is folded** (`FoldScanner.end`): in code — lines indented deeper than the opening line (the closing brace on its own line remains visible, trailing empty lines are not included in the block); imports at the start of the file as one block (`import`, `from`, `#include`, `#import`, `use`, `using`, with empty lines between groups and multiline imports); multiline block comments and a series of line comments. In Markdown — a code block between fences, a section from a heading to the next heading of the same or higher level, a paragraph of multiple lines. A block is searched no further than 20,000 lines from its start.
- **Fold (⌘−)** folds the block opened by the caret's line, otherwise the nearest encompassing one (searched upward no further than 5000 lines). On an already folded block, it folds the next one outward. If none, Modest beeps.
- **Expand (⌘=)** expands a block only when the caret is on its first line.
- **Collapse All (⇧⌘−)** collapses all blocks; for files longer than 100,000 lines, a warning is shown. **Expand All (⇧⌘=)**.
- **Mouse**: the chevron in the gutter is always visible for collapsed blocks, and for others only while the pointer is over the gutter. Clicking the chevron collapses; clicking the gutter of a collapsed line or the “…” expands.
- A collapsed block consists of its first line and “…” on a badge at its end; line numbers remain accurate.
- The line clicked remains at its screen position. The caret, if inside a collapsed block, moves to the end of the block’s first line (for Collapse All, to the start of the outer block’s first line).
- **Edits**: blocks below the edit shift with their lines; a block touched by the edit expands; an edit within the first line of a block that does not change the line count leaves it untouched.
- **On opening** a code file, imports are collapsed (`Settings.foldImports`, enabled; searched in the first 400 lines) and, if `Settings.foldComments` is enabled (disabled), multiline comments in the first 50,000 lines. Later typed content remains expanded.
- Collapsed state lives in the tab editor; loading text and changing language reset it.

How it works: `Fold`, `FoldScanner`, `EditorView.fold` / `unfold` / `refold(keeping:)` / `revealCaret`; block ends are cached in `foldEnds` until the next edit. Hidden lines are lines with zero screen rows in `WrapLayout`. For large JSON, XML, and YAML, blocks are provided by a lightweight index (`Highlighter.lightFold`).

## Line Wrapping

- Enabled via View → Soft Wrap (`Settings.softWrap`, disabled by default, no default key).
- Row width is the number of cells fitting between the gutter and the minimap, minus one; at least 20.
- A line breaks after the last space or tab that still fits; a word wider than the row breaks in the middle. Continuation starts at column 0 — the line’s indent is not repeated.
- With wrapping, there is no horizontal scrolling; ↑/↓, Page Up/Down, and click operate on screen rows.
- Without wrapping, the view scrolls horizontally to the longest of the already shown lines plus 4 cells and follows the caret with a 4-cell margin.
- The number in the gutter is placed at the first row of the line.

How it works: `WrapLayout` — row starts per line, in blocks of 256 lines, block heights in a Fenwick tree: reformatting one line does not shift the rest of the document. `EditorView.rowOf` / `pos(row:x:)` / `lineAt(row:)`. The same `WrapLayout` hides collapsed lines, so it is present even without wrapping when something is collapsed.

## Read-only files

- The editor does not modify text in three cases: the file was read inaccurately (its bytes cannot be restored from this text — `inexact`), the file on disk does not allow writing (`fileReadOnly`), only the beginning of a large file was loaded (`isLoading`). When this happens — [documents.md](documents.md).
- Any edit — typing, insertion, line command, replacement, color selection — emits a signal and changes nothing. Undo and Redo are also signals.
- Reading, movement, selection, copying, search, folding, and navigation work.
- Reloading a changed file from disk works in this mode as well.

Why: text that will not return the file's bytes cannot be allowed to write — therefore it cannot be modified.

How it works: one check, in `EditorView.edit`; `readOnly` is `inexact || fileReadOnly`.

## Find and Replace in File

On a [rendered Markdown page](views.md#page-find), Find searches the displayed text. Switch to source to search the markup or replace text.

- **Find (⌘F)** or the magnifying glass in the toolbar opens a bar below the toolbar (36 pt): search field, options, counter, ▲/▼. **Replace (⌘R)** adds a replace field and Replace / Replace All buttons. The magnifying glass opens and closes the bar, ⌘F only opens it.
- Upon opening, a single-line selection becomes the query. Multi-line selection changes nothing: search only in selection (`Sel`) is removed from the bar — mechanics deferred; search area in the editor itself (`searchScope`) remains, no one sets it. ⌘R with a non-empty query places focus in the replace field.
- While the bar is open, the round magnifying glass button in the toolbar is filled with the accent color (`DiscItem.isOn` → `bezelColor`), as if pressed; in a non-frontmost window the system shows it gray, like all accent elements.
- **Options**: Match Case (⌥⌘C), Words (⌥⌘W), Regex (⌥⌘X). Without Match Case, case is ignored. These are three separate tiles `Cc`, `W`, `.*` (`OptionToggles`, shared with Find in Files), not a system segmented control: enabled — pale accent shade with accent bold letters, disabled — barely visible gray tile. Any combination can be enabled.
- **Matches** do not cross line boundaries and do not overlap. Regex — `NSRegularExpression`, line by line; zero-length matches are not counted; Words wraps the pattern in `\b(?:…)\b`. Invalid pattern — counter reports this, no matches.
- All matches are highlighted in the text, their locations shown by marks at the right edge (no more than 2000 marks). Search runs on every query or option change and again after each text edit.
- No more than 100,000 matches are shown; the counter then displays "100000+".
- **Current match** — the one exactly covered by the selection; the counter shows “3/17”, otherwise the total count. No matches — the counter and field turn red (`NSColor.notFound`: darker than system red in light theme, system red in dark theme); ▲/▼ and replace buttons are disabled.
- On query change, the caret moves to the nearest match from the start of the selection, if the selection is not already a match. **Find Next (⌘G, Return in field)** and **Find Previous (⇧⌘G, ⇧Return)** cycle; ⌘G opens the bar if closed. A match outside the view is placed at one-third height from the top.
- **Replace** (and Return in the replace field) replaces the current match and moves to the next; if the selection is not a match, it only moves to the next.
- **Replace All** — one edit from the first to the last match, one undo step. If there are more than 100,000 shown matches, replacement continues to the end of the search scope.
- In replacement, Regex groups work (`$1`); without Regex, the replacement text is inserted literally.
- The “in selection” scope shifts with edits: grows and shrinks with replacements, follows undo.
- **Close**: Esc in the field, magnifying glass (no Done button), Esc in the editor (when it has one caret and no rename popup). Closing resets the query and highlighting and returns focus to the editor.
- Recent queries are stored in the system search field (`FindRecents`).

How it works: `FindToolbar` (bar and its controls) → `EditorView.setSearch` / `findNext` / `replaceCurrent` / `replaceAll`; `Searcher` is the compiled query, `Match`, `SearchOption`, `Searcher.replacement` assembles one edit, `SearchScope.adjust` manages the scope. Folder search — [window.md](window.md).

## Color swatches

- In code files (not Markdown, not plain text, not large files with light highlighting), the color recorded in the line is shown in the gutter as a rounded square in place of the chevron. The first color of the line is taken.
- No square: for lines opening a folding block (there is a chevron); for lines shorter than 4 and from 2000 units; while the file is loading.
- **Notation forms**: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`; `rgb(…)` / `rgba(…)`; `Color(0xRRGGBB)` / `Color(0xAARRGGBB)`; `red: … green: … blue: …` with optional `alpha:` or `opacity:` (values 0–1 or `N / 255`).
- Where `#` starts a comment (Python, Ruby, R, HCL, Bash, YAML, TOML, INI, properties, Makefile, Dockerfile), hex color is taken only immediately after a quote. In XML, Kotlin, and Java, eight hex digits are read with alpha first, as Android specifies.
- **Clicking the swatch** opens the system color panel (with alpha). Each selection immediately overwrites the literal in the same form: hex digit case, short notation while the color fits, alpha order. A form without alpha gains it only when the color becomes non-opaque.
- All selections in one panel opening are one undo step. The caret stays in place (shifts only if it was to the right of the literal on the same line).
- A semi-transparent color is drawn over the page color; a hairline border around the swatch makes pale colors visible.

How it works: `ColorLiteral.find` / `ColorLiteral.text`, `EditorView.swatch` (per-line cache until edit), `pickColor` / `colorPicked`; draws `smoothFill` — why: rounding steps are visible on small figures.

## Gutter

- Left to right: line numbers, folding chevron column (or color swatch), change marker, hairline rule, and half-cell air gap before text.
- At least three digits are reserved for line numbers; width grows with file line count. Line numbers are disabled: View → Line Numbers (`Settings.lineNumbers`, enabled); chevron and marker columns remain.
- During horizontal scrolling, the gutter stays in place, text scrolls under it.
- **Change markers** — only against git HEAD; files outside git have none. Modified and added lines show a colored strip along the line series with rounded ends; deleted lines show a short horizontal rule at their former position. Immediately after editing, affected lines are marked as modified; the exact state arrives 0.15 s after the last edit (comparison runs off the main thread). Files or HEAD versions with 300,000 lines have no markers.
- **Next / Previous Change (⌃⌥⇧↓ / ⌃⌥⇧↑)** move the caret to the first non-whitespace character of the next (previous) series of modified lines; if none, a beep sounds.
- Clicking a marker and the change popup — [window.md](window.md).

How it works: `gutterW`, `foldX`, `gutterRule`; `mark(_:)` reads `baselineMarks`, which `LineDiff.marks` computes in `compare(after:)`.

## Other indicators near the caret

- The bracket next to the caret and its pair are highlighted; if more than one line separates them, a vertical guide is drawn at the smaller indent of the two lines. Only when no selection is active.
- **Tag and its pair** (XML, HTML, similar code block in Markdown): caret in opening or closing tag — in name, among attributes, immediately after it — highlights names of both tags with theme color (`Theme.matchedTag`: in IDEA theme as there — light `#EDEBFC`, dark `#454846`; in Classic, Darcula and GitHub currently matching bracket color) and draws guide between them. Pair is taken from parse tree, not by indentation, so works in unformatted file. Self-closing tag (`<value />`) has no pair. Tag is searched before brackets: its `<` and `>` are not considered a pair. In large XML and HTML read without tree, names are not highlighted.
- **Indentation guide** — when caret has no bracket or tag, in all languages except plain text and Markdown. Line with caret opens block if lines with greater indentation follow: line goes under start of its text (for YAML list item — under dash) to last non-empty of them. In languages with brackets, line opens block only when ending with `{`, `[` or `(` — operator continued on indented lines is not block; in XML and HTML — only when starting with tag. Line that closes block (starts with `}`, `]`, `)`, `</`, in Ruby and Lua — with `end`) shows same, up to line with same indentation (not beyond 5000 lines). Down is counted only within screen. In dump — `@guide` and `@pair`.
- **Invisible characters**: View → Show Invisibles (`Settings.showInvisibles`, disabled). Mode `Settings.whitespace`: all, only in selection, only trailing. Space — `·`, tab — `→`, non-breaking space — `°`, zero-width and directional control characters — `¦`, control — their glyphs; end of line — `↵` (`Settings.showLineEndings`). Signs are drawn, text and columns do not change.
- **Go to Line (⌘L)** asks for “line:column” (from 1) and jumps there; target line flashes and fades in a second. **Last Edit Location (⇧⌘⌫)** returns to last edit location. **Move Caret to Matching Brace (⌃M)** — to matching bracket; **Code Block Start / End (⌥⌘[ / ⌥⌘])** — to opening or closing bracket of block, and in languages without brackets (YAML, Python etc.) — to parent line with smaller indentation and to last line of block. These jumps are written to Back/Forward history.
- **Font size**: ⌃⇧. / ⌃⇧, / ⌘0 (larger, smaller, 12 pt); limits 8–48 pt. Difference from macOS habit: ⌘− and ⌘= are used for folding, as in IDEA.

## Keyboard shortcuts

- Commands and their keys — `Command` and `Keymap` in `Keymap.swift`. Default keymap — `Keymap.idea`, macOS IntelliJ IDEA keymap for commands present in Modest; menu is built from the same list.
- **Three built-in keymaps** (`Keymap.builtIn`): IntelliJ IDEA, Visual Studio Code (`Keymap.vscode`), and Sublime Text (`Keymap.sublime`) — their macOS defaults. Two-keystroke chords (⌘K ⌘B, ⌘K ⌘0) are not supported: commands that only have such chords in that editor remain unbound. The table below shows IDEA; differences for the other two are below it.
- **Custom keymap** — a copy of the selected one (Duplicate… in settings) under its own name: takes its keys as-is, remembers the built-in keymap it originated from (`base`), and reverts to it via Restore Defaults.
- A combination with ⌘ or ⌃ is a menu item key. A combination without them (⌥↑, ⇧↩, F2, ⌥⇧↑, ⌥⇧⌫, ⇧⌦) is not placed in the menu and is caught in `EditorView.keyDown` — why: otherwise it would trigger while typing in a text field. The editor passes a window command on such a key (⌥Z — Soft Wrap in VS Code) further down the responder chain.
- Secondary keys (`second` for the keymap). IDEA: Back/Forward — ⌥⌘←/⌥⌘→, Block Comment — ⇧⌘/ and ⌃⇧/, Redo — ⌥⇧⌫, Cut — ⇧⌦. VS Code: Find Next/Previous — F3/⇧F3, Select All Occurrences — ⌘F2. Sublime: Redo — ⌘Y, Go to Declaration — ⌥⌘↓. They are not shown or editable in settings; if occupied by the user for another command, they yield.
- Custom keys are set in Settings → Keymap and stored as differences from the keymap. A combination occupied by another command is taken from it. You can bind a combination with ⌘, ⌃, or ⌥, or a key that does not print anything.
- No default key: Soft Wrap, Line Numbers, Show Invisibles, Minimap, Status Bar, Syntax Errors, Next/Previous Conflict, Select Tab #N.

| Command | Keys |
|---|---|
| Undo / Redo | ⌘Z / ⇧⌘Z, ⌥⇧⌫ |
| Cut / Copy / Paste / Select All | ⌘X, ⇧⌦ / ⌘C / ⌘V / ⌘A |
| Add Selection for Next Occurrence / Unselect / Select All Occurrences | ⌃G / ⌃⇧G / ⌃⌘G |
| Duplicate Line / Delete Line | ⌘D / ⌘⌫ |
| Move Line Up / Down | ⌥⇧↑ / ⌥⇧↓ |
| Move Statement Up / Down | ⌘⇧↑ / ⌘⇧↓ |
| Start New Line / Before Current | ⇧↩ / ⌥⌘↩ |
| Join Lines | ⌃⇧J |
| Line Comment / Block Comment | ⌘/ / ⌥⌘/, ⇧⌘/, ⌃⇧/ |
| Toggle Case / Reformat | ⇧⌘U / ⌥⌘L |
| Extend / Shrink Selection | ⌥↑ / ⌥↓ |
| Find / Replace / Next / Previous | ⌘F / ⌘R / ⌘G / ⇧⌘G |
| Match Case / Words / Regex | ⌥⌘C / ⌥⌘W / ⌥⌘X |
| Go to Line / Last Edit Location | ⌘L / ⇧⌘⌫ |
| Matching Brace / Block Start / Block End | ⌃M / ⌥⌘[ / ⌥⌘] |
| Next / Previous Change | ⌃⌥⇧↓ / ⌃⌥⇧↑ |
| Next / Previous Error | F2 / ⇧F2 |
| Fold / Expand / Collapse All / Expand All | ⌘− / ⌘= / ⇧⌘− / ⇧⌘= |
| Font larger / smaller / reset | ⌃⇧. / ⌃⇧, / ⌘0 |

Where VS Code and Sublime differ from IDEA (— no key; unnamed — same as IDEA):

| Command | VS Code | Sublime Text |
|---|---|---|
| Reload from Disk, Toggle Case, Last Edit Location, Move Statement, Block Start/End, Zoom Reset, Collapse/Expand All | — | — |
| Add Next Occurrence / Unselect / Select All Occurrences | ⌘D / ⌘U / ⇧⌘L, ⌘F2 | ⌘D / ⌘U / ⌃⌘G |
| Duplicate Line / Delete Line | ⌥⇧↓ / ⇧⌘K | ⇧⌘D / ⌃⇧K |
| Move Line Up / Down | ⌥↑ / ⌥↓ | ⌃⌘↑ / ⌃⌘↓ |
| Start New Line / Before / Join Lines | ⌘↩ / ⇧⌘↩ / ⌃J | ⌘↩ / ⇧⌘↩ / ⌘J |
| Block Comment / Reformat | ⌥⇧A / ⌥⇧F | ⌥⌘/ / — |
| Extend / Shrink Selection | ⌃⇧⌘→ / ⌃⇧⌘← | ⇧⌘Space / — |
| Run | ⌃F5 | ⌘B |
| Replace / Regex | ⌥⌘F / ⌥⌘R | ⌥⌘F / ⌥⌘R |
| Go to File / Go to Line / File Structure / Go to Declaration | ⌘P / ⌃G / ⇧⌘O / F12 | ⌘P / ⌃G / ⌘R / F12, ⌥⌘↓ |
| Back / Forward / Matching Brace | ⌃- / ⌃⇧- / ⇧⌘\ | ⌃- / ⌃⇧- / ⌃M |
| Next / Previous Change, Error | ⌥F5 / ⌥⇧F5, F8 / ⇧F8 | ⌃. / ⌃,, F4 / ⇧F4 |
| Project Files / Soft Wrap / Render Markdown | ⌘B / ⌥Z / ⇧⌘V | — / — / — |
| Font Size + / − | ⌘= / ⌘- | ⌘= / ⌘- |
| Collapse / Expand | ⌥⌘[ / ⌥⌘] | ⌥⌘[ / ⌥⌘] |
| Select Tab #1…#9 / Last Tab | ⌃1…⌃9 / ⌃0 | ⌘1…⌘9 / — |
| Next / Previous Tab with arrows | ⌥⌘→ / ⌥⌘← | ⌥⌘→ / ⌥⌘← |

## Large Files

- **Over 1 MB** (`DocumentFile.stagedSize`) file is shown in two steps: first the first megabyte, then the whole file. While loading continues, text is readable and scrollable but not editable (signal); caret and scroll position set during this time are preserved.
- **Line index instead of lines in memory** (`TextLines` with `Source`) — for files from 8 MB with plain text or JSON, any from 32 MB, and files with light highlighting: file bytes and line boundaries are stored, in UTF-16 — only edited lines. For editing, there is no difference except those listed below.
- In such a file, search runs in the background: the counter shows that it is searching, and ⌘G, pressed before the response, executes when matches arrive.
- A very long line without wrapping is decoded only to the visible width; color squares in such a file are searched only in lines up to 4096 units.
- Markdown files from 32 MB open as plain text, and the language is not guessed by file name and content ([syntax.md](syntax.md)).
- Limits after which the function silently fails or signals: Collapse All — 100,000 lines; change markers — 300,000 lines; change popup — 100,000 lines; matching bracket and block search — 2,000,000 units from the caret; encompassing block for ⌘− — 5,000 lines up; block end — 20,000 lines; search matches — 100,000.
- The sum of selection characters for the status bar is calculated with cache: extending the selection by one line costs one line, not all.

## What is missing

- Automatic matching brackets and quotes, auto-completion.
- Word and line selection by dragging after double and triple click; dragging selected text with the mouse.
- Search for matches across line boundaries.
- Tab width settings (always 4 cells) and manual file indent selection.

## Verification

Debug launch: `MODEST_DUMP=<file>` and steps in `MODEST_DO` (comma-separated), parses `debugHooks()` into `main.swift`.

- Input and commands: `type:<text>`, `key:<shortcut>` (in `keyDown` editor), `menukey:<shortcut>` (first menu, like a real key), `do:<selector>` (key command, goes to all carets: `do:moveRight:`), `press:<key>` (via event queue), `esc`, command name from `Command` (`duplicateLine`, `toggleComment`, `foldCollapse`…).
- Carets: `carets:add:L:C`, `carets:column:L:C:L:C`, `carets:clone:1` / `carets:clone:-1`; `goto:L:C`.
- Folding and scrolling: `fold:N` (toggle block of line N), `click:N` (real click on chevron), `scroll:N`.
- Color: `pick:L:R:G:B:A` (0–255 and alpha 0–1) — the real color panel does not open in the test.
- Search: `MODEST_FIND=<query>`, `MODEST_REPLACE=1` (show replace) or `MODEST_REPLACE=all` (replace all with `REPLACED`).
- Settings — as arguments (`-softWrap YES`, `-caret block`, `-lineNumbers NO`), not as toggle steps.
- In the dump: buffer text, then `@caret L:C selection …`, `@carets` (last main), `@changes`, `@errors`, `@folds` (blocks, number of rows, top line), `@colors`, `@encoding … read-only`, `@status`.
- Snapshot: `MODEST_SNAPSHOT=<png>`; the caret in it is drawn by `MODEST_CARET=1`, chevrons by `MODEST_GUTTER_HOVER=1`, line flash is extended by `MODEST_FLASH=<seconds>`.
- `type:` in the background window types into the editor, even when focus should be in the search field.
- Tests without window: `Tests/EditingTests.swift`, `EditorCommandTests.swift`, `FoldingTests.swift`, `SearchTests.swift`, `ReplacementTests.swift`, `SearchOptionsTests.swift`.
- Search bar: steps `find`, `replace`, `findtype:<text>`, `findNext`, `findPrevious`, `matchCase`, `words`, `regex`, `esc`; in the dump `@find` — query, counter, `red`, enabled options. Block guide — `@guide`.
