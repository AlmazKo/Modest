# File tree

The sidebar shows the open folder. Use it to browse files, see Git changes, search by name, manage files, and switch between saved folder scopes. The controls follow IntelliJ IDEA conventions. This chapter describes where they differ. See [tabs](../tabs.md) for what happens when you open a file.

## Open Folder

One folder in the window. It is the tree root and is not a line itself: its name is above the lines.

- **Folder opens** via File → Open (panel selects folders too), argument `Modest <folder>`, from Finder, from Open Recent, from the first screen, from scope menu, ↑ button, Open as Root command. New folder replaces the old one; tabs remain.
- **On launch without argument** returns the last opened folder (`State.lastFolder`), — if Finder hasn't passed a file yet.
- **Sidebar builds on first open folder**: before that it doesn't exist, and the window is just one editor. Cannot close the folder, can only hide the sidebar.
- Folder is saved to `State.folders` (last 15, newest first), to `lastFolder` and to the system recent list.
- Until a file is selected, the editor area shows 'Select a file', and the window title is the folder name.
- File not from the folder opens in a separate tab — see [../tabs.md](../tabs.md).

How it works: `AppDelegate.openFolder` creates `FileTreeController` and `NSSplitViewController`, calls `tree.show(_:revealing:)`, then `refreshGit()`. Why lazy: launch without folder doesn't pay for sidebar.

## Folder header

Height 44 pt, with a hairline below.

- **Path**: home folder is written as `~`. Parent part is gray and shrinks from the start, folder name is bold and shrinks in the middle — on narrow sidebar the name survives. Tooltip shows the full path.
- **Git branch** — second line below the path, 11 pt, with a branch icon. This is the branch of the repository containing the open folder (nearest `.git` up); for detached HEAD — first 7 characters of the hash. No repository — path stands alone, centered on the line.
- **Root as folder**: if git ignores it, the path is faded; if there are changes inside and Git Status Marks are enabled — blue dot before the buttons.
- **Buttons on the right**, left to right: ↩ Back, ↑ Enclosing Folder, ± Changed Files, magnifying glass Search in Folder. Round, 21 pt.
  - ↩ **hidden** when there is nowhere to return; takes no space.
  - ↑ **disabled** in `/`. While the root takes longer than half a second to read, a spinner runs in it.
  - ± **disabled** when the folder is not in a repository; enabled — filled with accent color.
  - Magnifying glass opens folder search (see window.md) on the tab where it was left; never disabled.
- **Right-click on the line** — menu with one item: Add to Scopes or Remove from Scopes.
- While quick search is running, a frame with the query appears centered over the line.

How it works: `parentPath`, `heading`, `branchLabel`, `RoundButton` in `FileTreeController.loadView`; branch is set by `AppDelegate.updateTitle` → `tree.branch`. Why buttons are disabled, not hidden: the row should not jump (exception in code — ↩).

## Up and Back

- **↑** shows the folder containing the current one. In `/` — sound signal. The command has no keys or menu item.
- **↩** returns to the folder you left via ↑; tooltip — “Back to “name””. Multiple ↑ in a row stack up, ↩ processes them one by one.
- **Back path is forgotten** after any click outside ↑ and ↩ (left or right button) and any key in the window, as well as when opening another folder by any other method.
- **After ↑ the tree does not collapse folders at the root and on the path to the open file**: the path to the file is expanded, the file is selected. Same when the root is the home folder or its ancestor.

How it works: `showEnclosingFolder`, `showFolderBack`, stack `leftBelow` with local event monitor (`stepWatch`); `shallowRoot` and `revealPath` in `FileTreeController.show`. Why no collapse: collapse looks into each folder in the list, and at the top these are other projects and the entire home folder.

## Open as Root

A folder from the tree becomes the root. Three ways:

- **Open as Root** item in the folder menu;
- **⌘↩** on the selected folder; on a file — sound signal;
- button with arrow to line to the right of the name of the **selected** folder (tooltip Open as Root); absent during renaming.

Back path (↩) is not set in this case.

## Reading Folders

- **Folder is read on first expansion, outside the main thread.** It opens empty and fills when the list arrives.
- **Wait longer than 0.5 s** — a spinner appears in place of the folder icon; at the root, it is in the ↑ button. Fast spinner reading is not shown.
- **The received list is discarded** if the root is already different; if filters (hidden, ignored, only modified) changed during reading, the folder is read again.
- **Nodes are preserved**: on re-reading, a file or folder with the same name and type remains the same node, so expanded folders do not collapse.
- **Synchronously, on the main thread**, the following are read: Expand All (and expanding all in ± mode), refresh (`refresh` — only already read folders), debug steps; folder collapse may peek into an unread folder (`soleFolder`).
- Folders expand and collapse without animation.

How it works: `FileTreeController.read` → `FileNode.scan` (any thread) → `FileNode.install` (main); synchronously — `FileNode.loaded` → `load()`. Why: a large folder on the main thread blocks the entire window. Why no spinner immediately: a folder arriving instantly would only cause buttons to flicker.

## What is shown and in what order

- **Order**: folders first, then files; internally as in Finder (`localizedStandardCompare`: `dir2` before `dir10`, case insensitive).
- **Never shown** `.git` and `.DS_Store`.
- **Symbolic link to a folder** — a file line, does not expand (link cycles are not resolved).
- **Name not fitting in the line** is truncated in the middle; shown fully under the cursor. A line break in the name is drawn as ⏎.
- **Compact Folders**: a chain of folders, each containing only one folder, is one line `src/main/java`. The chain is no longer than 32 links; deeper chains start a new line. The root after ↑, the home folder and its ancestors, and folders on the path to a file after ↑ are not compacted.
- **Indent guides** — hairline lines from each ancestor folder; disabled in Settings (Show indent guides).
- Line font size 11–18 pt (default 13), gap 4, 6, 8, or 10 pt (default 6); line height is `ceil(size × 1.2) + gap`. Settings — see window.md.

How it works: `FileNode.scan` (filter and sort), `FileNode.listed(compact:)`, `soleFolder`, `compactDepth`; lines — `GuideRowView`. Compaction and lines are like in IDEA.

## “…” Menu

The “…” button in the toolbar above the sidebar; visible only while the sidebar is shown. Settings are common for all folders and stored in defaults.

| Item | What it does | Default |
|---|---|---|
| File Size / Date Modified / Nothing | what is shown to the right of the file name | File Size |
| Git Status Marks | letter for a modified file, dot for a folder with changes | disabled |
| Hidden Files | show files starting with a dot | enabled |
| Ignored Files | show files ignored by git (dimmed) | enabled |
| Compact Folders | collapse folder chains into a single line | enabled |

- **Size**: up to 1024 bytes — `N B`, up to 1 MB — `N.N KB`, beyond that `N.N MB` (divisor 1024). Folders have none.
- **Date**: today — time, this year — day and month, older — with year. Tooltip over the column shows the full modification date, regardless of what is displayed.
- Hidden Files and Ignored Files are independent: a hidden ignored file is visible only when both are enabled.
- Changing Compact Folders reloads all rows; Hidden and Ignored update the tree in place.

How it works: `FileTreeController.optionsMenu`, `Settings.treeDetail`, `treeGitMarks`, `treeHiddenFiles`, `treeIgnoredFiles`, `treeCompactFolders`; `settingsChanged`. Why labels are disabled: the name color conveys the same information, and space is given to the name. There is no first empty item in the menu: on macOS it appears as a separate line.

## Git colors and change markers

Status is taken from the `git status` repository of the open folder, read-only.

- **File name**: new or untracked (`A`, `?`) — green; deleted or conflicted (`D`, `U`) — red; modified or renamed (`M`, `R`) — blue.
- **Folder name**: green when all changes inside are new; blue when something is modified, renamed, or deleted.
- **Ignored** (itself or inside an ignored folder) — dimmed name and icon.
- **Everything is white on the selected row.**
- **Git Status Marks**: to the right of the size, a file letter (`M`, `A`, `?`, `R`, `D`, `U`) in its own 14 pt column; for a folder with changes — a 6 pt dot. When disabled, the column is given to the name.
- Without a repository, nothing is highlighted.

How it works: `Git.status` → `Git.Status.mark(of:)`, `folderMark(of:)`, `isIgnored`; colors `FileCell.configure`/`paint`. Folder colors follow IDEA’s “directories with changed descendants”. Why `--ignored=matching`: standard `--ignored` traverses the entire `node_modules` — takes seconds.

## Show changed files only (±)

- **Enabling** keeps in the tree files that git considers changed, and folders on the path to them; all folders expand. Ignored files are not shown in this mode. A folder where only files were deleted is not shown.
- **Disabling** restores the tree as it was: the same folders are expanded as before enabling.
- **No changes** — a “No changes” label under the path line.
- **Repository disappeared** (opened a folder without git) — the mode disables itself, the button dims.
- Expanding all folders follows Expand All rules (heavy folders and line limit).
- After switching, the open file is selected again if it exists in the tree.

How it works: `toggleChangedOnly`, `FileNode.Filter.only`, `Git.Status.touches`, `expandedBefore`.

## Icons

- File icon is determined by name: `.gitignore`, `.gitattributes`, `.dockerignore`, `.npmignore`; then extension (images, archives, `csv`/`tsv`, `md`, `txt`/`log`, `lock`, `jsx`/`tsx`, C headers); then the language highlighted by Modest.
- Unknown file is a plain document; folder is a gray folder icon.
- Icons are outline style, single color per view; palette and views from IDEA. On the selected line, the icon is white (the two-color Python logo has a single-color variant for this).
- Same icons appear in tabs, folder search, and the editor placeholder note.

Implementation: `FileIcon.kind(of:)`, `FileIcon.look(for:)` with view-based cache. Difference from IDEA: custom drawings, not from its set.

## Selection, Mouse, and Keyboard

| Action | Result |
|---|---|
| Click file | File opens in preview tab; keyboard focus stays in file tree |
| Double-click file | Permanent tab; keyboard focus moves to editor |
| Click folder | Folder is selected only; editor is untouched |
| Double-click folder, Return on it, its arrow | Expand or collapse |
| ↑ / ↓ | Selection moves by lines; each file under it shows in preview tab |
| Return on file | Open in preview tab; keyboard focus moves to editor |
| ⌘↩ on folder | Open as Root |
| Typing letters | Quick search |

- A file already shown in the editor is not reopened.
- If a file fails to open, selection returns to the file in the editor.
- ← / → and others follow standard `NSOutlineView` behavior; not defined by custom code. Space outside search does nothing.
- One line is selected.

Implementation: `clicked`, `doubleClicked`, `outlineViewSelectionDidChange` → `browse` → `onBrowse` (open preview and return focus to tree), `activate(row:)` → `onOpen`, `onPin`. On preview and permanent tab — [../tabs.md](../tabs.md).

## Quick Name Search

Typing in the tree searches names among visible lines — in expanded folders, not folded ones. Like speed search in IDEA.

- **Query** — up to 24 characters; typed without ⌘, ⌃, ⌥; space is not accepted as the first character. It is shown in a frame above the tree with a magnifying glass; if nothing is found, the query is red (same `NSColor.notFound` as in the search bar).
- **Match**: query as a substring anywhere in the name, case- and diacritic-insensitive; otherwise letter-by-letter from word starts — `ctm` finds `CopyTradingModule`, `ab-c` — `ab-config`. For a collapsed line, its full path is searched.
- **Found parts** — black on yellow, same on the selected line and in dark theme.
- **Selection** stays on its line if it matches, otherwise moves to the next matching line, and from the end to the first.
- **↑ / ↓** — to the previous and next found line, without wrapping; files are not opened.
- **Only one line remains** and it is a file — it is displayed as with arrow keys.
- **Return** (and Numpad Enter) — finish search and open the line: file in preview tab, folder expand or collapse.
- **Delete** erases the last character; if the last one is erased, search is finished.
- **Search is finished** by Esc, click in the tree, and keyboard leaving the tree.
- Expanding or collapsing a folder during search recalculates matches, selection does not move.

How it works: `speedSearch`, `typeSearch`, `searchChanged`, `searchStep`, `searchOpen`, `endSearch`, `FileTreeController.match`, `SearchPopup`. Why Esc catches its own event monitor: in the active window it did not reach the tree.

## File and folder context menu

| Where | Items |
|---|---|
| Folder | Open as Root (⌘↩), Expand All, Collapse All, Rename…, Copy Path, Copy Relative Path, Reveal in Finder, Move to Trash… |
| File | Rename…, Copy Path, Copy Relative Path, Reveal in Finder, Move to Trash… |
| Empty space below lines | Expand All, Collapse All — for the entire tree |

- **Expand All** expands the folder and everything in it. Does not expand `node_modules`, `build`, `target`, `DerivedData`, `Pods`, `.gradle`, `.venv`, `venv`, `.build`, `dist`, `Vendor` and stops at approximately 3000 lines.
- **Collapse All** on a folder closes it with all contents and selects it.
- **Rename…** — the line name becomes a field, the name without extension is selected. Return renames, Esc cancels. Empty, previous, `.`, `..` — nothing happens; occupied name or no permissions — beep, name remains previous. Only what macOS accepts in a name is entered: without `/`, `:` and control characters, no longer than 255 UTF-8 bytes; the rest is not inserted, with a beep. For a collapsed line, the last folder in the chain is renamed. Open tabs with this file or files from this folder follow the new name along with unsaved text.
- **Copy Path** — absolute path; **Copy Relative Path** — from the tree root: `Sources/main.swift`.
- **Reveal in Finder** shows the file or folder in Finder.
- **Move to Trash…** asks “Move “name” to the Trash?” (Move to Trash / Cancel). For a folder, it adds that it goes with all contents; for an open file — that unsaved changes will be lost. After confirmation, tabs with this file or files from the folder are closed; the last tab remains empty and nameless. If failed — beep.

How it works: `menuNeedsUpdate` (item tags: 1 — folders only, 2 — folders and empty space), `expandAll(in:)`, `collapseAll(in:)`, `rename`/`move(_:toName:)`, `FileNameFormatter`, `trash`/ `moveToTrash`; `AppDelegate.renamed`, `deleted`. Deletion question — `Popup.Question` below the line.

Missing features: creating files and folders, duplicating, moving, mouse drag-and-drop (into and out of the tree), multi-line selection.

## Scopes (☆⌄)

A saved scope is a bookmark for a folder. Select a scope to make that folder the root of the file tree.

- Right-click the folder name above the tree and choose **Add to Scopes** or **Remove from Scopes**.
- When the sidebar is visible and at least one scope is saved, the toolbar shows the ☆⌄ button.
- The menu lists folders in the order you added them. Each entry shows its full path, with `~` for the home folder. A checkmark identifies the open folder. Selecting it leaves the current view in place.
- Opening the menu does not read the disk. Modest detects a missing folder when you select it. The exact message is unverified.
- Modest saves the list in the `scopes` field of `state.json` and restores it on the next launch.

Implementation: `State.toggleScope`, `AppDelegate.toggleScope`, `refreshScopes`, `fillScopes`, `openScope`; `FindToolbar.scopesMenu`, `hasScopes`. Why the menu is always populated: it cannot open empty from the toolbar button, nor populate itself upon opening. The line has no label of its own: the button indicates scopes.

## File Tree and Open File

- **The open file is selected in the tree**, folders on the path are expanded, and the line scrolls into view: when opening a file, switching tabs, opening a folder, or toggling ± and Compact Folders.
- If a folder on the path has not been read yet, it is read, and the path continues once the list arrives.
- If the file is not from a folder, the tree selection is cleared.
- **The tree does not return to the file when updating from disk**: selection, expanded folders, and scroll position remain unchanged.

Implementation: `FileTreeController.select(_:)`; called by `AppDelegate.open`, `show`, `refuse`. Why it does not return: the build process rewrites files every few seconds, while the user may be viewing another part of a large tree.

## Disk Changes

- **Monitors** the open folder and, if the open file is outside it, its folder (FSEvents, file events, 0.15 s delay).
- **The tree updates** 0.3 s after the last event, if anything other than `.git` is affected; git status is re-read after any event.
- **Also updates**: when Modest becomes active again, after saving and autosaving, after renaming and deleting, and when filters change.
- **Only already read folders are re-read**; lines are reloaded only in folders where the content or order changed. If nothing changed, only visible lines are redrawn (sizes, dates, colors).

How it works: `Watcher` → `AppDelegate.diskChanged` → `folderChanged` → `FileTreeController.refresh` → `FileNode.refresh`. Why not reload everything: AppKit does not release the disclosure button of a reloaded row, and building in an open folder triggers updates every third second — thousands of buttons, hundreds of megabytes in half a day.

`ProjectCache` is not part of the tree: it is a 5-second folder index cache for folder search and Go to Declaration (see window.md).

## Sidebar width and visibility

- **Show or hide**: button on the left in the toolbar, View → Project Files, ⌘1. The command is unavailable without an open folder.
- **Width**: from 230 to 480 pt. Default is 310 pt; the remembered value is restored, but not less than 310.
- Width is saved (`sidebarWidth` in defaults) on switching, moving the window, and ending its resize.
- The «…» and ☆ buttons appear 0.3 s after expanding the sidebar and disappear immediately when collapsing.

How it works: `Limits.minimumSidebarWidth`, `initialSidebarWidth`, `toggleProjectFiles`, `saveFrame`, `sidebarWatch`. Why 230: buttons above the sidebar overlap, then «…» silently disappears. Why the delay: a button shown immediately lands on the toggle and slides out from under it. Difference from IDEA: ⌘1 there opens the Project panel, here it opens the sidebar.

## Between launches

- Remembered: last folder, recent folders, scopes, sidebar width, «…» menu settings.
- **Expanded folders are not remembered**: after launch and after changing the root, only the path to the open file is expanded.
- ± mode is disabled after launch.

How it works: `State` (`state.json`), `UserDefaults`. Debug launch does not touch the real `state.json` until `MODEST_STATE` is set.

## Verification

- Dump (`MODEST_DUMP`): `@tree` — visible lines with indentation, `/` for folders, size, `[M]` / `[•A]` — label, `<` — selected, `{}` — found by search; `@treehead` — path, `back: <folder>`, `dimmed: up changes`; `@folder`; `@scopes` — right-click item, `(button hidden)`, menu; `@cutshort` — truncated names; `@sidebar collapsed`.
- Steps: `tree:<path>` — click on a line (after which `wait:` — folder is read in the background); `treedo:down|up|click|doubleclick|focus|expand|collapse|refresh|changed|commandreturn|rootbutton`; `treedo:root:<path>`, `treedo:rename:<path>=<name>`, `treedo:trash:<path>` (without field and question), `treedo:menu:<path>` (menu items — in stderr).
- Search: `treedo:search:<text>`, `searchnext`, `searchprev`, `searchopen`, `searchend`; Esc — `press:escape`. `type:` is not suitable for it.
- Above the tree: `folderup`, `folderback`, `press:a` (disables ↩), `scope`, `scopepick:N`, `sidebarwidth:N`.
- Settings — via arguments (`-treeGitMarks YES`, `-treeDetail date`, `-sidebarWidth 310`), not steps.
- Tree lines snapshot — `MODEST_SIDEBAR=<png>`; all icons — `MODEST_ICONS=<file>`; reading folders in stderr — `MODEST_TRACE=tree`.
- Model covered by `Tests/DirectoryTests.swift`: chains, filters, sorting, links, updates.
- Hooks trigger actions, not clicks: click and double-click, right-click, rename field, and delete question are not tested with a real mouse.
