# Autosave and tab state

Release on Apple M5 Max, macOS 27.2.1, local temporary files. Three launches
per file size. The baseline was 0b15524. Each file repeats a 127-byte ASCII
line followed by LF. Start with a fresh file, pass -autosave YES -softWrap NO,
set MODEST_STATE to a temporary path, MODEST_TRACE=1, MODEST_DUMP=/dev/null,
MODEST_AUTOSAVE=60, and use the following MODEST_DO steps.

```text
wait:750,type:X,profile,autosave,profile,wait:1300,profile
```

Check for an extra byte and an initial Xa on disk after each run. Profile
markers bracket the synchronous command. The new autosave commit markers
bracket the final revision checks, file replacement and saved-state update
on the main thread. The measurements exclude later tab, tree and Git refresh.
They do not measure total time until the write completes.

| MiB | Original command (ms) | New command (ms) | New commit (ms) |
|---:|---|---|---|
| 32 | 20.5, 31.0, 15.2 | 0.0, 0.1, 0.0 | 2.6, 1.9, 1.1 |
| 128 | 84.9, 51.3, 83.3 | 0.1, 0.1, 0.1 | 3.3, 4.7, 3.1 |

The worker encodes one snapshot at a time. If the editor changes before
publication, the next idle save gets a fresh snapshot. External changes use
the existing size and modification time check. A concurrent writer can still
race the last check. Explicit Save and closing a dirty document remain
synchronous. Slow filesystems can still delay the final replacement.

## Session persistence

Run `scripts/benchmark/session.py` with `--runs 3 --cases 50 50-tree`.
The switch_ms column measures a batch of 50 switches. Baseline with staged
autosave and synchronous state writes, followed by coalesced state writes
on a serial queue. Other tests overlapped part of the measurement.

| Scene | Before (ms) | After (ms) |
|---|---|---|
| 50 files | 164.0, 161.6, 140.9 | 150.8, 111.8, 149.2 |
| 50 files with tree | 198.2, 191.4, 203.1 | 148.9, 139.8, 159.0 |

The new state writer collects updates over 100 ms. Normal shutdown and the
test harness synchronously flush the latest pending snapshot. The integration
suite verifies the restored tab list and caret in the resulting JSON.
