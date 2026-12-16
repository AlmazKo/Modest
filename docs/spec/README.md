# Modest specification

These chapters describe how the current editor works. They are based on the source code. Some features may be missing from the specification or still need verification. See [the agent rules](../../AGENTS.md) for instructions on editing the code.

When you change behavior, update the relevant chapter in the same commit.

## Chapters

| Chapter | About |
|---|---|
| [Window and Tools](window.md) | Product scope, window layout, keymaps, toolbar, main menu, status bar, popups, settings, folder search, Run, read-only Git integration |
| [Editor](editor.md) | Buffer and lines, caret and selection, mouse, multiple carets, typing and auto-indent, line commands, clipboard, undo, folding, wrapping, find and replace in file, gutter, keys |
| [Syntax and Navigation](syntax.md) | Language selection, tree-sitter grammars, parsing and light modes for large files, token colors, errors, Outline, Go to Declaration |
| [File Tree](tree.md) | Open folder and tree header, reading folders, what is shown, Git status colors, "modified only", quick search, file operations, scopes |
| [Documents and Files](documents.md) | `Doc`, opening and loading, encodings, saving and autosave, external changes, first screen, Back/Forward history, state between launches |
| [File Types](views.md) | "Formatting" mode: CSV/TSV table and Markdown page; the picture view |
| [Rendering, scrolling, and startup](rendering.md) | Metal pass, glyph atlases, frame assembly, frame schedule, scrolling, carets, themes, and startup |

See [test coverage](coverage.md) for the rules that automated tests check.

Related documents cover [tabs](../tabs.md), [file conflicts](../file-conflicts.md), [testing](../testing.md), and [performance](../performance.md).

## How to read a chapter

- Each section describes one feature, what the user does, and how the editor responds. Limits and thresholds come from the code.
- Implementation notes name the relevant types and functions. Design notes explain the reason for a behavior when it is known.
- The verification section lists the `MODEST_DO` steps and dump entries for that feature.
- The chapters were written from the source code. “Unverified” means the code alone did not confirm the behavior.

## Differences between the rules and the implementation

The chapters describe the current implementation. These differences are open questions for the maintainer.

**Confirmation dialogs**

- Delete Rows in the table context menu deletes rows immediately. The keyboard command asks for confirmation.

**Tree**
- The ↩ button above the tree hides, does not dim (↑ and ± dim).
- A folder is read off the main thread only on first expansion; updates, Expand All, and ± expansion read synchronously.
- Sidebar width after restart is at least 310 pt, although the minimum is 230.

**Editor**
- Toggle Comment, Toggle Block Comment, Move Line Up/Down, Move Statement Up/Down, and Reformat work only for the main caret.
- Dragging after a double or triple click selects character by character. ⌘A scrolls the view to the end of the file.
- Font size: the settings window allows 9–28 pt, Bigger/Smaller allows 8–48.

**Documents**
- Of multiple files passed by Finder, only the first is opened.
- After renaming a file, Back/Forward history entries with the old path are dropped.
- The default name when saving an untitled file is `untitled.json`.

**Syntax and Views**
- JSON, XML, and YAML that exceeded the threshold during editing remain in light mode even after reduction.
- Go to Declaration does not work in Markdown code blocks and in light modes.
- Anchor `#heading` does not exclude lines with `#` inside code blocks.
- Switching tabs recreates the table and page: sorting, hidden columns, scrolling, and selection are lost.
- For an image link `[![…](…)](url)`, the link address is discarded.
- The formatting button tooltip for Markdown describes the previous mode.

**Miscellaneous**
- ⌘W in the About window closes the main window tab.
- `EditorView` does not inherit `MetalCanvas`: it has its own layer, frames, and snapshot.
