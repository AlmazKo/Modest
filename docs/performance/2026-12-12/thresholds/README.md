# Modest · size thresholds and full replay

[Reproduce](../../../../scripts/benchmark/README.md#exact-threshold-sweep) · [Environment and hashes](environment.json) · [69 individual launches](boundaries.csv)

M5 Max, 128 GB, AC, Release. The full Modest suite ran on 3678f07. The boundary sweep added diagnostic checkpoints to that revision without changing editor policies. One warmup was excluded. Each row below shows a median of three fresh launches. Sizes in each triple differ only by one byte of trailing whitespace. Files contain 1,024-byte ASCII records. Record density affects tree memory and search speed.

| Boundary | Change | First frame ms | Whole file ms | Search ms | Peak MiB |
| --- | --- | --- | --- | --- | --- |
| 96 KiB | JSON control | 91.8 | sync | 0.10 | 255 |
| 1 MiB | Stage above | 88.7 / 88.4 / 88.6 | sync / sync / 130.8 | 0.86 / 0.92 / 0.71 | 259 / 259 / 262 |
| 2.5 MiB | JSON tree through exact size, then line highlighting | 89.0 / 82.0 / 88.9 | 130.8 / 124.2 / 131.0 | 2.25 / 2.30 / 1.77 | 268 / 268 / 264 |
| 8 MiB | Indexed JSON at threshold | 87.5 / 88.0 / 88.5 | 128.5 / 130.0 / 130.0 | 7.12 / 0.63 / 0.65 | 279 / 265 / 265 |
| 32 MiB | XML tree to indexed plain text | 85.4 / 90.1 / 84.6 | 128.1 / 131.8 / 128.1 | 18.54 / 2.53 / 2.63 | 445 / 289 / 289 |
| 64 MiB | 1 to 4 partitions | 91.3 / 87.3 / 86.2 | 134.4 / 129.3 / 128.5 | 4.77 / 4.73 / 4.72 | 322 / 323 / 323 |
| 256 MiB | 4 to 8 partitions | 90.0 / 89.8 / 92.3 | 131.7 / 131.6 / 134.6 | 16.37 / 16.37 / 16.44 | 521 / 521 / 521 |
| 640 MiB | JSON line highlighting to plain text | 91.8 / 92.4 / 90.1 | 136.1 / 133.7 / 135.4 | 38.46 / 38.75 / 38.75 | 916 / 915 / 917 |
| 1 GiB | Plain JSON control | 114.9 | 156.6 | 61.07 | 1,313 |

Values run from one byte below to exact to one byte above. The whole-file marker is emitted on the UI thread when the full buffer arrives. Synchronous files have no separate marker. Tree mode reports the highlighter's tree object and does not guarantee completion of all background parsing. Partition limits are policy caps, not measured thread counts. Search uses three absent ASCII scans. Scroll probes measure CPU preparation of 100 jumps and 100 smooth steps per launch. Peak includes app startup and the probes through the pre-close sample. A few milliseconds of difference across three runs are insufficient to establish a regression.

## Resource release

The [longer checkpoint](settled.csv) still showed 1,137 MiB at 3.5 seconds after closing 1 GiB, versus 77 MiB for the small control. [Repeated post-close traces](retention.csv) compare launch with a file, opening later, and launch without the search and scroll probes. At 10 seconds the three footprints were 1,132, 1,100 and 1,136 MiB respectively. Each process has a blank document after close. Physical footprint alone cannot distinguish live references from allocator or OS retention.

## General replay

- [Small-file startup](samples.csv) measured five trials per cell. TXT, JSON and Markdown title medians were 94.9, 92.9 and 96.8 ms. Separate first-frame medians were 108.4, 106.5 and 111.2 ms.
- [C](opening.csv) and [XML](opening-xml.csv) opening comparisons used four rounds. The settled process footprints were 442 and 386 MiB respectively. The XML input is the dense 100,000,021-byte fixture, distinct from the generated 32 MiB samples.
- [EOF editing](internal.csv) took 1.2 ms overall and 17.1 ms for the first edit by median. The [1 ms budget diagnostic](input-1ms.csv) measured 3.1 ms for the first edit.
- [Seven private sessions and three synthetic inputs](read.csv) each ran once. On session 01, 211.8 MiB, the frame appeared at 97.0 ms and indexing finished at 139.7 ms. Search took 10.92 ms for an absent needle. [Other queries on 01](queries-01.csv) and [02](queries-02.csv) include frequent and Unicode matches.
- [Physical footprint timelines](memory.csv) show 841.5 MiB for seven background sessions and 133.8 MiB for 24 small JSON tabs. The 28 MiB open/close control went from 118.6 to 88.8 and then 120.0 to 89.2 MiB. Sampling windows match the [previous report](../README.md#retention-and-release).

## Returning the input buffer after close

[Original 1 GiB trace](retention.csv) · [After the change](release.csv) · [Repeat with the regression check](release-repeat.csv)

On the original build, five seconds after launch with the tab already closed, heap reported 21,571,810 bytes of live allocations. The vmmap summary showed 1.0 GiB dirty in Malloc Large (empty). A standalone ordinary read reproduced this retention after the last Data reference went away. A process-wide allocator pressure request did not release those pages on this machine.

DocumentFile now reads regular files of at least 8 MiB sequentially into anonymous pages. Data owns the allocation and unmaps it when the last reader releases its snapshot. The descriptor closes after the read. The live file has no memory mapping. If private pages are unavailable, ordinary Foundation reads remain the fallback.

| Scenario | Before at 10 s, MiB | After at 0.5 s | After at 3.5 s | After at 10 s |
| --- | ---: | ---: | ---: | ---: |
| Launch with file | 1132.02 | 290.38 | 112.14 | 111.22 |
| Open later | 1100.00 | 257.24 | 79.00 | 74.49 |
| No read probes | 1135.63 | 290.45 | 112.22 | 107.72 |

[Timing comparison](release-speed.csv) uses the boundary generator on 8, 212 and 1,024 MiB JSON with the usual 400 ms pre-probe and 500 ms post-close waits. Each size had three launches per build in order 0,1,1,0,0,1. Build 0 is 6d9325c and build 1 uses the anonymous buffer. The 1 GiB medians changed from 115.3 to 120.1 ms for the first frame, 161.1 to 163.8 ms for the whole-file marker and 1,315 to 1,317 MiB for peak footprint. This targets post-close retention. The open tab still owns the file bytes.
