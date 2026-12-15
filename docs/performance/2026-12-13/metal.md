# Metal memory during tab switches

M5 Max, macOS 27.2.1, Xcode 27.2, Release. Baseline 825e922 with allocation
tracing, then shared instance buffers. Both used the same default.metallib.
These are allocation counts and physical footprint observations, not GPU timings.

## Reproduction

Use an isolated integration build. Set MODEST_TRACE=metal, MODEST_DUMP=/dev/null,
MODEST_STATE to a temporary file, MODEST_AUTOSAVE=0.25 and pass -autosave YES
-tabs YES -softWrap NO. Generate 50 temporary 1,000-record JSON files as in
scripts/benchmark/session.py. Start on file 1. Wait 2.5 seconds, open 2 through
50, then switch to tabs 1 through 50, waiting 32 ms after each action. Insert
a profile step at each checkpoint. The trace reports new instance buffer sizes,
device.currentAllocatedSize and process footprint. Count actual frames from
the drawable lines. The integration suite has a shorter fixed-size test.

| Checkpoint | Buffers created before / after | Device MiB before / after | Process MiB before / after |
|---|---:|---:|---:|
| Frame 1 | 1 / 1 | 14.19 / 14.19 | 55.36 / 55.47 |
| Frame 50 | 50 / 3 | 27.20 / 14.72 | 328.22 / 316.47 |
| Frame 100 | 100 / 3 | 40.48 / 14.72 | 330.78 / 316.78 |
| After 4.6 s | 100 / 3 | 14.45 / 14.72 | 74.67 / 75.53 |

Over this sweep cumulative instance buffer allocations fell from 27,200 KiB
to 816 KiB. Process peak was 352.78 vs 327.80 MiB in this pair. The old
implementation released inactive buffers after a delay. The shared slots
retain capacity for reuse and can grow when a larger frame arrives.
With one editor, 60 edits at 30 ms intervals used three buffers in both builds.
Metal API Validation reported no errors. The final offscreen editor snapshots
after the 100 displayed frames matched exactly.

## Independent control

```sh
xcrun swiftc -O scripts/benchmark/metal-memory.swift -o build/metal-memory
build/metal-memory
```

The control clears an 8 × 8 texture twice, four seconds apart. No AppKit
window, drawable, text, atlas or application shaders are involved. From idle
to the second clear to settled, footprint in bytes was 10,601,048 →
189,121,112 → 10,568,280. The device allocation counter stayed at 917,504
bytes. Limiting the queue to three command buffers produced a similar rise
(10,764,888 → 189,284,952 → 10,732,120). This reproduces a transient
footprint increase outside the editor. Its precise driver mechanism is unknown.

For the shared build a single edit in one document reached 246.33 MiB and
settled at 68.11 MiB with device allocations steady at 25.72 MiB. The idle
control stayed near 55 MiB. Sharing buffers addresses tab churn only.
