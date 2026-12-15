# Editor performance · December 12, 2026

[Full replay and exact threshold sweep](thresholds/README.md)

[Replay commands](../../../scripts/benchmark/README.md#replay-the-frozen-suite) · [Frozen fixtures](../../../scripts/benchmark/fixtures/README.md) · [Interactive startup report](report.html) · [Environment](environment.json)

Release dce6954 on an M5 Max, 128 GB, macOS 27.2.1, AC power and warm caches. The [December 11 run](../2026-12-11/report.html) used battery power. Compare builds under matched conditions before attributing a timing change to code. Memory uses MiB of physical footprint unless marked otherwise.

## Opening small files

Five measured fresh processes per cell after warmup. Medians in milliseconds from executable launch. The first four rows stop when a window title contains the filename. The last row uses a separate Modest run and the internal frame submission marker. Neither measures visible pixels.

| Editor and endpoint | TXT | JSON | Markdown |
| --- | ---: | ---: | ---: |
| Modest title | 93.3 | 95.5 | 94.0 |
| Sublime Text title | 239.8 | 248.2 | 244.5 |
| Zed title | 235.0 | 239.8 | 231.4 |
| Editora title | 510.1 | 511.8 | 525.6 |
| Modest frame | 108.3 | 109.4 | 109.9 |

The title meets the 100 ms goal. Frame submission is still 8–10 ms over. [All 75 trials](samples.csv) and [separate three-editor control](startup-control.csv) are kept apart.

## Opening large files

Four rounds per editor. Medians for first large window, last busy sample before a quiet second (10% of one core threshold), total CPU time, settled footprint and peak across the process tree. Idle is a CPU heuristic. Use the whole-file marker for index completion.

| Input | Editor | Window ms | Idle ms | CPU s | Settled MiB | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| C | Modest | 128 | 640.5 | 0.672 | 434 | 434 |
| C | Zed | 270.5 | 1283 | 1.738 | 336 | 539.5 |
| C | Sublime | 323.5 | 903 | 1.360 | 324 | 644 |
| XML | Modest | 117.5 | 210.5 | 0.207 | 284 | 285 |
| XML | Zed | 309.5 | 2363 | 2.854 | 418 | 595.5 |
| XML | Sublime | 325.5 | 1386.5 | 1.804 | 448.5 | 781 |

[SQLite C, 9,282,866 bytes](opening.csv) still costs Modest 98–110 MiB more settled memory than the other editors. [XML, 100,000,021 bytes](opening-xml.csv) fell from 4,830 MiB to 284 MiB (~94% less) with a feature tradeoff. Modest now opens XML this large as indexed plain text without syntax or folding. [Executable and fixture hashes](sha256.json)

## Editing at EOF

The separate 5,385,125-byte SQLite fixture exposes a latency spike hidden by the overall median. The hook measures edit and layout work without physical input or display latency.

| Parse budget | Runs × edits | Median ms | Nearest-rank p95 ms | First edit median ms | Max ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Default](internal.csv) | 10 × 20 | 1.2 | 1.7 | 17.0 | 17.1 |
| [1 ms experiment](input-1ms.csv) | 5 × 20 | 1.2 | 1.4 | 3.1 | 3.3 |

Every default first edit took 17.0–17.1 ms. The initial 15 ms parse allowance is a candidate for tuning. Check incremental highlighting quality and recovery before changing the default.

## Retention and release

[Historical time series](memory.csv). Each row summarizes one process timeline. Values are medians within half-open time intervals from process launch. Peak is the highest observed lifetime maximum. Repeated sampling of one process does not establish run-to-run variance.

| 28 MiB JSON | Open [6,7.6) s | Closed [10,11.6) | Reopen [16,17.6) | Closed [22,23.5) | Peak |
| --- | ---: | ---: | ---: | ---: | ---: |
| 654ecf0 | 850.7 | 806.4 | 1599.9 | 1087.8 | 1792.7 |
| 1355e29 | 169.9 | 91.6 | 122.4 | 73.9 | 362.9 |
| dce6954 | 90.0 | 60.0 | 94.9 | 64.2 | 287.8 |

For seven JSONL tabs (683.8 MiB total), return to a small Swift document and sample [14,14.75) s before resuming the first session. For 24 small JSON tabs use [8,10.5) s. Inspect suspend/resume markers before reusing these intervals on slower hardware.

| Tabs | Build and corpus | Background MiB | Peak MiB |
| --- | --- | ---: | ---: |
| Seven | 1355e29 originals | 1559.4 | 1784.4 |
| Seven | dce6954 originals | 193.9 | 405.1 |
| Seven | dce6954 originals, replay | 178.7 | 390.1 |
| Seven | dce6954 portable, replay | 144.9 | 354.9 |
| 24 | 1355e29 | 226.0 | 444.0 |
| 24 | Prototype | 159.7 | 396.9 |
| 24 | dce6954 replay | 133.8 | 364.0 |

[Replay samples](tab-replay.csv). The portable data underestimates background memory by 33.8 MiB in this pair. Keep the two baselines separate. Indexed tabs shed caches immediately in the background. Other tabs have a two-second grace period. Open documents retain a backing snapshot, line index and edits. Unmapping and allocator reuse can lag a close.

## Reading and searching real sessions

The [portable read results](portable-read.csv) and [portable query results](portable-queries.csv) come from a complete replay of the frozen suite.

[Seven real sessions](read.csv), one launch each. Session 01 (222,059,874 bytes) reached the frame marker at 86.9 ms and completed indexing at 346 ms. Across all seven, the worst of 700 CPU scroll jumps was 2.35 ms. The worst smooth step was 0.34 ms. These are preparation times with wrapping off. They exclude display scheduling.

An absent ASCII needle averaged 28.22 ms on session 01. [Three trials per query](queries.csv) show why this is insufficient alone. Median search time was 97.6 ms for `message`, 185.9 ms for `token` and 207.5 ms for `запрос`. Common queries can hit the 100,000-result cap early. Search runs off the main thread in the app. The standalone probe times the search engine only.

For eligible UTF-8 files, the indexed path begins at 8 MiB for plain text and JSON. It maps a private APFS clone when possible and falls back to owned data if cloning fails. Other languages switch to plain text at 32 MiB. JSON uses line highlighting above 2,621,440 UTF-16 units by default and switches to plain text at 640 MiB. This is a conservative guard based on the largest tested size. No failure point was established.

[Prototype experiments](jsonl-experiments.csv) compare whole-line work (index) with clipped rendering and optimized search (viewport). Match files by size because historical IDs differ from archive numbering. On the 52.2 MiB file the worst JSON jump fell from 69.52 to 1.37 ms. The 635.3 MiB triple reached its first frame at 111.9 ms, completed indexing at 642.2 ms and peaked at 1.76 ms per jump with JSON highlighting. The plain variant peaked at 1.65 ms. Those temporary mode switches are historical. The current runner exercises shipped thresholds.

## Earlier measurements

[Prior synthetic workloads](synthetic.csv) preserve decode, search, scroll, edit and undo timings from the earlier path. The current read-only replay covers the same inputs with the current hooks. Earlier observations below were recorded without per-trial CSV and use the original MB labels.

- 8e16d43 released background frames, reducing twelve tabs from 376 to 156 MB.
- 44ea1a1 inlined the JSON value wrapper, reducing tree memory by 23% and a 28 MB JSON process from 1,358 to 1,114 MB. Earlier log and JSONL examples used 399 MB for 45 MB and 970 MB for 222 MB respectively.
- 7ccbf67 estimated hidden-node opportunities of 40% for Kotlin, 47% for Java, 57% for TypeScript and 22% for Swift. These are estimates for trees alone.
- Earlier edits on million-character lines took 12–29 ms per character. The EOF C test does not exercise that workload. A dedicated long-line edit regression test is still needed.

[Full-tree probes](tree.txt) on tabs/large.json, in order of harness UTF-8, harness UTF-16, survey and walk, show 710.9 decimal MB of live allocations for either encoding (24.2 times the input). After tree deletion 0.5 MB remained in the probe. The normal editor avoids this full tree on this fixture.

## Mapping versus ordinary reads

[Five fresh processes per mode](mapping.csv) on portable sessions/01.jsonl (211.8 MiB), warm cache, same 15,063-line UTF-8 index. Median snapshot acquisition took 2 ms with the APFS clone and mapping path versus 18 ms for ordinary reads. Total time through index construction was 196 ms versus 87 ms. This standalone test excludes rendering and first-frame latency.

Physical footprint after indexing was 5.4 versus 216.8 MiB. Resident size was 221.6 versus 220.7 MiB. Scanning the full input touches the mapped pages. Clean file-backed pages can be reclaimed by macOS, so the low footprint does not mean only 5.4 MiB was resident. The experiment measures the combined clone and mapping path and does not isolate clone overhead.

## Follow-up · prioritize time to a complete index

Large documents now use owned bytes. The UTF-8 line index, background cache eviction and syntax thresholds remain in place. The ASCII check combines four unaligned 16-byte vectors per iteration. Any high bit sends the line through UTF-8 validation and UTF-16 counting. The optimized arm64 build emits NEON umaxv.

[Five processes per cell](speed.csv), median milliseconds through indexing on original sessions. Use the [mapping probe](../../../scripts/benchmark/README.md#isolate-mapping-from-indexing) with local originals. For base compile the current probe against TextBuffer, Encoding and Search from c9ff81d. For neon compile against the updated sources. The former clone path is retained only in the probe.

| Session | Clone + map, base | Read, base | Read, SIMD |
| --- | ---: | ---: | ---: |
| 01 | 136 | 87 | 61 |
| 02 | 146 | 108 | 86 |

Three warm Release launches with tabs --read on original 01 gave first frame / complete index in ms of 83.8/221.7, 94.4/228.4 and 101.6/231.9 before, then 94.2/137.7, 102.3/144.7 and 102.1/145.3 after. The initial warmup of the new binary took 258.6/303.3. The gain is in whole-file readiness. The first frame did not improve.

[Seven original tabs](read-tabs.txt) now hold 862.5 MiB at 14–14.75 s, up from 178.7 MiB. The additional 683.8 MiB matches the input size. Background tabs keep their UTF-8 bytes even after dropping rendering and syntax caches.

## Apple Silicon

[Replay](../../../scripts/benchmark/README.md#apple-silicon-indexing-and-search) on M5 Max, 18 logical CPUs. These tests use the original sessions. Timing on M1 hardware remains unverified.

[Standalone index sweep](silicon-index.csv), median ms over three trials after the input is in memory. Counts are requested partitions, not dedicated threads.

| File | 1 | 8 | 16 | 36 | 64 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 01 | 42.55 | 8.42 | 6.53 | 5.91 | 5.27 |
| 02 | 67.63 | 19.12 | 12.09 | 11.21 | 13.07 |
| big.jsonl | 10.50 | 1.59 | 0.99 | 1.04 | 0.98 |
| big.log | 5.74 | 1.05 | 0.68 | 0.79 | 0.72 |
| large.json | 5.23 | 1.04 | 0.73 | 0.53 | 0.61 |

The default caps partitions at twice the active processor count and adds one per 2 MiB. Dispatch schedules the work. Complete records stay together, so a single-line file stays serial. Parallelism trades temporary per-partition arrays for faster indexing.

[Search trials](silicon-queries.csv) compare fa83df0 (q0), a rejected Swift SIMD mask reduction (q1) and the selected byte minimum reduction with ASCII row exclusion for Unicode literals (q3). The optimized arm64 binary uses UMINV. All survivors still require exact matching. Median session 01 search fell from 93.2 to 19.8 ms for message and 236.6 to 105.2 ms for запрос. Single-character searches gained nothing (3.4 to 3.5 ms on 01, 3.8 to 4.4 ms on 02).

[Release app trials](silicon-app.csv) against fa83df0. Exclude the first 01 launch of each build for warmup, then take three medians per build. The triple uses three copies of 01 with LF separators. The whole-file marker includes the wait for the UI thread to accept the completed index.

| File | Build | First frame ms | Whole file ms | Absent search ms | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: |
| 01 | Old | 94.0 | 137.9 | 28.26 | 497.0 |
| 01 | New | 96.7 | 146.1 | 11.34 | 500.4 |
| Triple | Old | 106.3 | 233.2 | 84.51 | 920.0 |
| Triple | New | 108.9 | 155.3 | 33.12 | 925.1 |

The first frame showed no gain. The 212 MiB session was slightly slower to reach the whole-file marker, despite the faster standalone index. The larger workload reached it 78 ms sooner. [Seven background sessions](silicon-tabs.txt) measured 869.6 MiB in the same window as the earlier 862.5 MiB run.

## Choosing the indexing policy

[Replay commands](../../../scripts/benchmark/README.md#choosing-when-to-parallelize). M5 Max, original sessions and scaled inputs rounded up to complete records. This policy supersedes the earlier partition cap. The normal editor still uses native lines below 8 MiB. For eligible indexed files use one pass below 64 MiB, at most four partitions from 64 MiB and at most eight from 256 MiB. The active CPU count is an additional cap.

[Cost sweep](index-cost.csv), medians of three fresh processes per setting. The 8–32 MiB inputs saved at most 4 ms with the most aggressive split. On session 01, four partitions reduced the index time from 42.8 to 14.1 ms for 47.7 ms of CPU. Moving to 36 partitions cost 67.7 ms of CPU for 6.5 ms elapsed. On the 1 GiB sample eight partitions took 39.8 ms and 260.8 ms of CPU compared with 22.4 ms and 304.5 ms of CPU for 36. [Production defaults](index-default.csv) were checked separately after isolating the serial path. One MiB is a forced-index control only.

[App sweep](index-open.csv), three measured launches per build after warmup. Build 0 is e347ca4. Build 1 uses the new caps before the equivalent serial code was moved out of the partition helper. Whole-file times include the wait for the UI thread, which can hide the difference in index cost. The 96 KiB control uses the same native path in both builds. Small differences are within the observed timing variation.

| Input | Whole file ms, before → after | Process CPU ms, before → after |
| --- | ---: | ---: |
| 11 MiB session | 126.9 → 127.4 | 229.4 → 229.7 |
| 28 MiB JSON | 117.6 → 117.4 | 296.6 → 294.6 |
| 45 MiB log | 119.5 → 119.3 | 247.2 → 241.4 |
| 104 MiB session | 120.3 → 118.5 | 322.8 → 313.1 |
| 212 MiB session | 123.2 → 121.8 | 488.2 → 467.7 |
| 512 MiB scaled | 125.5 → 124.9 | 849.0 → 805.5 |
| 1 GiB scaled | 163.3 → 161.3 | 1244.9 → 1193.9 |

[Shorter search workloads](index-search.csv) compare query-bench from fa83df0 with the current indexed search. On the 11 MiB session, message fell from 4.74 to 1.36 ms and user from 7.91 to 1.30 ms. Keep vector filtering for multi-byte ASCII literals even below the parallel threshold. The one-character query a bypasses the vector filter and was slower in this sample (4.09 to 5.86 ms). Searches on the native path are unchanged.
