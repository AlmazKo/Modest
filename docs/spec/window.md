# Window and editor controls

This chapter covers the window layout, toolbar, menus, status bar, popups, settings, folder search, Run, read-only Git integration, and the About window. It also describes where the controls differ from IntelliJ IDEA.

Related chapters cover [editing](editor.md), [rendering](rendering.md), [syntax and navigation](syntax.md), the [file tree](tree.md), [documents](documents.md), [file views](views.md), and [tabs](../tabs.md).

## Product scope

Modest is a small macOS text editor built with AppKit, a Metal text renderer, and tree-sitter.

- Features must serve the open file or folder tree. Until a feature is opened, it must add no cost to startup, typing, or memory use.
- The target for the window and first frame is about 110 ms. The target for input is under 1 ms. Expensive work runs off the main thread after the first frame.
- Git integration shows the current branch, change markers, a change popup and read-only commit history with diffs. Use the terminal for commits, staging, branch management, and push. Modest has no separate changes panel.
- Scripts run in the user’s terminal. Modest has no embedded console, process manager, agent chat, or task panel.
- Editing behavior, command names, and shortcuts follow IntelliJ IDEA. The toolbar uses standard monochrome Mac buttons, like Xcode.

## Window

Single window; each open file is a tab in its toolbar.

- **First launch**: 1000×680 pt centered on screen; minimum 560×240.
- **Frame is remembered** on every move and at the end of resize (`windowFrame` in defaults) and is restored if it intersects at least one screen; otherwise the window centers.
- **Title bar is hidden**: `titleVisibility = .hidden`, transparent title bar — files are named by the tab strip. System title is still set (visible to Mission Control and Window menu): file name; without file — open folder name; without folder — “Modest”. `representedURL` — tab file, “modified” dot in close button — `isDocumentEdited`.
- **System window tabs are disabled** (`allowsAutomaticWindowTabbing = false`).
- **Closing the window** first asks about unsaved tabs (`confirmDiscardAll`); closing the last window quits the app. Quit (⌘Q) asks the same.
- **Side mouse buttons** (3 and 4) — Back and Forward, like in IDEA.

How it works: `AppDelegate.showWindow()` runs before `NSApplication.run()` — the window and first frame do not wait for launch to finish. `.fullSizeContentView` is inserted after `window.contentView = root`, then `raiseTitleBar()`: otherwise content overlaps the title bar. The frame is stored by its own key, not `setFrameAutosaveName`: that one remembers the frame without the toolbar height, and the toolbar attaches after launch — the window would otherwise appear lower.

## Window Layout

Window content is `RootView`; with an open folder it becomes the right part of `NSSplitViewController`, with the sidebar on the left.

Top to bottom in `RootView`:

1. **Strip below the toolbar** (`bar`): content goes under the title bar and toolbar, the editor takes full height and detects how much of its top is covered (`editor.topInset`). The strip is `NSVisualEffectView` (`.menu`, `withinWindow`): text going under it shows through blurred. Over the blur is `wash`: the current theme’s page color with 0.86 alpha (text under the strip is a faint shadow, not a gray band). Below the strip is a hairline (`rule`).
2. **File search strip** (`strip`, 36 pt) — shown while searching; the blur strip grows by its height. The search itself is [editor.md](editor.md).
3. **Editor area**: the editor, or a table/page (`table`, see [views.md](views.md)), or a note (`notice`: file failed to open, “Select a file”, first screen — [documents.md](documents.md)). While a table or note is active, the editor is hidden. Table and note start below the strip; the editor starts at the very top.
4. **Status bar** (22 pt) at the bottom, if enabled.

- **Sidebar** is built on first folder open: width from 230 to 480 pt, on creation — remembered (`sidebarWidth`), but not less than 310. Width is saved with the window frame and when hiding the sidebar (if ≥ 160). Hide/show — View → Project Files (⌘1) or toolbar button; disabled without a folder.
- **Before the toolbar** (built after the first frame) the editor sits lower by `topInset` — exactly where the grown title bar leaves it; the difference is measured on each launch and stored in `toolbarInset`.
- **Space below the status bar is kept from launch** (`keepsStatusRoom`), the bar itself is built with the toolbar: text does not shrink visibly.
- **Background window** shows the strip without blur, like Finder (`followsWindowActiveState`).

How it works: `RootView.arrange()` lays out children manually and fixes only changed frames; `layout()` repeats it. Why: the search strip uses constraints, which enables Auto Layout for `RootView`, and without the repeat the blur panel stretches to fill the window. The color of `wash` and the status bar background comes from the theme (`tint()`), not system material, and updates on `Settings.changed` and appearance change.

## Toolbar

One row with the window title (`toolbarStyle = .unifiedCompact`, icons only). The toolbar width belongs to tabs, the rest are buttons. The toolbar is built after the first frame (`attachToolbar` in `applicationWillFinishLaunching`): its construction took a third of the launch time.

On the left, above the sidebar (inserted when a folder is open; `FindToolbar.sidebarItems`):

| Element | What it does | When visible |
|---|---|---|
| Sidebar (`sidebar`, `sidebar.left`) | Hides and shows the file tree (⌘1) | Always, while a folder is open |
| Scopes ☆⌄ (`scopes`) | Menu of saved folders: path with `~`, the open one is marked with a check; selection opens the folder | Sidebar is shown and there is at least one scope |
| «…» (`treeOptions`) | What the tree shows: File Size / Date Modified / Nothing; Git Status Marks, Hidden Files, Ignored Files, Compact Folders | Sidebar is shown |

- When the sidebar is hidden, «…» and ☆⌄ hide immediately; when shown, they return after 0.3 s — shown immediately, they move onto the toggle and slide out from under it.
- ☆⌄ is its own capsule with an arrow (`showsIndicator`): the arrow also prevents it from merging into one capsule with «…».
- The scopes and tree options themselves are in [tree.md](tree.md).

In the middle — the **tab bar** (`tabs`, not less than 120 pt wide, takes up everything left by the buttons; see [../tabs.md](../tabs.md)). At its right edge — a short status: git branch (only when no folder is open), «loading…», while a large file is being read, and, if the status bar is disabled, non-UTF-8 encoding or orange «read-only: not valid <encoding>».

On the right, in this order (`FindToolbar.order`):

| Button | What it does | When visible |
|---|---|---|
| Errors (`errors`, red ⚠) | Syntax errors menu «line:column message», up to 60 lines, then «…and N more»; selection jumps to the error. Tooltip — how many errors or error under the caret | The file has syntax errors and the file is shown |
| Run ▶ (`run`) | Runs the file in the terminal; above `package.json` and `Makefile` — a drop-down list of targets (capsule with an arrow). Tooltip — «Run in the terminal: <command>» | The file can be run (see «Run») |
| Add Row + (`addrow`) | New table row below the current one | CSV/TSV shown as a table |
| Table Format (`tableformat`) | Choose the separator, quote character and header setting for this tab | CSV/TSV shown as a table |
| Font Preview (`fontPreview`) | Switch between the specimen and glyph grid, select a face or change weight | A [font](views.md#fonts) has loaded |
| Model Display (`model`) | Choose Materials, Solid or Wireframe directly, or toggle Dark background below the separator | A 3D scene has loaded |
| HTML Preview Options (`htmlOptions`) | Choose whether the page runs JavaScript, applies styles and loads images. Highlighted while scripts are enabled. | HTML preview only |
| Formatting (`render`) | Toggles `renderMarkdown`. HTML uses a globe to preview and angle brackets to return to source. Markdown uses crossed-out angle brackets while markup is hidden. CSV/TSV: `tablecells`, filled, while the table is shown | File is Markdown, HTML, CSV, TSV, SVG or a text model |
| File Structure (`outline`, list) | Markdown file headings in a popup under the button | Markdown only |
| Search (`search`, magnifying glass) | Opens and closes the file search bar (⌘F only opens) | Always |

- Buttons that have nothing to do do not dim, but hide.
- All right buttons are template and monochrome; exception — the error icon, it is pre-filled with red.
- Difference from IDEA: ▶ black, not green — buttons do not stand out, unlike in Xcode.

How it works: `FindToolbar` (toolbar delegate and search bar owner), right buttons are `DiscItem`: system glass circle button in the item view. Why not a standard bordered element: adjacent bordered toolbar elements merge into one capsule, while `.space` sets them to button width. `DiscItem` itself stores `action`/`target` (for an item with a non-control in the view, the toolbar does not hold them and returns nil) and can be a dropdown list (`onMenu`). The tab bar width is defined by outdated `minSize`/`maxSize`: width constraints push elements into «»». The scopes menu is kept populated (`refreshScopes`): an empty menu from a toolbar button does not open.

## Main Menu

The menu is built from a list of commands (`Command`), keys are provided by the keymap (`Keymap`); by default — IntelliJ IDEA keymap for macOS. Keys below are defaults; they are changed in Settings → Keymap.

| Menu | Item | Keys | Action |
|---|---|---|---|
| Modest | About Modest | | About window |
| | Settings… | ⌘, | Settings window |
| | Hide Modest / Hide Others | ⌘H / ⌥⌘H | System |
| | Quit Modest | ⌘Q | Exit, after asking about unsaved changes |
| File | New | ⌘N | New untitled tab |
| | Open… | ⌘O | File or folder (folder — in sidebar) |
| | Open Recent ▸ | | Up to 8 folders, then up to 15 files, existing only; Clear Menu |
| | Save / Save As… | ⌘S / ⇧⌘S | |
| | Reload from Disk | ⌥⌘Y | Reread file, asking about unsaved changes |
| | Reopen with Encoding ▸ / Convert to Encoding ▸ | | Encoding lists ([documents.md](documents.md)) |
| | Reveal in Finder | | |
| | Run | ⌃⇧R | See “Run” |
| | Close | ⌘W | Closes tab, not window |
| Edit | Undo / Redo | ⌘Z / ⇧⌘Z (also ⌥⇧⌫) | |
| | Cut / Copy / Paste / Select All | ⌘X (also ⇧⌦) / ⌘C / ⌘V / ⌘A | |
| | Add Selection for Next Occurrence / Unselect Occurrence / Select All Occurrences | ⌃G / ⌃⇧G / ⌃⌘G | |
| | Duplicate Line or Selection / Delete Line | ⌘D / ⌘⌫ | |
| | Move Line Up / Down | ⌥⇧↑ / ⌥⇧↓ | |
| | Move Statement Up / Down | ⇧⌘↑ / ⇧⌘↓ | |
| | Start New Line / Start New Line Before Current | ⇧↩ / ⌥⌘↩ | |
| | Join Lines | ⌃⇧J | |
| | Comment with Line Comment / Comment with Block Comment | ⌘/ / ⌥⌘/ (also ⇧⌘/, ⌃⇧/) | |
| | Toggle Case / Reformat Tables | ⇧⌘U / ⌥⌘L | |
| | Extend Selection / Shrink Selection | ⌥↑ / ⌥↓ | |
| Edit → Find | Find… / Replace… | ⌘F / ⌘R | File search bar |
| | Find Next / Find Previous | ⌘G / ⇧⌘G | Without open bar — opens it |
| | Find in Files… | ⇧⌘F | Text search in folder |
| | Match Case / Words / Regex | ⌥⌘C / ⌥⌘W / ⌥⌘X | Search options: folder search panel, if keyboard is in it, otherwise search bar |
| Navigate | Go to File… | ⇧⌘O | File search in folder |
| | Go to Line:Column… | ⌘L | Dialog with “line:column” field |
| | File Structure | ⌘F12 | Markdown headings; for other files disabled |
| | Go to Declaration | ⌘B | [syntax.md](syntax.md) |
| | Back / Forward | ⌘[ / ⌘] (also ⌥⌘← / ⌥⌘→) | Window history |
| | Last Edit Location | ⇧⌘⌫ | |
| | Move Caret to Matching Brace / Code Block Start / Code Block End | ⌃M / ⌥⌘[ / ⌥⌘] | |
| | Next Change / Previous Change | ⌃⌥⇧↓ / ⌃⌥⇧↑ | See “Git” |
| | Next Conflict / Previous Conflict | none | |
| | Next / Previous Highlighted Error | F2 / ⇧F2 | |
| View | Project Files | ⌘1 | Sidebar; disabled if no folder is open |
| | Soft Wrap, Line Numbers, Show Invisibles, Minimap, Status Bar, Syntax Check, Show Preview | none | Checkboxes; Show Preview is disabled if the file has no content to render |
| | HTML Preview Options | none | HTML preview only. Same three choices as the toolbar menu. |
| | Side by Side | none | Checkable in a text diff, also available from either pane’s context menu |
| | Bigger / Smaller / Actual Size | ⌃⇧. / ⌃⇧, / ⌘0 | Font size ±1 and 12 pt; on Markdown pages — page size ±1 and 15 pt |
| | Collapse / Expand / Collapse All / Expand All | ⌘− / ⌘= / ⇧⌘− / ⇧⌘= | Folding |
| Window | Minimize / Zoom | ⌘M / — | |
| | Select Next Tab / Select Previous Tab | ⌃⇥ / ⌃⇧⇥ (also ⇧⌘] / ⇧⌘[, ⌃→ / ⌃←) | Disabled when only one tab is open |
| | Select Tab ▸ #1…#9, Select the Last Tab | none | Like in IDEA: no default keys |

- **Keys without ⌘ and ⌃ are not shown in the menu** (⌥⇧↑, ⇧↩, ⌥↑, F2…): as key equivalents they would trigger during text input. These are caught by the editor `keyDown` — they work while the keyboard is in the editor.
- **IDEA secondary keys** («also …» in the table) — hidden menu items only for the key (`allowsKeyEquivalentWhenHidden`); they are not in settings. A secondary key reassigned by the user to another command yields (`Keymap.others`). ⌥⇧⌫ and ⇧⌦ — without ⌘/⌃, caught by the editor.
- **Tab keys** in Window (⌃⇥, ⇧⌘] and reverse; with arrows — ⌃→ in IDEA, ⌥⌘→ in VS Code and Sublime, `Keymap.tabArrows`) are hardcoded in the menu and not configurable in Keymap.
- **Disabled items** (`validateMenuItem`): Reload from Disk — no file on disk; Save / Save As — while the file is still loading, not opened, or no tab; Reveal in Finder — no file; Run — nothing to run; Reopen — no file on disk or while still loading; Convert — file is read-only; Clear Menu — lists are empty.
- **Menu is rebuilt entirely** on keymap change (`Keymap.changed`); submenus Open Recent, Reopen and Convert persist between rebuilds and populate on open (`menuNeedsUpdate`).
- **Right-click in text**: Cut, Copy, Paste — Go to Declaration — Reveal in Finder.
- **Go to Line:Column** — popup with field at the top of the editor area (`Popup.Question.prompt`), showing current position; `12` or `12:5`, non-numeric is treated as 1. In the table, it leads to the table row that is this file line.

How it works: `MainMenu.build(delegate:keymap:)`, `Command` (header and selector; text commands are executed by `EditorView`, others — by `AppDelegate` in a responder chain), `Keymap.idea`. Tests — `MainMenuTests`, `LocalizationTests`.

## Status Bar

Thin strip at the bottom of the window, like in IDEA. Disabled by default; enabled via View → Status Bar (`statusBar`).

The 3D preview shows vertex count, file format and zoom.

From right to left from the right edge: **encoding**, **position**, **total count**; to the left — **warning**.

| Element | What it shows |
|---|---|
| Total | `812 lines` — lines in file; in table `120 rows, 6 columns` |
| Position | `12:34` — caret line and column. With selection: `12:34 (15 chars)` or `12:34 (15 chars, 1 line break)`. Multiple carets: `3 carets` |
| Table position | File line and cell cursor column; with range — ` (3 × 2 cells)`; if selected area has ≤20,000 cells, all non-empty are numbers and count >1 — also `Sum … Avg …` (comma in number reads as dot) |
| Encoding | File encoding name, UTF-8 too |
| Warning | Orange `read-only: not valid <encoding>` — file read inaccurately and not editable |

- **Position — button**: opens Go to Line:Column. **Encoding — button**: menu Reopen with Encoding / Convert to Encoding above it.
- **No file** (empty tab, “Select a file”, file failed to open) — bar is empty.
- **While status bar is enabled, it shows encoding**; disabled — non-UTF-8 and “read-only” move to right edge of tab bar.
- Character count in selection — in UTF-16 units, line breaks included.
- Font 11 pt, secondary color; background — theme page color, hairline on top.

How it works: `StatusBar` (four `NSButton` without border), `AppDelegate.syncStatusBar` / `updateStatus`, `EditorView.positionStatus`, `Sheet.positionStatus`. `updateStatus` arrives on every caret move, so only cheap (~30 μs): `StatusBar.show` updates only changed labels, and multiline selection length uses cache (`units(of:)`: whole file 30 MB lines — 1.4 ms, next selection line costs one line). Built after first frame, with toolbar.

## Popups

Everything that appears above editor — opaque, theme page color, with corners and shadow. System `NSPopover` not used: it’s glass, text visible through it, cannot be filled.

- **Appearance**: corners 12 pt (`Popup.radius`), hairline border 0.5 pt (white 22% in dark theme, black 16% in light), background — `Popup.page`. Own shadow, two heights (`Popup.shade`): window over text — raised (radius 16, offset 6), line note — low (radius 3.5, offset 1).
- **Selected list row** (`Popup.Row`) — light blue rounded badge with margin from edges; text on it same color as others.
- **`Popup.Panel`** — window without border and system shadow, child of editor window; takes keyboard, doesn’t move. Around card 40 pt transparent field for shadow: click on it — click away. Closes on Esc and on keyboard loss. Folder search panel made this way.
- **`Popup.Drop`** — a list that drops down from a location in the window: 6 pt below it, left edge 22 pt to the left of the location (`trailing` — right edges aligned, `centered` — centered). Does not go off-screen (8 pt margins); if there is no space below, it appears above. Closes on Esc, click outside, and anything that takes keyboard focus; keyboard focus returns to the window. This is how the Go to Declaration and File Structure location lists are implemented.
- **`Popup.Question`** — any question or message, positioned relative to the item being asked about; Modest has no system alerts. Appears below the center of the item, above if there is no space below, inside at the bottom if the item occupies the entire view; does not go beyond the edge of its window. Only one at a time. Three types:
  - **inline** — text, Cancel, and one button (deleting table rows, trash without explanations);
  - **with explanation** — question, smaller line below it, buttons on the right: Cancel, then answers, the first answer is the rightmost and is triggered by Return (Save / Don't Save; Reload; Overwrite; Recreate; Save in UTF-8; Restore);
  - **with field** — Go to Line:Column. Esc means “no”. A question without which work cannot proceed (`choose`, `prompt`: unsaved, overwrite, encodings, Go to Line, trash, reset keymap) holds clicks and keys until answered, and does not close when keyboard focus moves to another application. A question that can be left (`ask`: deleting table rows, “file changed on disk” — Reload / Keep Mine) closes on click outside — this means “no”. Where it appears: question about a file on screen — below its tab (if no tab in the bar — at the top of the editor area), about a tree or table row — below it, about keymap — below the Restore Defaults button.
- **Change popup** (`ChangePeek`) — not a window, but a view inside the editor: moves with the text (see “Git”).

How it works: `Popup.swift`. The Metal view inside the popup is clipped by a layer with `clipsToBounds = true` — without it, AppKit resets `masksToBounds`.

## Settings

A separate window (⌘,) in the style of System Settings: on the left, a list of sections (200 pt, not collapsible), on the right — a column of “islands”. Window width is constant (780 pt), height from 360 pt; the section names itself in the title. Changes take effect immediately, there is no “apply” button. Each setting is stored in `UserDefaults` under its own key; **any can be overridden by a launch argument** `-key value` (`-statusBar YES`, `-caret block`, `-pageSize 18`).

The sidebar lists **General**, **Editor** and **Keymap**. General opens first. Each section keeps its scroll position while switching sections. Reopening Settings returns to the last section used in the current session.

Type font sizes, row spacing and line spacing directly. Font sizes accept one decimal place with a point or comma. Row spacing uses whole points. Return, Tab or leaving the field applies the typed value. Escape or an invalid value restores the last applied value. Hover over the field to see its range.

↑ and ↓ apply changes immediately and keep the field active. Each step changes a font size by 0.5 pt, file tree row spacing by 1 pt or editor line spacing by 0.1. The arrows stop at the limits.

### General

| Setting | Values | Default | Key |
|---|---|---|---|
| Appearance | Follow System, Light, Dark | Follow System | `appearance` (`system`/`light`/`dark`) |
| Theme | IDEA, IDEA Classic / Darcula, GitHub — each has light and dark variants | IDEA | `theme` |
| Markdown Text Size | 11–24 pt | 15 | `pageSize` |
| Sidebar File Tree → Font size | 8–18 pt | 13 | `treeSize` |
| Sidebar File Tree → Row spacing | 2–10 pt | 6 | `treeSpacing` |
| Sidebar File Tree → Show indent guides | on/off | on | `treeGuides` |
| File Tabs → Icons in Tabs | on/off | on | `tabIcons` |
| File Tabs → Extensions in Tabs | on/off | on | `tabExtensions` |
| Run → Terminal | Default (app for `.command`) and installed from Terminal, iTerm2, kitty, Ghostty | Default | `runTerminal` (bundle id, empty — Default) |

### Editor

| Setting | Values | Default | Key |
|---|---|---|---|
| Font | Default (system monospace) and installed monospace families | Default | `fontFamily` (empty — system) |
| Size | 8–48 pt | 12 | `fontSize` |
| Main Weight | Regular styles of the family, from light to bold | Regular of the family | `fontFace` (PostScript name) |
| Bold Weight | Automatic and styles heavier than the main one | Automatic | `fontBoldFace` |
| Line Spacing | 1–3 | 1.1 | `lineSpacing` |
| Ligatures | on/off | off | `ligatures` |
| Caret | Bar, Underline, Block | Bar | `caret` (`bar`/`underline`/`block`) |
| Show Invisibles | on/off | off | `showInvisibles` |
| Spaces and Tabs | All, Selection Only, Trailing Only | All | `whitespace` (`all`/`selection`/`trailing`) |
| Show Line Endings | on/off | on | `showLineEndings` |
| Syntax Check | on/off | on | `syntaxErrors` |
| Autosave | on/off | on | `autosave` |
| Fold by Default → Imports | on/off | on | `foldImports` |
| Fold by Default → Comments | on/off | off | `foldComments` |

- **Changing the family resets both weights**; changing the main weight resets the bold: the bold would not be readable if it were not heavier than the text. Weight lists are empty or single-line — selection is disabled.
- **Difference from IDEA**: default line spacing is 1.1, not 1.2.
- The first visit to **Editor** loads the monospaced font list.

Settings without a row in the window:

| Where | Setting | Default | Key |
|---|---|---|---|
| View | Soft Wrap | off | `softWrap` |
| View | Line Numbers | on | `lineNumbers` |
| View | Minimap | off | `minimap` |
| View | Status Bar | off | `statusBar` |
| View, toolbar button | Show Preview | on | `renderMarkdown` |
| «…» above tree | File Size / Date Modified / Nothing | File Size | `treeDetail` (`size`/`date`/`none`) |
| «…» above tree | Git Status Marks | off | `treeGitMarks` |
| «…» above tree | Hidden Files | on | `treeHiddenFiles` |
| «…» above tree | Ignored Files | on | `treeIgnoredFiles` |
| «…» above tree | Compact Folders | on | `treeCompactFolders` |
| window itself | window frame, sidebar width, toolbar height | | `windowFrame`, `sidebarWidth`, `toolbarInset` |

Show Invisibles and Syntax Check are in the window and in the View menu — this is one setting.

### Keymap

- At the top **keymap selection**: IntelliJ IDEA (macOS), Visual Studio Code (macOS), Sublime Text (macOS), below the line — custom. Selection immediately rebuilds the menu.
- Below are buttons: **Duplicate…** — custom keymap, a copy of the selected one: prompts for a name (suggests “… copy”; if taken, appends a number; if empty, beeps) and immediately selects it; **Delete…** — only for custom keymaps, with confirmation; the built-in keymap it was derived from becomes selected; **Restore Defaults…** (with confirmation) — restores keys of the built-in keymap, or for custom ones, those of the keymap it was derived from.
- Commands by groups: File, Edit, Lines, Find, Navigate, View, Tabs; each has a button showing keys or “None”. The minus key appears as − in shortcut labels. Its stored binding and keyboard input still use the hyphen key.
- **Clicking a button — “Press shortcut…”**, the next combination becomes the command’s key. ⌫ removes the key, Esc leaves it as was. Valid are combinations with ⌘, ⌃ or ⌥, or a key that prints nothing (F-keys, arrows); otherwise, a beep.
- **A combination taken by another command moves to the new one**, the old one loses the key.
- During recording, ⌘-combinations do not go to menus: recording ⌘D does not duplicate the line.

How it works: `SettingsWindowController.shared` (panels are created on first show of the section), `Settings` in `Theme.swift` (each change sends `Settings.changed`), `Keymap.current`. In defaults: `keymapName` — selected keymap (`idea`, `vscode`, `sublime` or custom name); `keymap`, `keymap.vscode`, `keymap.sublime` — only differences from built-in: command → record of form `cmd+shift+k`, empty string means key removed; `keymaps` — custom: name → `base` and same differences. In debug run, keymap is set by argument `-keymapName vscode`.

## Folder Search

One panel above the window with two tabs, like Search Everywhere in IDEA: **Files** — Go to File (⇧⌘O), **Text** — Find in Files (⇧⌘F). The magnifying glass above the file tree opens the panel on the tab where it was left (first time — Files).

**Where it searches**: folder in the sidebar; without a folder — the git repository containing the file; without a repository — the file’s folder. No folder or file — beep. The path is shown next to the tabs.

**Panel**: width is window width minus 80, from 520 to 780 pt; height 440 pt (Files) or 640 pt (Text); 76 pt below the top of the window, centered. Tabs and path at the top, then a field, a list, in Text a file preview under the list, at the bottom a status line: count on the left, path of the selected on the right (`path` or `path:line`).

The preview draws its background inside the card. The 40 pt shadow margin stays transparent while the preview is visible and after switching back to Files.

| Key | Action |
|---|---|
| ↑ / ↓ | Select in list |
| Page Up / Page Down | By 10 lines |
| Return, double click | Open selected and close panel; nothing to open — beep |
| Tab, ⇧Tab in field | Other tab, typed text moves with it |
| ⌥⌘C / ⌥⌘W / ⌥⌘X | Match Case / Words / Regex (Text only) |
| Esc, click outside, loss of keyboard focus | Close |

- Clicking a list item selects it; the keyboard remains in the field.
- Each tab remembers its text; upon opening, it is fully selected.
- **Opening**: a file opens in a persistent tab. From Text — caret on the found item, which is selected. From Files with `:line[:column]` — caret there.

### Files — Go to File

- **Nothing typed** — recent files from this folder (up to 30, only those still in the file list); status “Recent files”.
- **Sequential name letters, case-insensitive**: each letter is either immediately after the previous one or at the start of a word in the name (`pse` finds `ProjectSearch.swift`, `tree` — `FileTree.swift`, `ree` — nothing). The first letter is always the start of a word. A word starts with the first letter of the name, after `.`, `_`, `-`, a space, and with an uppercase letter following a lowercase one.
- **Up to `/` — folders on the path**: their letters in order in the path before the name (`src/main` finds both `src/main.swift` and `Sources/main.swift`).
- **`:12` or `:12:5` at the end** — line and column, not part of the name.
- **Order**: by score — word start, first letter of name, consecutive letters, name starts with typed text (+60), typed text equals name without extension (+80); penalty for late first letter, breaks, long name, and deep path. On equal score — shorter path, then alphabetical.
- **No more than 200 files shown**; status: “N files”, “N files, first 200 shown”, or “No files found”.
- In the line: type icon, name with highlighted letters, gray for folders.

### Text — Find in Files

- **Opens with text selected in the editor**, if the selection is within a single line (as in IDEA).
- **Options** — same Cc / W / .* as in file search, without “in selection”; the panel has its own options and does not affect the search bar.
- **File mask**: patterns separated by commas or `;` — `*.kt, *.java`; `!` excludes — `!*.min.js`. A pattern without `/` is compared to the file name, with `/` — to the path from root (`fnmatch`). Empty — all files.
- **Search starts 0.12 s after the last letter**: otherwise each letter would re-read the entire folder. A new query cancels the ongoing one.
- **Result line is a file line**, regardless of how many matches it contains: text from the first non-space character, no longer than 300 characters, with the match highlighted; on the right, the file name and line number.
- **No more than 1000 lines**: beyond that, status “1000+ lines”, as in IDEA. Otherwise — “N lines in M files”; while searching — “Searching…”, then instead of the file count “…”; nothing — “Nothing found”.
- **Results arrive in batches** (200 lines or every 50 ms); the selected line does not jump during this.
- **Skipped**: empty files, files larger than 20 MB, non-text; for a simple ASCII query without regex, a file that does not contain the query in bytes is not decoded at all (except UTF-16/32).
- **Preview** — read-only editor below the list (list is 42% height, no less than 120 pt): file of the selected line with syntax highlighting, found items shown and highlighted. File is read off the main thread; the same file for an adjacent line is not re-read. No results — preview is empty (while searching, the previous one remains to avoid flickering on every keystroke).

### Which files

- Search, result previews and symbol lookup open regular files relative to the project directory descriptor. They reject symbolic links below that directory and check size limits before reading.
- **In git repository** — what git would track: tracked and new non-ignored (`ls-files -co --exclude-standard`), without those removed from the working tree.
- **Outside git** (or git listed nothing) — folder traversal without hidden files, package contents, and folders `node_modules`, `build`, `target`, `dist`, `out`, `Pods`, `DerivedData`, `vendor`, `venv`; no more than 50,000 files.
- List is sorted and lives for 5 s for one folder: consecutive letters do not re-list it.

How it works: `ProjectSearch` (panel `Popup.Panel`, lines `Popup.Row`), `ProjectFiles` (list on its own queue, `ProjectCache`), `FileQuery` (scores — iterate all occurrences of each letter: names are short), `TextSearch` (one run, cancellable by flag; files read one by one in background), `SearchOption` and `OptionToggles` — common option badges for search bar and panel. Test — `SearchOptionsTests`. Panel is created on first use.

## Run

▶ in toolbar and File → Run (⌃⇧R) run the file from the tab **in the user's terminal**, in a new window that remains after the script ends. Modest has no own console, it does not hold the process.

**What can be run** (file must be on disk and open):

- An executable file with a shebang runs directly. For other files a shebang must name an absolute interpreter path with plain arguments. Shell syntax, quoting and substitutions disable Run for that shebang. Package script names beginning with a dash or containing NUL are omitted.
- **Without `#!` — by extension**: `sh`, `command` → `sh`; `bash`; `zsh`; `fish`; `py` → `python3`; `rb` → `ruby`; `js`, `mjs` → `node`; `pl` → `perl`; `php`; `lua`; `swift`.
- **`package.json`** — scripts from `"scripts"` in file order: `<manager> run '<name>'`. Manager — by lock file nearby: `pnpm-lock.yaml` → pnpm, `yarn.lock` → yarn, `bun.lock` / `bun.lockb` → bun, otherwise npm.
- **`Makefile`, `makefile`, `GNUmakefile`** — targets: lines starting with a letter or digit, with name up to `:` of letters, digits, and `_-./`; assignments (`:=`) do not count, duplicate name — once. Command — `make '<target>'`.
- Targets are read from editor text, saved or not; not searched in files from 20,000 lines.

**Behavior**:

- Above a script, a button runs it; the tooltip names the command. Above a file with targets, the button is a dropdown: target name, subtitle is script text (up to 80 characters), tooltip is the command. ⌃⇧R over such a file opens this list.
- Nothing to run — no button, menu item is disabled.
- **Unsaved file is saved before running**, as in IDEA: the file from disk is executed. If saving fails, no run occurs.
- The command runs from the file's folder; the file name is enclosed in single quotes.

Modest creates a fresh `modest-<UUID>.command` in the temporary directory using exclusive creation and mode 0700. The terminal runs this script, which removes itself before changing directories.

```sh
#!/bin/sh
/bin/unlink "$0"
cd '<file folder>' || exit
exec "${SHELL:-/bin/zsh}" -l -i -c '<command>'
```

The interactive login shell uses the user's normal terminal environment.

- **Terminal** — selected in Settings → General → Run → Terminal; by default — the app that opens `.command` files (macOS has no 'default terminal', this is the closest), otherwise Terminal.
- No terminal or file not written — beep.

How it works: `Runner` in `Run.swift` (`command(for:firstLine:)`, `targets(for:text:)`, `launch`), `AppDelegate.runFile` / `showRunnable` / `runMenu`. Button visibility is recalculated with each `updateTitle`.

## Git, read-only

Modest asks git and changes nothing in it: all calls are read commands with `--no-optional-locks`. Commit, stage, branches, and push are done in the terminal.

**How it reads**:

- Modest prefers the Git binary in Command Line Tools or Xcode and then tries Homebrew. It runs Git off the main thread through macOS sandbox-exec with writes to ordinary files, network access, forking and execution of other tools denied. Hooks, filesystem monitors and lazy fetches are disabled. The default output budget is 64 MiB. If the sandbox or Git is unavailable, the query fails.
- **Repository** — the nearest parent folder with `.git` (symlinks allowed).
- **File in HEAD** — `git show HEAD:<path>`; **folder status** — `git status --porcelain=v1 -z --ignored=matching` (`matching`: ignored folder is named but not traversed — otherwise `node_modules` takes seconds); **branch** — from file `.git/HEAD` without running git, with linked working trees (`gitdir:`).
- **When it asks**: after the first frame, on app return, after save and autosave, 0.3 s after disk changes in the open folder, on folder open, rename, re-read. When switching tabs in the same repository, only HEAD of this file is asked — one process instead of three.
- Response to an outdated request is discarded; HEAD with the same bytes is not decoded again.

**Branch**:

- With an open folder — in the [Git footer](tree.md#git-footer) at the bottom of the sidebar. Only the open folder determines which repository supplies the branch, even when viewing a file from another repository.
- File opened without a folder — at the right edge of the tab bar, with a branch icon.
- HEAD is not on a branch — the first 7 characters of the hash.

**Commit History and Review**

- Click the clock beside the branch in the sidebar. The popup starts at All branches and includes the current HEAD, local and remote branches and commit tags. Each opening snapshots the tips for paging, search and Review. Selecting a branch or tag limits the list to its ancestors without checking it out. The checkmark stays on the current branch.
- The left sidebar groups branch names by slash. Expand a folder to see its branches or search by full name. The sidebar can be hidden with the button beside the search field. Narrow windows start with it hidden.
- Search by case-insensitive literal text in commit messages or by a unique hash prefix of at least four characters. The first result is selected. Use the up and down arrows to move through results. Filter by author, repository-relative file or folder, merge status and first parent. A filtered list omits graph edges across missing commits.
- The panel shows a spinner while loading. History searches run separately from working tree queries. Editing the query or closing the panel stops the previous Git command. Scrolling near the last 15 rows fetches another 100 commits automatically and preserves the selection. There is no total in the footer.
- Settings beside the search field control branch grouping, the graph, reference labels and columns. Author, Date and Time start enabled. The optional Hash column stays searchable when hidden. The footer shows the selected commit’s eight-character hash, author and file count, or the number of selected commits.
- Double-click a row, press Return or click Review. Shift-click selects a range and Command-click toggles individual commits. Only selected commits contribute files. Review combines changes to the same file into one tree entry and one diff. A chain of changes compares the version before the first change with the final version. Line totals reflect the resulting diff.
- If an unselected commit also edits the file, Modest replays the selected changes in a private temporary directory and removes it afterward. If they cannot be combined cleanly, the same tab shows separate patches with commit headings. The checkout, index and Git objects stay untouched.
- Review shows committed changes in the [same tree as local changes](tree.md#commit-review-in-the-tree) and temporarily replaces the editor with the diff. The sidebar shows the selected hash or endpoint hashes in place of the branch, with the active commit’s date and time to the minute on the right. The caption shows the subject for one commit and the selection count for multiple commits. Use the chevrons beside the hash to step through the unfiltered history of the chosen scope or the selected commits. Click the caption or ⓘ for a scrollable panel with messages, tags and metadata for every selected commit. Hover for just the active commit. The diff starts immediately below the tabs or the active Find strip. Select a file or use the chevrons to the left of the file path to see the diff. The default unified layout has old and new line numbers. Git compares each commit with its first parent, or the empty tree for a root commit. Supported pictures open in [image comparison](views.md#image-comparison). Other binary files and text patches larger than 8 MiB show a notice.
- Choose **View → Side by Side** or right-click inside a text diff and choose **Side by Side**. Uncheck it to return to the unified layout. The choice is saved in `sideBySide` for subsequent reviews and applies to SVG Source too. It leaves the image comparison controls unchanged.
- The left pane shows the previous revision and the right pane shows the result. They share the same tab, vertical and horizontal scrolling and status bar. Aligned changes keep their own line numbers and syntax colors. Short replacements also highlight the words that changed. Extra space for an insertion, deletion or a longer wrapped line keeps subsequent lines aligned. Copy uses the selected revision and skips alignment gaps.
- Find searches the unified patch in both layouts. It visits removed and added lines and counts each shared line once. A selected match appears in its corresponding pane.
- Review highlights deleted lines using the old path and source, and added and context lines using the new path and source. Both sides use the editor’s syntax colors over the diff backgrounds. For source blobs above 1 MiB or patches shown separately, highlighting uses the hunks on each side and can lack context outside them.
- Review omits Git headers, line prefixes and missing-newline annotations. A thin rule separates noncontiguous hunks. Find and Copy use the displayed text, preserving source operators, indentation and tab stops. Changes with no text hunks show “No text changes”.
- [Diff tabs](../tabs.md#commit-review-tabs) share the toolbar with document tabs. Double-click a file or tab to keep its diff. Find searches the active text diff, including Source for SVG. Picture previews replace Find with the [picture controls](views.md#picture), including for added and deleted images. Closing other tabs keeps the active diff and its view settings. Selecting a document restores its toolbar controls and leaves the review tree in place.
- Click × beside the timestamp at the bottom of the Git island or press Escape to exit review. ⌘W closes one tab and exits review when the last diff closes. Click the hash to reopen the picker. The ± button returns with its previous state on exit. Review leaves the working tree and index untouched.

**Change markers in the gutter** — only against HEAD; a non-versioned file highlights nothing:

- A bar along modified lines (theme color `modified`) and added lines (`added`), rounded at the start and end of a series; a short horizontal dash at the location of deleted lines. The same colors are used on the minimap.
- Recalculated 0.15 s after editing, outside the main thread; until then, affected lines are considered modified immediately.
- **Limits**: no markers if the file or its HEAD version has 300,000 lines or more; large files with a line index and files still being read are not compared with HEAD; if there are more than 1,500 differences between the common start and end, everything in between is considered modified.
- **Navigate → Next Change / Previous Change** (⌃⌥⇧↓ / ⌃⌥⇧↑) — moves the caret to the start of the next or previous series of modified lines, to the first non-whitespace character; if there is nowhere to go, a signal is played.

**Change popup** — click on a marker, as in IDEA:

- Below the last line of the change, near the gutter; if there is no space below, it appears above the change. It moves with the text.
- An action bar at the top: **Previous Change**, **Next Change**, **Rollback Lines**, **Copy**. Below it are the lines as they were in HEAD: with the same font and syntax colors, on a slightly tinted background.
- **Differs within a line** — highlighted by words in both the old lines and the current text. Not calculated for very long changes or when one side is empty.
- **Shows no more than 20 old lines**, then «… N more lines». For new lines, the popup consists of only the action bar, with Copy disabled.
- **Rollback Lines** restores the HEAD lines to the change location: modified lines are replaced, added lines are removed along with their line break, and deleted lines are restored. This is a standard buffer edit — it can be undone with Undo; git is not touched.
- **Copy** puts the old lines into the clipboard and closes the popup.
- **Previous / Next** move to the adjacent change and open its popup; if there is no adjacent change, a signal is played.
- **Closes**: clicking the same marker again, Esc, clicking in the text or gutter, any edit, or the editor leaving the screen. Clicking the popup itself does not move the caret underneath; its buttons do not steal keyboard focus.
- **Limit**: if a file or the HEAD version exceeds 100,000 lines, the popup does not open.

Git feeds two other places: colors and the "modified only" mode in the file tree ([tree.md](tree.md)) and the folder search file list.

How it works: `Git` (`root`, `head`, `status`, `branch`, `files`), `AppDelegate.askGit(whole:)`, `EditorView.setBaseline` → `LineDiff.marks` (Myers line diff between common start and end), `WordDiff`, `ChangePeek` (view in editor; old lines are drawn by a second `EditorView` in `excerpt` mode — without gutter, caret, or input).

## About Window

Modest → About Modest: a 640×410 pt panel centered on screen with image `AboutArtwork` and a monospaced line "Version <version> · Built <date>". Date is the executable modification time: when this specific copy was built (installing it does not change this). No title bar or minimize/maximize buttons; the panel is draggable from any area, closed by its own button and Esc (⌘W is the tab close command and returns to the main window). Created on first show.

How it works: `AboutPanel.make()`, `AboutView` in `AboutView.swift`.

## Verification

Debug launch: `MODEST_DUMP=<file>` and `MODEST_DO="step,step,…"`; override settings with an argument (`-statusBar YES`), not a toggle step — the launch writes to the same defaults as the user editor.

To reproduce a replacement during startup, set `MODEST_TRACE=open-barrier` together with `MODEST_DUMP`. After writing `snapshot ready` to the trace, the loader waits up to 12 seconds for one byte on stdin. The test replaces the file during this pause. In a step sequence, `expect:loading` verifies that the current tab is still loading and `wait:loaded` waits for completion.

| What | Steps | What to check |
|---|---|---|
| Toolbar buttons | `toolbarpress:render` / `run` / `search` / `outline` / `addrow` (menu button — `errors`, `run` over targets — opens menu) | Colors — `MODEST_SNAPSHOT=<png>` → `<png>.window.png`; button glass — only in the real window |
| Toolbar button menu | `toolbarclick:<tooltip>` — only in the active window, intercepts screen | screenshot of the real window |
| Sidebar width | `sidebarwidth:N` | `@frames`, `@sidebar collapsed` |
| HTML | `wait:html` waits for WebKit to finish loading. Use `toolbarpress:render` to switch views and `htmloption:javascript`, `htmloption:styles` or `htmloption:images` to toggle menu items. | `@html` with the page title, loading or off |
| Menu | `menukey:cmd+shift+z`, command name as step (`toggleSidebar`, `toggleRenderMarkdown`…; `goToLine` opens a modal dialog) | `@menu File > …` — File items with keys |
| Status bar | `-statusBar YES`, `goto:L:C`, `carets:…`, `cellgo:R:C[:+]` | `@status` — displayed elements left to right; `@title` — tab bar title and status; `@encoding` |
| Settings | `MODEST_SETTINGS=<png>`, `MODEST_SETTINGS_ROW=0\|1\|2` | General, Editor or Keymap screenshot |
| Folder search | `gotofile:<text>`, `findinfiles:<text>`, `searchmask:<mask>`, `searchopt:0\|1\|2`, `searchkey:down\|up\|tab\|enter\|esc`, `searchbutton`, then `wait:` | `@search` — tab, folder, query, status, location, preview and lines (found in `{}`, selected — `<`); `<png>.search.png`, `<png>.preview.png` |
| Run | `run`, `runpick:N` | `@run` — `[command]`, `button`, `targets: name = command`, `ran in <terminal>: <command> via <.command path>`; terminal does not open |
| Commit history | `commits`, `commits:<query>`, `commits:ref:<name>`, `commits:filters`, `commits:author:<text>`, `commits:path:<path>`, `commits:merges`, `commits:first-parent`, `commits:bottom`, `commits:select:1:3`, `commits:double:2`, `commits:review`, `commits:esc`, `review:N`, `review:next`, `review:prev`, `review:older`, `review:newer`, `review:info`, `review:caption`, `review:done`, `treedo:exitreview`, `treedo:doubleclick`, `tab:N`, `closetab`. Wait for the Git branch, history results and displayed diff with `wait:branch`, `wait:history` and `wait:patch`. | `@commits`, `@reference`, `@commitnav`, `@caption`, `@captiontip`, `@commitinfo`, `@review`, `<png>.history.png`, `<png>.commit.png` |
| Text diff layout | After `wait:patch`, use `review:split` (context menu), `review:splitLeft` (left pane) or `review:splitView` (View menu). Wait for `wait:split` when turning on. Use `review:scroll:N` to scroll from the left. Launch with `-sideBySide YES` to start in this layout. | `@pane`, `@before`, `@after`, `<png>.diff.before.png`, `<png>.diff.after.png` |
| Image comparison | After `wait:patch`, use `wait:comparison` for a pair. Try `review:image:wipe:30`, `review:image:split`, `review:image:overlay`, `review:image:diff`, `review:image:amount:50`, `review:image:before`, `review:image:after`, `review:image:release`, `review:image:zoom:200`, `review:image:pan:30:50`, `review:image:source` (SVG) | `@imagediff`, `<png>.diff.png` |
| Git | `peek:L`, `peek:next`, `peek:previous`, `peek:rollback`, `peek:copy`, `nextChange`, `previousChange` | `@changes` (`12m 13a 20^`), `@peek`; popup — only via screenshot of the real window |
| About | `about`, `MODEST_ABOUT=<png>` | screenshot of panel |
| Popups | `outline:N`, `choice:N`, `tablerow:ask:R` | `@outline`, `@choice`; question is visible only in the real window |

- Cannot type a comma as a step: it separates steps (mask `*.kt, *.java` — manually only).
- `MODEST_DUMP` waits for the ongoing text search to finish; files and previews are searched in the background — place `wait:` after the step.
- Hooks trigger actions, not clicks: name anything not clicked by a real mouse in the report.
- Unit tests: `MainMenuTests` (menu rebuild, secondary keys), `SearchOptionsTests` (general search options), `LocalizationTests` (command names, plural forms).
