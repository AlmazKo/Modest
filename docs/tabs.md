# Tabs

Modest follows the tab behavior of IntelliJ IDEA, with the differences listed below.

## Tab bar

Each open file has a tab, even when it is the only file. Each tab has its own editor, undo history, caret, and folded blocks. File → New creates a tab. Opening a file can reuse an empty untitled tab.

When tabs overflow, the strip scrolls horizontally. Text, icons and hover highlights stay inside the rounded ends, even when only part of a tab is visible.

A [CSV or TSV table](spec/views.md) keeps its format, header setting, sort, hidden columns, custom widths, selection and scroll position on a tab switch. Reusing the preview tab for another file clears these settings.

Opening a symbolic link and its target reuses the same tab while both paths still identify the loaded file. The first path supplies the tab name. Edits, undo history and the caret stay in that tab. Hard links have separate tabs because an atomic replacement can change one directory entry independently.

## Preview tab

An *italic* tab name marks a preview. Use it to browse the file tree without opening a new tab for each file.

- Click a file once or use the arrow keys in the tree to preview it.
- Each window has one document preview tab. The next preview replaces the previous one.
- The file gets a permanent tab and its name switches to regular text when you:
  - Double-click the file in the tree or double-click the tab.
  - Edit the file.
  - Open it with File → Open, Go to Declaration, a Markdown link, or Finder.
- Clicking a file that already has a permanent tab selects that tab.

IDEA has a setting for preview tabs. Modest always uses them.

## Commit review tabs

[Commit Review](spec/window.md#git-read-only) adds read-only diff tabs to the right of the open documents. Each file has one diff tab. It shows the file name and short commit hash, or the first and last contributing hashes for a combined diff. Hover to see the path and full hashes.

- Click a file in the review tree or move with the arrows to reuse the italic diff preview. This leaves the document preview intact.
- Double-click a tree file or its tab to keep the diff open while browsing other files. Returning to a kept diff restores its reading position.
- Select an ordinary tab to resume editing while the sidebar keeps showing the chosen commits. The tab shortcuts work across both sets of tabs. Find searches the visible document or diff.
- Closing a document tab while viewing a diff keeps the diff selected. **Close Other Tabs** on an image diff keeps its comparison mode and zoom even when it closes the last document.
- ⌘W closes the active tab. Closing the last diff ends review. The sidebar × ends review in one step and leaves all document tabs open.
- Choosing another review or stepping to a different commit in a single-commit review replaces the diff tabs. Stepping within a multi-commit selection keeps pinned diff tabs. They last only for this review and stay out of the saved session.

## Files outside the open folder

Opening a file from Finder, the terminal, or File → Open (⌘O) can take you outside the current folder. The file opens in a new tab next to the active tab and takes focus. A dim ↗ appears to the right of its name. Move the pointer over it to see the close button.

Use this tab to check another file and return to where you were working.

- Closing the tab (⌘W) returns to the tab you opened it from, with the same text, caret, and scroll position. If you open several outside files in a row, you return through them in reverse order.
- If the folder had no selected file, the window stays open and shows “Select a file”.
- An outside file always gets a permanent tab.
- With no folder open, the usual file-opening rules apply.

## Tab appearance

- All tabs share a gray rounded bar. A lighter background marks the selected tab. Its label uses the same font weight as the others.
- The file type icon matches the one in the tree. To hide it, turn off **Icons in Tabs** in Settings.
- To hide file extensions, turn off **Extensions in Tabs** in Settings. For example, `main.swift` becomes `main`. Names such as `.gitignore` stay intact.
- An orange dot before the icon marks changes that require a manual save. It appears when autosave is off or the file has no location on disk. As in IDEA, autosaved files have no dot.
- The selected tab and the tab under the pointer show a close button to the right of the file name.
- If two tabs have the same file name, the label includes the folder, for example `index.ts — lib`.
- Tabs keep their width when the bar fills up. Scroll the bar with the mouse wheel or a trackpad. Each tab is at most 240 pt wide. Long names are shortened in the middle.
- Each tab has its own tooltip with the full path and file name. Moving between tabs updates the tooltip.
- The Git branch appears below the folder path in the sidebar. When a file is open on its own, the branch appears to the right of the tabs.

## Opening and switching tabs

| Action | How |
|---|---|
| Preview a file | Click the file or use the arrow keys in the tree |
| Open a permanent tab | Double-click in the tree or use File → Open (⌘O) |
| Next / previous tab | ⇧⌘] / ⇧⌘[, ⌃→ / ⌃←, or ⌃Tab / ⌃⇧Tab |
| Select a tab by number or select the last tab | Window → Select Tab. No default shortcuts |
| Go back / forward | ⌘[ / ⌘], ⌥⌘← / ⌥⌘→, or the side buttons on the mouse |
| Keep a preview tab | Double-click the tab |

Each window keeps up to 100 locations in its Back/Forward history. It stores a path for a file and a document ID for an untitled tab, so closing a tab can release its editor immediately. A second jump from the same line updates the column. History skips deleted files. If you cancel opening a file, its location stays in the history.

Select Tab #1…#9 and Select the Last Tab come from IDEA. Both editors leave these shortcuts unassigned by default. In IDEA, ⌘1…⌘9 open tool windows. In Modest, assign your own shortcuts under Settings → Keymap → Tabs.

In IDEA, ⌃Tab opens the recent file switcher. In Modest, it cycles through tabs.

## Memory used by background tabs

When a tab moves to the background, it releases its render buffers. For files with a line index, it clears the decoded-line cache immediately. For other files, it waits two seconds in case you switch back. It releases the parse tree and the Git copy along with the caches. The text, edits, undo history, selection, folded blocks, and scroll position stay in memory.

## Closing tabs

| Action | How |
|---|---|
| Close a tab | Click the close button, press ⌘W, middle-click the tab, or choose Close from its menu |
| Close other tabs | Close Other Tabs |
| Close all tabs | Close All Tabs |
| Close tabs on one side | Close Tabs to the Left / to the Right |

Right-click a tab to open its menu. The menu also includes Rename File…, Copy Path, and Reveal in Finder.

## Renaming files

Choose **Rename File…** in the tab menu or Rename in the tree. The tab widens to fit a text field. The name is selected up to the extension. Press Return to rename the file or Esc to keep the original name. An empty name also keeps the original. The file stays in the same folder. The open tab, unsaved text, encoding, and selection in the tree follow the rename. If the name is taken, Modest beeps and keeps the original name. The tab and tree use the same filename rules as Finder. Both reject `/`, `:`, control characters, and input that would exceed 255 UTF-8 bytes. Rejected input sounds a beep.

- Closing a tab with unsaved text asks for confirmation. Cancel also stops a group close.
- A closed tab releases its text, undo history, and parse tree immediately, even if AppKit still holds its view.
- Closing the last tab with ⌘W, its close button, or Close All Tabs leaves the window open. With a folder open, it shows “Select a file”. Otherwise, it shows recent files and folders, Open, and New File. Press ⌘W again in the empty window to close it.

## When no file is open

Starting without a file, opening a folder without selecting a file, or closing every tab leaves the editor area empty with a message. To create a document, choose File → New (⌘N).

## Between launches

Modest restores open tabs in their previous order, including each file’s caret and scroll position. It reads a file from disk the first time its tab becomes visible. This keeps startup time nearly independent of the number of tabs.

## Unsupported tab actions

- Dragging tabs to change their order.
- Pinning tabs.
- Splitting the window into multiple editors.
- Opening a recent file switcher.

## External changes

The active tab follows a same-volume move of a single-link regular file when its old path disappears and the file reference still identifies the same inode. A replacement at the original path is handled as a new version. Background tabs check the disk when selected. A dirty tab keeps its dot when its file disappears, becomes read-only or has conflicting changes. See [File and buffer regression audit](file-conflicts.md) for merge rules.
