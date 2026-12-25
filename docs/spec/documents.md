# Documents and files

This chapter describes how Modest opens, reads, saves, and restores files. See [tabs](../tabs.md) for tab behavior and [file conflicts](../file-conflicts.md) for changes made by another editor.

Related chapters cover [editing](editor.md), [rendering](rendering.md), [syntax highlighting](syntax.md), the [file tree](tree.md), [file views](views.md), and [window controls](window.md).

## Document (`Doc`)

Each open file has one `Doc` and one tab. The window stores its documents in `AppDelegate.docs` and displays `docs[current]`.

- `Doc` owns its `EditorView` (text, undo, carets, folded blocks, scrolling) and stores file details: `url`, `onDisk` (version fingerprint on disk), `encoding`, `committed` (file in HEAD), `loading`, `refused`.
- Flags: `preview` (preview tab), `unread` (tab from previous session, not yet read from disk), `created` (created via File → New), `missing` (file does not exist on disk), `declined` (disk version the user refused to accept), `cameFrom` (tab from which a file not from the folder was opened), `checking` (reading of changed file in progress).
- **Empty slot (`vacant`)** — no document at all: not `created`, no `url`, `refused`, `loading`, text is empty and unchanged. The only such `Doc` is not shown as a tab; in place of the editor — welcome screen or “Select a file”.
- Tab name is `title`: file name (`refused ?? url`), for unnamed — “Untitled”.
- `Doc.discard()` on tab close immediately discards text, undo and `committed` and cancels reading of large file (`loadRequest += 1`).

How it works: `Doc`, `Stamp` — `Document.swift`; `editor`, `url`, `onDisk`, `declined`, `committed`, `refused`, `loading` in `AppDelegate` — computed over current tab. Why: in async completion current tab may already be different, so there they capture `Doc`, not these properties.

### Version fingerprint (`Stamp`)

- `Stamp(url)` follows the link and uses the same fields as `fstat` on an open regular file. It records the device, inode, size, hard link count and nanosecond modification and status change times.
- A replacement changes the inode. An in-place write that restores the length and modification time normally changes the status change time. Metadata changes can therefore trigger a reread.
- Writing `onDisk` recalculates: `missing = false`; `editor.tracksDisk` (file less than 8 MB — can merge changes); `editor.fileReadOnly` (no write permission, `access(W_OK)`); file reference for tracking moves — only for file with one hard link, opened not via symlink.

## Opening a file

All paths lead to `AppDelegate.open(_:preview:)`.

| Source | Trigger | Tab |
|---|---|---|
| Finder, `open -a Modest file` | `application(_:open:)` → `open` | permanent |
| File → Open… (⌘O) | `NSOpenPanel` (single file or folder) → `open` | permanent |
| File → Open Recent | `openRecent` → `open` | permanent |
| Welcome screen: list line | `WelcomeView` → `open` | permanent |
| File tree: click, arrows | `onOpen` / `onBrowse` → `open(preview: true)` | preview |
| File tree: double-click | `onPin` → `open` | permanent |
| Go to Declaration, pick from list | `follow` → `open`, then `goTo` | permanent |
| Markdown page link | `Page.onOpen` → `open` | permanent |
| Go to File, Find in Files | `ProjectSearch.onOpen` → `open`, then `reveal` | permanent |
| Back / Forward | `travel` → `open` | permanent |
| Scope menu | `openScope` → `open` (folder) | — |
| Command line | `Boot` reads file into window; see “Run” | permanent |

- When Finder sends a list of files, Modest opens the first one (`urls.first`).
- `open` returns `true` in all branches, including when the file is not shown (notification instead). Callers that care about the result check `url == to` after the call.

### What `open(_:)` does

1. Path is normalized (`standardizedFileURL`). Folder goes to `openFolder` — file tree in sidebar; open tabs remain.
2. **File already in a tab** (`openTab(for:)`) — that tab comes to front; the “serious” open state stops being a preview. If it is the current tab — notification is cleared or disk is synced (`checkDisk`). Match is found by path, and for a file with a single hard link — also by fingerprint: symlink and its target share one tab. Hard links — separate tabs.
3. Recognized binary 3D models bypass the text buffer and open in the [model viewer](views.md#3d-models). Other files are read entirely (`DocumentFile.read`). Read error or “not text” — notification in current tab (see “Notifications”), no new tab is created.
4. Tab is selected:
   - empty unnamed tab (no `url`, text is empty and clean) takes any file;
   - preview from file tree takes the preview tab, wherever it is, if it is not edited;
   - otherwise a new `Doc` is inserted immediately after the current one.
5. A file outside the open folder (`isOutside`) cannot be a preview; its new tab remembers `cameFrom` — the current tab.
6. Previous location goes to Back/Forward history (`history.note(here)`, except for empty tab case) and state (`remember()`).
7. `read(_:_:)` puts text into editor: `url`, `onDisk`, `encoding`, language by name and content, `readOnly` on imprecise read; caret and scroll return to where the file was left last time (`comeBack`).
8. File goes to the start of recent list (`State.note(file:)`), system recent documents list, is highlighted in file tree; focus — editor; git is asked only for HEAD of this file.

### File outside open folder

- A file is outside the open folder if its path, after resolving symbolic links, falls outside the resolved folder path. This check applies only when a folder is open.
- Such a file does not become `lastFile`: on the next launch, the folder's file will return first.
- Closing the current tab with `cameFrom` shows that tab if it is still open; otherwise, it shows the neighbor.
- Tab view (↗) and the rest — [tabs.md](../tabs.md#files-outside-the-open-folder).

### Launch

- **Command-line argument** — the first argument without a leading `-`, excluding setting values: what follows `-key` is its value (`Modest -statusBar YES` opens nothing; `Boot.argument`). The file is read and parsed in the background while AppKit starts (`Boot.fileWork`), and is shown in the first frame. The folder opens in the sidebar after launch. A file that `Boot` did not take (not text, not readable) goes to `open` after launch — it will say why.
- With an argument, the previous session is not restored: neither tabs nor folder.
- **Without an argument**, the previous session is restored — see "State between launches".
- If Finder passed a file before the folder restoration took its turn, the folder does not open (`openedByRequest`).

Why: the window and the first frame are the main launch budget; file reading runs in parallel with Metal and atlas initialization.

### New Untitled File

- File → New (⌘N) and the New File button on the welcome screen create `Doc` with `created = true`. It occupies the empty space if available; otherwise, it becomes a tab after the current one.
- Nothing else creates a document: launching without a file and closing all tabs leave an empty space.
- The untitled document is not auto-saved, does not enter the session, and is identified in Back/Forward history by `Doc.id`.
- The first Save opens `NSSavePanel`; the default name is `untitled.json`. After saving, the language is determined again by the new name.

## Reading and Loading

- `DocumentFile.snapshot` opens a regular file once and copies up to 1 MiB per read into owned storage. Files from 8 MiB use anonymous pages. The reader checks the descriptor before and after the copy and checks the path before returning the bytes and their version together. Truncation or replacement cannot invalidate the buffer. A detected change fails the read.
- **Up to 1 MB inclusive** (`stagedSize = 1 << 20`) the file is decoded and displayed synchronously, entirely.
- **More than 1 MB** — in two steps: immediately the first megabyte, truncated at the last newline (`start(of:)`), then the entire file is decoded in the background (`loadRest`) and replaces the text (`finishLoading`); the caret and scroll position remain where they were moved. If nothing was touched, the previous position is restored.
- UTF-16 and UTF-32 are loaded entirely at any size: a megabyte truncated at a newline byte would split a character.
- The entire file encoding is re-detected; the initial encoding is used as a hint (`prefer`).
- A closed or reused tab discards background results by request number. Renaming a file in the tree carries its pending load to the new path. Saving stays disabled until loading finishes.

While `loading != nil`:

- text can be read and scrolled, editing triggers a beep (`isLoading`);
- Save and Save As are unavailable (menu items are disabled, `save()` beeps), autosave skips the file;
- Reopen with Encoding and Convert to Encoding are disabled;
- disk sync (`checkDisk`) is paused, comparison with HEAD waits for the full file;
- the table, Markdown and HTML page views are unavailable;
- "loading…" is shown to the right of the tabs.

### Very Large Files

- During background reading, the buffer is built as a **line index** over bytes (`shouldIndex`), not an array of lines: for "light" languages — any file readable in two passes; from 8 MB — plain text and JSON; from 32 MB (`plainSize`) — any language.
- Markdown and code without a known extension from 32 MB open as plain text; JSON from 640 MB (`jsonSize`), `.jsonl` and `.ndjson` — in light mode. See [syntax.md](syntax.md).
- The indexed buffer has no comparison with HEAD (change markers are not counted) and no base for merging external changes; a tab that moves to the background releases caches immediately, without a two-second delay.
- Saving is streaming, without a second copy of text in memory — see "Saving".
- There is no upper size limit in the code.

How it works: `DocumentFile` (`TextBuffer.swift`, `DocumentLoading.swift`), `AppDelegate.read`, `loadRest`, `EditorView.load` / `finishLoading`.

## Encodings

The tab stores the encoding in which the file was read (`Doc.encoding`: character set and BOM presence), and saves in the same encoding. The file is not rewritten to another encoding unless requested.

### How Modest detects text files

`FileEncoding.isText`: a file is considered text if it has a BOM, resembles UTF-16 without BOM, or has no null bytes in the first 8192 bytes. Otherwise — not text, a notification replaces the editor.

### Detection Order (`TextBuffer.decode`)

1. **User-selected** (`forced`, Reopen with Encoding) — no guessing.
2. **BOM**: UTF-32 LE/BE (checked before UTF-16 — they start the same), UTF-8, UTF-16 LE/BE.
3. **UTF-16 without BOM** by null bytes: in the first 4096 bytes, nulls occupy more than 40% of positions of one parity and less than 5% of the other (odd — LE, even — BE). Minimum 4 bytes required.
4. A null byte in the first 8192 bytes — not text (`nil`).
5. **UTF-8**, if every sequence is valid.
6. **Previous tab encoding** (`prefer`, not UTF-8), if bytes fit exactly — when re-reading and syncing with disk.
7. **"Mostly UTF-8"** (`mostlyUTF8`): valid multibyte sequences are at least four times more numerous than broken ones — the file remains UTF-8, broken bytes are visible as `�`, reading is inexact.
8. **Single-byte guess** (`guess`): if more than half of the bytes ≥ 0x80 are consecutive — it is Cyrillic, and the set is chosen into whose lowercase range more bytes fall: KOI8-R (0xC0–0xDF), CP866 (0xA0–0xAF, 0xE0–0xEF), otherwise windows-1251 (≥ 0xE0). Isolated high bytes among ASCII — windows-1252.

Why step 7 before 8: a log truncated in the middle of a character is better shown as UTF-8 read-only than read with a single-byte encoding and corrupting every second character.

### Exact and inexact reading

- `DecodedText.exact` — when written back, the text yields the same bytes (except for line endings, see below).
- For non-UTF-8 this is checked directly: the text is encoded back and compared with the bytes.
- Bytes that the selected encoding cannot read at all are displayed as one character per byte.
- **Inexact reading — `editor.readOnly`** (`inexact`): reading and searching are possible, editing is not (signal); Save — signal, autosave is silent, Convert to Encoding is disabled. Why: nothing should write a corrupted version.
- In the tab bar (or in the status bar, if enabled) — orange "read-only: not valid <encoding>".
- Exit — File → Reopen with Encoding with the correct encoding.

### BOM and line endings

- BOM is not part of the text; its presence is remembered by `encoding.bom`, on save it is written back. In names — " BOM" after the title (`UTF-8 BOM`).
- Lines are split by `\n`; `\r` before it is discarded. A single `\r` is not considered a line ending.
- The file's line ending style is determined by the **first** newline (`buffer.crlf`). On save, all endings are written in this style: a file with mixed endings is normalized. For an indexed buffer, unedited byte chunks are kept as is, as long as their endings match the file's style.
- The last newline is an empty last line of the buffer: it is saved as is, not added automatically.
- New document — `\n`, UTF-8 without BOM.

### Reopen with Encoding and Convert to Encoding

Both lists are in the File menu and by clicking the encoding in the status bar; composition (`FileEncoding.offered`, 25 lines) and names (`UTF-8`, `windows-1251`, `UTF-16LE`) are as in IDEA.

- **Reopen with Encoding** re-reads the file from disk in the selected encoding. The list excludes BOM variants: the marker is detected automatically. Unsaved changes trigger a prompt “Reopen <file> in <encoding>? (Reopen / Cancel); changes and undo history are lost. Requires a file on disk; unavailable during notifications and loading.
- **Convert to Encoding** changes the tab's encoding and **immediately saves** the file in it, like Convert in IDEA. If any character cannot be represented in the target encoding, a message “<encoding> can't hold some characters in <file>” appears; the file remains in the original encoding, and no conversion occurs with data loss. If saving fails or is cancelled, the encoding reverts to the previous one. For an untitled document, only the future file's encoding changes. Unavailable for read-only tabs.
- The encoding selected via Reopen is not remembered between launches (it is not stored in `State`).

How it works: `FileEncoding`, `DecodedText`, `TextBuffer.decode`, `TextBuffer.data(as:)` — `Encoding.swift`; `reopenEncoding`, `convertEncoding`, `fillEncodings` — `main.swift`. Rule for code: read bytes via `TextBuffer.decode` / `DocumentFile.first`, write via `data(as:)` or `DocumentFile.save` — `TextBuffer(data:)` and `data()` know only UTF-8.

## Saving

File → Save (⌘S), File → Save As… (⇧⌘S); both are disabled during notifications, loading, and on empty content.

Order in `save(as:)`:

1. If the file is still loading, Modest beeps and skips the write.
2. Inaccurate reading — signal. File without write permission — signal, except for Save As under a different name.
3. No path — `NSSavePanel`.
4. Text does not fit the tab's encoding (`TextLines.fits`) — prompt “Save in UTF-8” / Cancel; agreement changes the tab's encoding to UTF-8 and saves.
5. Verification against disk immediately before writing (observer may not have reported yet). If saving to the same path and the file is missing, its fingerprint does not match `onDisk`, or it has more than one hard link — prompt (`confirmReplacement`):
   - file missing: “<file> is no longer available on disk.” — Cancel / **Recreate**;
   - file different: “<file> has changed on disk.” — Cancel / **Overwrite** (tip: to keep both versions — Save As);
   - multiple hard links: added note that saving will replace this directory entry, while other links retain old content. If the tab, path, buffer, or text changed during the prompt, saving is cancelled.
6. Writing (`DocumentFile.save`), then: `url`, new `onDisk`, `declined = nil`, `markSaved()`, language by new name, recent list, update tree and git.
7. Write error — popup under the tab with its text and OK; document remains unsaved.

### How the file is written

- **Always via a new file and atomic replacement**; the file is not rewritten in place. Text is streamed and encoded into a temporary file `content` in the replacement directory on the same volume (`itemReplacementDirectory`), created with `O_EXCL`.
- **Replace existing** (`Stamp.replace`): the source file is opened with a non-blocking exclusive lock (`O_EXLOCK | O_NONBLOCK`) — two Modest instances will not replace the file simultaneously, and the main thread does not wait for the lock; under the lock, it checks again that the target is writable and its fingerprint is unchanged (otherwise `ESTALE`), then `FileManager.replaceItemAt`. File permissions are preserved (verified by test: 0700 remains 0700).
- **Symlink**: the file it points to is replaced (`resolvingSymlinksInPath`), the link itself remains. Why: replacing the link would detach the tab from the file it was reading.
- **Hard links**: replacement detaches this name from others — hence the prompt before explicit save and the refusal of autosave.
- **New file does not yet exist** (Save As, Recreate): `renamex_np(RENAME_EXCL)` — a file that appears at this moment, and a broken symlink are not overwritten; saving ends with an error.
- Replacement checks write permission and compares both the locked descriptor and the current destination with the expected version. After publication the path must identify the staged inode and its byte count before the document can be marked saved. An unrelated writer that ignores locks can still race the final replacement.
- Streaming write (`TextLines.encodedParts` / `stage`): BOM, then text in chunks of 32,768 UTF-16 units (surrogate pairs are not split); small chunks are accumulated up to 64 KB, large chunks go directly to the kernel. Indexed UTF-8 returns unmodified ranges of source bytes without re-encoding. A character not present in the encoding is an error before replacement: the source file is untouched.

How it works: `StreamingSave.swift` (`stage`, `publish`, `save`), `Stamp.replace` / `destination`, `AppDelegate.save`. Tests: `StreamingSaveTests`, `AutosaveTests`.

### Reload from Disk

File → Reload from Disk (⌥⌘Y) asks for confirmation when there are unsaved changes. A successful reload replaces the text and resets undo. If Reload or Reopen with Encoding cannot read or decode the file, the editor shows an error and preserves the buffer, undo history and unsaved state.

## Autosave

Setting in Settings → Editor → **Autosave**, enabled by default. Writes to the file itself via the same atomic path; no drafts or backup copies.

When it triggers:

- **15 seconds without edits** — one timer per window; each edit delays it rather than starting a new one;
- **Modest ceases to be the active application** (`applicationDidResignActive`);
- **before closing a tab, window, or exiting** — synchronously (`saveIfUnchanged`), and no unsaved prompt is shown;
- rescheduled after syncing with disk: file moved, became writable, external changes merged.

All dirty tabs in the window are saved, not just the current one; one by one, so that only one encoded document is in memory. A request that arrives during saving is executed once after the save completes.

What auto-save does not do (the file remains dirty, with an orange dot):

- unnamed document (no path);
- file is still loading;
- read-only tab — inaccurate read or no write permission;
- file with multiple hard links;
- file on disk is not the one read (modified, replaced, deleted): external edits are not overwritten, deleted file is not resurrected;
- text does not fit the file encoding — silently, without a question; an explicit Save will ask.

The editor records a SHA-256 digest of the bytes it loaded or wrote. Before replacing the same document, it compares the contents on disk with that digest. The background autosave worker verifies the source in chunks before staging. A mismatch prevents silent replacement. Explicit Save asks before overwriting.

Background write in two steps: the worker thread writes only its temporary file (`SaveRequest.prepare`), the main thread publishes it (`Doc.commit`), and only if the path, encoding, fingerprint, buffer, edit count, and line ending style have not changed since the snapshot. If a character was typed or an edit was undone while the file was being prepared, the draft is discarded.

In debug runs (`MODEST_DUMP`, `MODEST_SNAPSHOT`, `MODEST_TRACE`, `MODEST_HOLD`), auto-save is disabled; `MODEST_AUTOSAVE=<seconds>` enables it and sets the pause.

Like in IDEA: the unsaved dot is not shown during auto-save — otherwise it would blink while typing.

How it works: `Autosave`, `SaveRequest`, `Doc.saveRequest` / `commit` / `saveIfUnchanged` — `Autosave.swift`; `AppDelegate.autosaveAll`, `idleSave`.

## Unsaved Changes

- **Dirty** — the undo stack depth is not equal to the depth at the time of saving (`isDirty`). Undoing edits back to the saved text makes the document clean again. After merging with external changes, the document is dirty until saved.
- **Orange dot in the tab** (`unsaved`) — dirty and auto-save will not write it: auto-save is disabled, the file does not exist on disk, the tab is read-only, the document is unnamed, the file has multiple hard links, or the user kept their version during a conflict.
- Dot in the window close button (`isDocumentEdited`) — the current tab is dirty, regardless of auto-save.

Question on close (`confirmDiscard`):

- prompted before closing a dirty tab, before closing the window, and on exit — for each dirty tab, bringing that tab to the screen;
- auto-save is attempted first; if successful, no question is asked;
- otherwise “Do you want to save the changes made to <file>?”: **Save** (for unnamed — location picker), **Cancel**, **Don't Save**;
- Cancel or failed save stops closing, including batch close and application exit.

Closing the last tab leaves the window open. ⌘W on an empty window closes it and quits the application.

## External Changes

Files on screen are modified by other programs — agent, git, build.

### When Disk is Checked

`checkDisk` watches **only the current tab**; background tabs are checked when shown.

- FSEvents event (`Watcher`, 0.15 s delay) in the open folder or in the current file's folder if it is outside the open one;
- Modest became the active application again;
- showing a tab (`show`), reopening a file already on screen;
- end of reading a large file.

The file tree and git update on the same events with a 0.3 s pause (changes inside `.git/` do not reread the tree).

### What is Checked

1. **File disappeared, but it is the same under a different name** (`Doc.movedPath`: file link points to the same inode, one hard link, not in Trash, not open in another tab) — the tab switches to the new path along with text and edits.
2. **File missing** — `missing`; text remains in the editor, nothing is asked. A dirty tab gets a dot. If the file reappears, it is a new version, and normal reconciliation proceeds.
3. **Write permission changed** — `fileReadOnly` is enabled or disabled; if writing becomes possible, autosave is scheduled.
4. **Fingerprint does not match `onDisk`** and this is not a version already discarded (`declined`) — the file is read in the background (`DiskCheck.read`), encoding is determined again with a hint from the previous one.

### What is Done with the New Version

- **Tab is clean** — disk text is accepted immediately, without a prompt: as one undoable edit for lines that differ; caret and scroll stay on their text, incoming lines are marked as changed. Encoding and line endings are taken from disk; inaccurate reading makes the tab “read-only”.
- **Tab is dirty, disk text matches editor text** — version is accepted, document becomes clean.
- **Tab is dirty, edits do not overlap** — three-way merge by lines (`LineDiff.merge`): base is text at the time of last read or save (`mergeBase`, snapshot at first edit). Identical replacements from both sides are considered agreement. Result is applied as one undoable edit, disk version becomes the new base, document remains dirty and goes to autosave.
- **Conflict** — overlapping edits, different insertions at the same location, inaccurate read, no base, result does not fit the new disk encoding. Merging is possible only for a file smaller than 8 MB with a non-indexed base shorter than 300,000 lines. Question sheet on window: “<file> has changed on disk.” — **Reload** / **Keep Mine**.
  - Reload takes the disk version; your edits remain in Undo.
  - Keep Mine remembers the version as rejected: it will not be asked about again, the tab holds the point, auto-save does not overwrite it; explicit Save will ask Overwrite.
- While reading was in progress, something changed (typing, Undo, second external rewrite, path or encoding change) — the result is considered outdated and comparison is repeated (`DiskCheck.current`).

Merge rules and parsed cases are in [file-conflicts.md](../file-conflicts.md).

How it works: `DiskCheck`, `LineDiff.merge` — `ExternalChanges.swift`; `checkDisk`, `askReload`, `watch` — `main.swift`; `EditorView.reload`. Why snapshot and values: the editor is photographed before leaving the main thread, only values cross the queue.

### Renaming and deleting from Modest

- Rename in the file tree or in the tab menu (`renamed`): all tabs with this file or with files inside the renamed folder switch to the new path with text and unsaved state; language is determined again. Occupied name or system refusal is a signal.
- Move to Trash closes clean documents under the deleted path. Edited documents stay open with their missing-file status. Removing a binary preview reveals any unrelated document underneath.

## In-place editor notifications

`RootView.notice` replaces the editor when there is nothing to show (`showNotice`).

- **File did not open** (`NoticeView`): icon, name, reason, size, and buttons **Reveal in Finder** and **Open in Default App**. Reasons: “Not a text file. Modest opens text only.”; system read error text; “This file can no longer be read.” — for a tab from the previous session that did not read on first show. The tab is named after this file; the document that was in the tab remains under the notification (`Doc.refused`, not `url`). Save, Reload from Disk, and encodings are disabled.
- **“Select a file”** (`VacantView`) — folder is open, no file selected or all tabs are closed.
- **Welcome screen** (`WelcomeView`) — no folder, no file.

Background of all three is the page color of the current theme.

## Welcome screen

Buttons **Open…** and **New File** (with keys from the current keymap) and two lists: left Folders — up to 8 last folders, right Files — up to 12 last files. Line — icon by name, name, fainter — folder it resides in (`~` instead of home); tooltip — full path; click opens.

- **No disk access on screen**: lists are taken from `State.shared` in memory, existence is not checked, URL is built with explicit `isDirectory`. A missing file will notify when opened.
- Buttons and lines are created immediately after the first frame (about 10 ms of initial controls); the first frame is only the page color.
- File → Open Recent → Clear Menu clears these lists too.
- In the File → Open Recent menu, unlike the screen, the disk is checked: up to 8 folders and up to 15 files, missing ones are skipped.

Why: startup is the main budget; the screen should not cost any disk access.

## Back / Forward History

One per window, in `AppDelegate.history`. Keys and general description are in [tabs.md](../tabs.md#opening-and-switching-tabs).

- Location is the file path (for unnamed — `Doc.id`) and caret position. Editors and buffers are not kept in history: a closed tab is freed immediately.
- Records (`note`): tab switch (`show`), file open (`open`), editor jumps (`onJump`: `goTo` with `record: true` — Go to Line, Go to Declaration in the same file), transition from folder search to an already open file.
- A record on the same line of the same file replaces the previous one (column is updated), rather than being added.
- Capacity is 100 locations; the oldest is evicted. A new record erases the 'forward' branch.
- Transition (`travel`): locations equal to the current one are skipped; a file missing on disk and a closed unnamed tab are discarded and the next one is taken; a failed open leaves the location in history. While transitioning, records from tab opening are ignored.
- A new way to change the file bypassing `open` / `show` must call `note(here)` itself.
- After renaming a file, history is not rewritten: locations with the old path will drop out as missing.

How it works: `NavigationHistory` (`note`, `travel`, `Place`, `Visit`), `AppDelegate.travel`. Tests: `NavigationHistoryTests`.

## State Between Launches

`State` is JSON in `~/Library/Application Support/Modest/state.json`.

What is stored:

| Field | What |
|---|---|
| `files` | up to 50 last files, fresh first; each has caret line and column and first line on screen |
| `folders` | up to 15 last folders |
| `lastFile` | file that was on screen (file outside folder is not written here) |
| `lastFolder` | last opened folder |
| `tabs` | paths of open tabs left to right |
| `scopes` | scopes — see [tree.md](tree.md) |

When written (`remember()`): leaving tab, opening file, saving, closing tab, renaming, app losing activity, closing window, exit. Write to disk — in background queue after 0.1 s, batch of snapshots is reduced to the last one; on exit it is written synchronously (`State.flush`).

What is restored on launch without argument:

- `lastFile` is read in the background and displayed as the first frame; caret and scroll position are taken from `files`;
- other paths from `tabs` that exist on disk become tabs `unread`: the file is read on first display, launch time depends almost not on the number of tabs;
- `lastFolder` opens in the sidebar after launch if it is still a folder.

What is not stored: text of unsaved and untitled documents, undo history, folded blocks, selection, preview flag, `cameFrom`, manually selected encoding, Back/Forward history. Recovery after crash — in the TODO list in [file-conflicts.md](../file-conflicts.md).

Caret position is remembered across sessions: a file from `files`, reopened by any means, restores to the previous line.

- **Debug launch** (`MODEST_DUMP`, `MODEST_SNAPSHOT`, `MODEST_TRACE`, `MODEST_SETTINGS`) does not read or write the real `state.json`. `MODEST_STATE=<file>` provides its state to the launch.
- Not verified by launch: if `lastFile` is empty or unreadable, but `tabs` exists, the first code tab becomes an empty document.

Structure: `State.swift` (`note(file:)`, `note(folder:)`, `save`, `flush`), `Boot.restored`, `AppDelegate.remember`, `comeBack`. List boundary test — `RetentionTests`.

## Tab Bar

Each `Doc` is a tab in the toolbar; the only empty document does not show the bar. Name is the file name, with folder appended on name collision; dot indicates unsaved changes that require a manual save; italic indicates preview; ↗ indicates a file outside the folder. To the right of tabs — branch (only for files without a folder), “loading…”, and, if the status bar is disabled, encoding if not UTF-8, or the “read-only” reason. Everything else — [tabs.md](../tabs.md).

## Verification

Hooks — `debugHooks()` in `main.swift`; general workflow with them — [testing.md](../testing.md).

- Steps `MODEST_DO`: `open:<path>`, `preview:<path>` (like a click in the tree), `tab:N`, `closetab`, `newFile`, `save`, `revert`, `reopen:<name>`, `convert:<name>` (names as in menu: `windows-1251`, `UTF-8 BOM`), `checkdisk`, `autosave` (like quitting the app), `back`, `forward`, `welcome:N`, `welcome:new`, `wait:<ms>`, `barrier` (two processes on one file).
- Dump lines (`MODEST_DUMP`): `@tabs` (`[current]`, `•` — dot, `~` — preview, `↗` — outside folder), `@title`, `@encoding <name>[ read-only]`, `@notice <file>: <reason>`, `@vacant`, `@welcome folders: … | files: …`, `@status`, `@menu File > …`.
- Empty screen — with `MODEST_STATE=<copy of state.json without lastFile/lastFolder>`.
- Autosave in debug launch — only with `MODEST_AUTOSAVE=<seconds>`.
- Under `MODEST_DUMP` prompts are not shown and count as refusal: conflict remains unresolved, replacement of changed file and saving with incompatible encoding are not performed, Reopen on a dirty tab does nothing.
- After `open:` of a large file, set `wait:` — background reading continues.
- Unit tests: `EncodingTests`, `StreamingSaveTests`, `AutosaveTests`, `ExternalChangesTests`, `NavigationHistoryTests`, `RetentionTests`, `CoreTests` (1 MB and index boundary); scenarios with two processes — `scripts/test-integration.py`.
- Questions in the test run are not displayed: each takes the next answer from `MODEST_ANSWER` (button name via `|`), otherwise “no”; what was asked and what was answered are lines `@asked`.
- Hooks trigger actions, not clicks: `NSSavePanel` and a real mouse are not verified by them.
