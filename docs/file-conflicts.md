# File and buffer regression audit

Reviewed December 13, 2026 against Modest 985c52e. All reproductions used
temporary files or a disposable local index. No upstream implementation code
is included.

## Reproduced and covered

- [IntelliJ IDEA, same-length replacements and BOM changes](https://github.com/JetBrains/intellij-community/blob/8133857896f9f83580adba6d6277c58002f644ad/platform/platform-tests/testSrc/com/intellij/openapi/fileEditor/impl/FileDocumentManagerImplTest.java#L452-L480).
  Modest now distinguishes a replacement file even if a tool restores its
  original modification time. DocumentTests checks BOM and CRLF changes
  through Undo and Save, and a switch to UTF-16 during a dirty edit.
- [VS Code, overlapping edits and stale reconciliation](https://github.com/microsoft/vscode/blob/b282b1ac7d9ade659e4789603d808dba7598f7d8/src/vs/workbench/services/textfile/test/browser/textFileEditorModel.test.ts#L1131-L1180)
  and [Neovim, deletion and recreation](https://github.com/neovim/neovim/blob/b9f9bcc217b3e46f8da78498ddf5265544f5ab62/test/old/testdir/test_filechanged.vim#L4-L52).
  Explicit Save could replace another writer's changes or resurrect a path.
  DocumentTests changes the real file after an edit and checks both versions
  when permission to overwrite is withheld. AutosaveTests checks an atomic
  replacement with the same size and timestamp, as well as an intervening
  creation. The stamp includes device and inode. It cannot detect an in-place
  edit that also restores the size and exact mtime. A separate writer can
  still race a final check if it ignores advisory locks. Modest takes a
  nonblocking exclusive lock on the original file before rechecking the
  stamp and replacing it.
- [Helix, symlinks and hard links](https://github.com/helix-editor/helix/blob/ffcec2edeb996a0169ca50e5d3e707cf1a1fb4b4/helix-term/tests/test/commands/write.rs#L822-L975).
  Explicit Save replaced a relative symlink. Autosave left its target unchanged.
  Both now follow the link. A second open of the same single-link file reuses
  its live editor. Modest skips autosave for multiply linked files. An explicit
  replacement after confirmation splits that name from the other links.
- [Zed, conflict updates without MERGE_HEAD](https://github.com/zed-industries/zed/blob/42fb30949a644b13e03fd6bf3fa611c8e98c09e0/crates/project/tests/integration/git_store.rs#L406-L505).
  DirectoryTests creates all seven unmerged combinations in a real index.
  Both-added and both-deleted entries used to look like ordinary additions
  and deletions. The file list included one result for every index stage.
  Status now reports U and the list contains each path once. The gutter
  continues to compare against HEAD.

- [VS Code, disjoint edits](https://github.com/microsoft/vscode/blob/b282b1ac7d9ade659e4789603d808dba7598f7d8/src/vs/workbench/services/textfile/test/browser/textFileEditorModel.test.ts#L975-L990).
   [IntelliJ IDEA also tests automatic merge and a same-line conflict](https://github.com/JetBrains/intellij-community/blob/8133857896f9f83580adba6d6277c58002f644ad/platform/platform-tests/testSrc/com/intellij/openapi/fileEditor/impl/FileDocumentManagerImplTest.java#L674-L698).
   The merge base is a copy-on-write snapshot on the first edit since
   the last read or save, independent of HEAD. The worker combines disjoint
   line ranges and identical replacements. Different insertions at the same
   gap, overlapping edits and inexact decoding require review. The editor
   adopts the disk revision as the next base and applies the merge as one
   undoable change. Automatic three-way merge requires files under 8 MiB
   and a non-indexed base under 300,000 lines. Larger dirty documents use
   the conflict prompt unless the two versions agree.
- [Zed, empty sides and nested conflict markers](https://github.com/zed-industries/zed/blob/42fb30949a644b13e03fd6bf3fa611c8e98c09e0/crates/project/tests/integration/git_store.rs#L102-L206).
   Navigate > Next Conflict and Previous Conflict scan the working text
   independently of index status. Both commands wrap and accept nested
   blocks, diff3 base sections, empty sides and EOF without a newline.

## Concurrency regression tests

- DiskRaceTests pauses between reading and applying a revision. It injects
  typing, Undo, a second external rewrite, a missing path and changes of
  buffer, path, encoding or loading state. It also checks stale confirmation,
  repeated merges and a competing writer holding the lock during autosave.
- DocumentTests starts two separate application processes on one temporary
  file. Both reach a barrier after typing. Tests release them in order or
  together. They use the actual watcher, without forcing a disk check, and
  assert the bytes on disk and the losing editor's state on conflict.

## Remaining cases to design

1. Recover dirty and untitled tabs after a crash. State currently saves paths
   and positions. Store recoverable text with an on-disk base version and
   review differences before restoring over a newer file.
2. [Zed, nested repositories and linked worktrees](https://github.com/zed-industries/zed/blob/42fb30949a644b13e03fd6bf3fa611c8e98c09e0/crates/project/tests/integration/git_store.rs#L784-L912).
   Check a branch switch with dirty background tabs, worktree metadata
   outside the watched directory and stale Git responses after a rename.
