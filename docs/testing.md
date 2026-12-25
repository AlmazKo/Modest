# Testing Modest

Run on Apple Silicon with Xcode and XcodeGen from the repository root.

```sh
scripts/test.sh
```

The script generates the project, runs XCTest in Debug, builds a Release app under
`build/integration` with its own bundle identifier and runs the integration and pixel tests.
It then runs XCTest with AddressSanitizer and UndefinedBehaviorSanitizer together,
followed by selected suites with ThreadSanitizer in a separate build.
Use `scripts/test.sh --sanitizers` to run only the sanitizer checks.
The script leaves the installed app in place. A graphical macOS session is required.

## Line coverage

Run `scripts/coverage.sh` from the repository root. Read the **Lines** column in
`build/coverage/report.txt`. The target is 80% across all Swift files in Sources,
including the application entry point and debug hooks. LLVM counts executable
lines per function, so closures can make the total larger than the physical line
count. The report excludes tests, generated code, Metal shaders and vendored C.

The script runs XCTest and the integration suite against the same instrumented
Debug app with a separate bundle identifier. Each launch contributes to the
LLVM profile. The Xcode test result alone only covers XCTest. Use
`scripts/test.sh` as well to check the optimized app.

To inspect uncovered lines after a successful run, pass one source file to LLVM.

```sh
out=build/coverage
xcrun llvm-cov show "$out/Build/Products/Debug/Modest.app/Contents/MacOS/Modest.debug.dylib" \
    -instr-profile="$out/merged.profdata" Sources/EditorView.swift
```

## XCTest

```sh
xcodegen generate
xcodebuild -project Modest.xcodeproj -scheme Modest -derivedDataPath build test
```

Regenerate after adding or removing files. Append `-only-testing:ModestTests/SearchTests`
to select a suite or `-only-testing:ModestTests/CoreTests/testIndexBoundaries` for one test.
The hosted tests run AppKit without restoring windows or starting the launch workers.

- SearchTests checks native UTF-16 and indexed UTF-8 against explicit UTF-16 offsets.
- CoreTests checks loading thresholds, file queries, scope adjustment and replacement
  plans. Test the plan directly when the input and expected output are text.
- EditingTests compares seeded edit sequences with a flat reference string, checks
  both buffer representations and covers wrapping, diffs, colours and markup.
- EditorCommandTests drives EditorView directly for selection, composition, undo,
  folding, comments, reloads and rollback. Preload grammar queries for commands
  that depend on the syntax tree immediately after loading a file.
- ReplacementTests runs commands through EditorView, including undo and redo.
- SearchOptionsTests exercises AppKit controls and tab callbacks.
- RetentionTests checks cache expiry, folder switching and history bounds.
- NavigationHistoryTests checks untitled tabs, cancelled jumps and release of closed documents.
- LocalizationTests checks command labels, plural forms and interpolated arguments.

## Editor regression cases

The following upstream tests suggested cases for `EditorCommandTests`. The assertions
use Modest commands and its UTF-16 caret positions.

- [Neovim undo across writes](https://github.com/neovim/neovim/blob/add9e7ef4caf3f5931ea46836d2bf3a4468c913f/test/old/testdir/test_undo.vim#L353-L381).
  Check dirty state both when returning to the saved step and when replacing its
  redo branch. The integration test also compares the bytes after the next autosave.
- [CodeMirror line movements](https://github.com/codemirror/commands/blob/5b9bac974f2c4af3e20b045adef949667872ecad/test/test-commands.ts#L228-L258).
  Move a block selected up to column zero onto the last line without a trailing
  newline. Check both selection directions and undo.
- [VS Code duplicate carets](https://github.com/microsoft/vscode/blob/b282b1ac7d9ade659e4789603d808dba7598f7d8/src/vs/editor/contrib/linesOperations/test/browser/linesOperations.test.ts#L1721-L1745)
  and [Join Lines](https://github.com/microsoft/vscode/blob/b282b1ac7d9ade659e4789603d808dba7598f7d8/src/vs/editor/contrib/linesOperations/test/browser/linesOperations.test.ts#L472-L598).
  Count each affected row once and verify one undo restores all original carets.

## Integration

After the first build, rerun `python3 scripts/test-integration.py -v` if the app has
not changed. Each case creates temporary files and a separate MODEST_STATE location.
The runner enables autosave after 100 ms of inactivity for these temporary files.
Pass `autosave=False` for scenarios that require an unsaved file on disk.
MODEST_DO calls editor actions and MODEST_DUMP records text and UI state. These tests
cover the actual executable and its bundled resources. They do not simulate mouse clicks.
The folder search dump waits for the text search to finish. A subprocess timeout fails
the test if the app stops responding.

Use `MODEST_TRACE=tree` to trace directory listings and compact-folder probes on stderr.
The folder-up tests check the paths read during navigation, automatic selection and
refresh. Temporary siblings stand in for Desktop and Documents without involving
the user's files or macOS permission dialogs.

Run a group with `python3 scripts/test-integration.py -v NavigationTests`.
Use the shared AppTestCase for temporary projects. Check the final text or file
bytes alongside the dump when a command can change data. Snapshot checks verify
image generation only. Inspect pixels separately for visual changes.

## Localization

Edit `Resources/Localizable.xcstrings` in Xcode. Use stable keys grouped by feature and
the generated Swift symbols, for example `String(localized: .fileReloadQuestion(name))`.
Use a complete message with arguments and catalog plural variations for counts. Keep
command raw values, settings keys, encoding identifiers and test hook names stable.
Run the integration suite to catch missing resources in the packaged app.

## File and directory coverage

The suites generate their own disposable inputs. No personal files or benchmark archives
are needed.

| Suite | Coverage |
| --- | --- |
| DirectoryTests | 96 directory levels, compact chains, hidden files, app packages, generated folders, duplicate names, Unicode, newline in a name, symlink cycles, broken links, independent ignore rules, refresh and node identity |
| FileTypeTests | Extension, filename, shebang, header detection and size thresholds for choosing a language |
| GrammarEditTests | All bundled grammars, replacement with non-ASCII text of a different UTF-16 length, incremental colours compared with a new parse, then the reverse edit |
| EncodingTests | Every encoding in the menu with a common ASCII fixture, non-ASCII samples for selected legacy encodings, UTF-8/16/32, BOM handling, invalid bytes, empty files, final newlines and mixed line endings |
| Release integration | Actual edits, undo, redo, save, reopen, conversion, rejected lossy writes, read-only damaged text, persistent tabs, previews, outside files and search through 64 directory levels |

The editor normalizes mixed LF and CRLF to the first line ending on save.
The integration suite uses independent Python codecs to check file bytes, including
the original BOM. Its save matrix covers UTF-8 with and without BOM, both byte orders
of UTF-16 and UTF-32 with BOM, Windows-1251, Windows-1252, KOI8-R and CP866.

To test the optimized text buffer separately, build and run the existing standalone probe.

```sh
mkdir -p build
xcrun swiftc -O Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/index.swift -o build/index-tests
build/index-tests
```

## Pixel regression tests

`scripts/test.sh` checks seven offscreen snapshots of the editor, Markdown page and table. Run just this suite
against the existing Release integration build with `python3 scripts/test-render.py`.
Use `--cases code-light markdown` to select scenes. Set `MODEST_TEST_APP` to the
executable inside a different test bundle when comparing builds.

The [reference frames](../scripts/render/expected) use a 2× backing scale.
The fixture pins a 760 × 500 point window, Menlo 13, IDEA colours and the editor options.
The PNGs contain only the Metal surface. AppKit window chrome, the separate blinking caret
layer and presentation timing are outside this check. Use a 2× display.
OS, font fallback and emoji updates can affect rasterization.

The comparator decodes PNGs to sRGB and requires identical dimensions and
pixel values. Actual frames go to `output/render-lab/<case>.png`. For matching
dimensions, every differing pixel appears in pink against the dimmed actual
frame in `<case>.diff.png`. A missing or unreadable reference fails the run.
The normal test command never writes to the reference directory.

After reviewing an intentional visual change, record only the affected cases
and inspect the Git diff before committing the new PNGs.

```sh
python3 scripts/test-render.py --record --cases code-dark
python3 scripts/test-render.py
git status --short scripts/render/expected
```

## Large XML and HTML

Markup files of at least 4 MiB open in Light mode. This includes SVG, XML
property lists, XAML, XHTML and HTML. Smaller files use tree-sitter. Type
`profile` in the `MODEST_DO` sequence with `MODEST_TRACE=1` to see
`xml-light` or `html-light`. A staged load can report two index completions.
Use the one with the whole file's line count.

Light scans markup on a worker and colours requested lines. It tracks quoted
attributes, comments, CDATA, declarations, processing instructions, HTML
void elements and raw text. It folds explicitly paired multiline tags.
Embedded scripts and styles remain plain text. There is no full syntax
validation, DOM construction or inference of optional HTML end tags.
Fold matching skips blocks with excessive unmatched tags to bound memory.

The index stores lexer state changes in 256-line blocks. After an edit that
preserves the line count, unchanged blocks with the same incoming state can
be reused. Line insertions and deletions recompute the shifted suffix.
While indexing, a viewport without a valid checkpoint uses bounded lookback,
so colours can settle after the initial frame.

`MarkupLightTests` compares incremental and fresh scans. The application test
`test_large_markup_keeps_highlighting_folds_and_saved_bytes` exercises both
SVG and HTML with indexed UTF-8, folding, Undo, Redo and autosave.

## Large JSON, JSONL and YAML

JSON switches to Light above 2,621,440 UTF-16 units by default. JSON files
at least 640 MiB and all JSONL and NDJSON files use Light regardless of
`-fullJSONParsing`. YAML switches at 4 MiB. Check the trace for `json-light`
or `yaml-light`. Neither mode produces full syntax diagnostics.

The JSON scanner skips strings and comments. It indexes cross-line braces
and brackets for folding, matching and selection. Inline pairs are computed
on demand. Automatic pair highlighting skips rows longer than 4,096 UTF-16
units to keep frame work bounded. Explicit navigation still scans the row.
Indexing keeps at most 16,384 unmatched delimiters per 256 lines and a
million overall. Excessive nesting or malformed data can leave gaps in
navigation. YAML uses indent-based folds and carries quoted strings and
block scalar state across lines. It does not resolve anchors or schemas.

Run the optional disk and memory stress test after `bash scripts/test.sh`.

```sh
python3 scripts/benchmark/large-files.py
python3 scripts/benchmark/large-files.py --mb 500 --formats jsonl yaml --wait 10000
```

Each case starts a separate Release process on a temporary ASCII file with
250-byte records. The default sizes are 500 and 1,000 decimal MB. Allow
space for both the original and the staged save. The script waits for the
full index, edits the final record and verifies the entire autosaved file
against an independently computed SHA-256. CSV times are relative to app
startup. Memory is process footprint in MiB at the first probe and lifetime
peak at the last probe. Each case is a single sample. These fixtures do not
measure single-line minified files or densely nested multiline documents.
