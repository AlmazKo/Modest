# Idle Modest on Apple M5 Max

macOS 27.2.1, Release, portable startup v1. [Reproduction](../../../../scripts/benchmark/README.md#idle-cpu-and-threads). Compare [bd6bcad](before.csv) with the [build containing the caret changes](after.csv). Each background-only scenario starts fresh, waits about 6.5 seconds and samples for six seconds per state. One document is 935 B of JSON. Two adds 1,599 B of plain text and leaves JSON selected. Empty starts without file arguments.

## Reading the counters

- CPU is the change in user plus system time divided by wall time, with 100% equal to one core. All counters cover only the tested process. Compositor and helper costs are outside this measurement.
- Interrupt wakeups and context switches are rates from cumulative counters. The kernel can coalesce wakeups. Thread extrema, median physical footprint and the count of samples with any running thread use one-second snapshots, including both endpoints. Brief activity between samples is possible.
- Frames count traced editor drawable acquisitions. Layer visibility changes do not acquire a drawable. Disk bytes are kernel accounting deltas with tracing enabled. Background means inactive and unhidden, possibly covered. Hidden uses the macOS hide command.
- The baseline foreground rows come from separate exploratory runs with activation confirmed and regular redraws. One file submitted 11 frames in 6 s, two submitted 15 in 8 s, consistent with the 530 ms caret timer. The one-file retest completed its foreground interval with zero full frames, 0.1242% CPU and 11.82 context switches per second. It used the candidate immediately before the final occlusion guard and lost focus state validation in the subsequent background phase. Only the completed foreground interval is shown in [candidate.csv](candidate.csv).
- In a one-second baseline sample of a resting editor, the main and AppKit event threads waited in mach_msg2_trap and three workers waited in __workq_kernreturn throughout 92 samples. The thread count alone is a poor measure of CPU use.

## Caveats

These short observations detect regular work. Repeat for longer before treating small CPU differences as stable. During development the two-document footprint varied from 122 to 139 MiB across launches. A repeat also recorded one full frame and a transient increase to 19 threads. The final patch skips redraws on occlusion changes in inactive windows. The measurements do not establish a per-tab memory cost or a hard thread limit.

The single-file background pair was repeated in isolation because another foreground probe overlapped its first interval. In the isolated runs interrupt wakeups per second fell from 3.00 to 0.67 with one file and from 2.50 to 0.67 with two. All three hidden scenarios recorded 0.83/s after the change. Neither version submitted full frames or recorded disk I/O in these background and hidden intervals. A stable two-file foreground retest was unavailable.
