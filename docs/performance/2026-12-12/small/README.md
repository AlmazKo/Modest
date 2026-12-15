# Small documents on Apple M5 Max

Release bf24fcc, macOS 27.2.1. [Replay instructions](../../../../scripts/benchmark/README.md#small-documents-and-retained-memory). Each process opens one file, adds a second, then adds six more and closes all eight. One run per size and language. This is diagnostic data, not a regression budget.

## What stays in memory

[Process samples](tabs.csv) use physical footprint in MiB. The first checkpoint waits 1.5 s. Warm samples follow the last open by 300 ms, then the test waits another 2.4 s for the two-second suspension delay to expire. The last checkpoint is 2.6 s after closing all documents in the still-running process. Peak is cumulative. Background parsing may still be in progress at warm checkpoints.

| Format | KiB each | One | Two | Eight | Closed |
|---|---:|---:|---:|---:|---:|
| TXT | 50 | 93.0 | 121.8 | 123.9 | 94.6 |
| JSON | 50 | 92.8 | 122.4 | 129.5 | 100.2 |
| Kotlin | 50 | 100.7 | 134.8 | 137.1 | 107.9 |
| TXT | 200 | 92.1 | 121.0 | 125.8 | 96.6 |
| JSON | 200 | 97.4 | 130.2 | 138.3 | 108.9 |
| Kotlin | 200 | 114.1 | 174.5 | 195.9 | 139.6 |
| TXT | 500 | 93.6 | 123.4 | 133.3 | 103.9 |
| JSON | 500 | 102.8 | 142.4 | 152.7 | 101.4 |
| Kotlin | 500 | 138.5 | 187.2 | 191.6 | 162.6 |

[Separate process inspection](heap.csv) pairs vmmap dirty IOSurface size with heap live allocations after at least three seconds. The UTF-16 column counts Swift UInt16 array storage and the outer arrays holding row references. The tools sample in sequence. Do not sum these counters with physical footprint.

- For 200 KiB TXT, dirty IOSurface memory rose from 44.7 to 74.5 MiB at two tabs and stayed at 74.5 MiB at eight. A separate heap sample counted 2,928 row allocations per document, exactly the line count. The renderer kept one 96 KiB Swift instance array at all three checkpoints.
- In an extra two-document TXT run, vmmap reported 300.9 MiB footprint shortly after opening the second file and 122.4 MiB about two seconds later. Dirty `owned unmapped (graphics)` fell from 179.1 MiB to 3,216 KiB. Live malloc stayed around 21.7 MiB. A transient graphics charge can dominate the warm samples even with no parser.
- Small tabs keep the text and edit history. EditorView.suspendIfDetached drops the highlighter tree, baseline, layout and instance buffers. The atlas is shared. These clean fixtures exercise neither undo history nor a Git baseline. A closed file may leave allocator pages resident even when its live objects have gone.

## Swift buffer costs

[Buffer probe](buffer.csv) measures net malloc bytes and blocks per buffer across 16 independent copies, including owned bytes for indexed text. Counts are approximate because the allocator also serves the runtime. Timings are medians of 31 in-memory trials. Each trial constructs the buffer, visits every line to sum UTF-16 lengths, then inserts and removes one ASCII character 100 times in the middle row. Edit time is per operation. This excludes file I/O, parsing, search and UI work.

The native path stores a Swift array per line, a reference table reserved at one row per 40 input bytes and a byte of change marks per row. TextLines is a value snapshot with copy-on-write arrays. The tree reader uses a reusable 16 KiB scratch area. WrapLayout uses Int32 row starts and stores break arrays only for wrapped lines.

At 500 KiB the native buffer took 1.46 MiB for JSON and 1.55 MiB for Kotlin. The existing indexed UTF-8 path took 0.63 and 0.76 MiB before decoding rows. It constructed faster, but a cold visit of every line went from 72 to 669 µs for JSON and from 131 to 1,210 µs for Kotlin. This loop forces row materialization. A length-only lookup can use TextLines.length instead. Retain the current native path for interactive small files. A separate compact representation would add complexity for a saving below one MiB per file here.

## Parser cost and representativeness

[Standalone tree-sitter allocations](trees.txt) use the local grammar and UTF-16 input. The C harness reports decimal MB and multiples of original file bytes. At 500 KiB the JSON tree retained 10.1 MB and the Kotlin tree retained 41.9 MB. After tree deletion the live allocation deltas were 0.0 and 0.1 MB with the parser still present.

The Kotlin generator packs 13,355 short functions into 500 KiB. A separate local check of six tracked Kotlin files in the requested range found 54–105 KiB files, 1.93–4.68 MiB live parse allocations and a median ratio of 36.25× (range 31.99–45.71×). This used decoded UTF-16LE input and the original on-disk byte count as denominator. No private sources or filenames are archived. The generated case is a stress test. The local sample does not cover 200–500 KiB.

## Closing during a parse

In the separate baseline heap pass, closing eight Kotlin documents dropped live malloc from 72.4 to 20.8 MiB and UInt16 array storage from 12.3 MiB to 464 bytes. Physical footprint still measured 160.9 MiB. The live allocation count matters when interpreting memory after a close.

A repeat of this probe on bf24fcc trapped in SyntaxTree.deinit. Each close can resume another tab and start its parser before the next close. If a parse job releases the last reference on modest.parse, synchronously waiting on that same serial queue causes a libdispatch trap. Both asynchronous parse paths already promote their weak reference before using the parser. The fix removes the redundant wait in deinit and keeps the edit-time synchronization in stopBackground. The stress test uses editor commands through MODEST_DO.

The [post-fix heap probe](heap-fixed.csv) completed both scenarios. The independent eight-tab close test passed 10/10 fresh processes. These checks exercised commands programmatically and did not simulate physical clicks. The full size matrix above was recorded before the teardown fix.

## Release the launch drawables

Compare [fac8102](heap-fixed.csv) with the [launch pool](heap-launch.csv) using the same small-heap.py command. At 2594 × 1462 pixels, vmmap -wide reported three CAMetalLayer Display Drawable surfaces of 14.9 MiB each at launch. Their IDs survived both opening a new tab and switching back. Deferring the first resize draw removed one blank frame but retained all three surfaces. Draining a local autorelease pool around showWindow removed those IDs on the first switch. Dirty IOSurface memory was 44.7 MiB on the first tab in both builds, then 74.5 → 29.8 MiB at two and eight tabs, and 44.7 → 0 MiB after closing. The temporary graphics charge during presentation is separate.

For render checks, open the 200 KiB TXT control, open 50.json, switch to the first tab and back with MODEST_DO. Compare MODEST_DUMP and the editor MODEST_SNAPSHOT with metal-lab diff. Text dumps matched and zero pixels differed. A separate run with MTL_DEBUG_LAYER=1 and MTL_SHADER_VALIDATION=1 completed without diagnostics. The snapshot checks the offscreen editor, while vmmap measures actual window surfaces.

## Suspended text storage

Compare a692de3 with the packed buffer. After the usual two-second delay a detached native buffer with 32,768 through 1,048,576 UTF-16 units including one slot per row can release its row arrays. The lower cutoff avoids work on tiny tabs. The upper one bounds work on the UI thread. These are engineering limits, not measured break-even points. Indexed files keep the existing cache eviction. Accessing text, including a background save, restores the rows. Existing snapshots remain valid.

[Standalone results](suspend.csv) use 16 buffers per file and the upper median of 16 timings. The 500 KiB samples dropped from 1.46 to 0.52 MiB for JSON and from 1.55 to 0.56 MiB for Kotlin. Packing took 0.39–0.46 ms and restoring took 0.22–0.50 ms, excluding layout and parsing. The first prototype joined rows in a Swift String. It took about 6 ms to pack and retained nearly the native heap size. The byte array stores single-byte units only when the whole row fits. Wider rows keep exact UTF-16. Row count matters. A separate 500 KiB control repeating two letters and a newline took 4.7 ms to restore.

[Heap samples](heap-packed.csv) compared with [the launch pool alone](heap-launch.csv) show about 7 MiB less live heap at eight Kotlin tabs. Physical footprint at eight tabs was slightly higher in this trial. With [24 TXT files of 500 KiB](many.csv), after returning to the first tab the two baseline processes measured 125.70 and 123.34 MiB, the two packed processes 113.72 and 113.77 MiB. One earlier baseline sample at 24 tabs still included a transient spike. Peak savings are inconclusive.

[EOF input](input.csv) used input.py on 500.txt with two launches per batch in ABBA order. Across 80 edits per build the median was 0.1 ms and nearest-rank p95 was 0.3 ms for both. The suspension probe checks marks, edits, raw UTF-16 including an unpaired surrogate, empty rows, CRLF, BOM, indexed data and reads before reattachment. A separate command-driven test typed Cyrillic and emoji, switched away for 2.8 seconds and returned, performed undo or undo plus redo, and searched. Dumps matched the baseline with isolated session state. The eight-tab close stress test passed three more runs.
