# Modest test and performance reports

Start with [the test guide](../testing.md) and [the benchmark protocol](../../scripts/benchmark/README.md).
Use a Release build for measurements. Record the revision, hardware, OS, input,
preferences and background load. Compare identical endpoints across runs.

| Scenario | Instructions or runner | Evidence |
|---|---|---|
| Unit, integration and pixel tests | `bash scripts/test.sh` | [Reference frames](../../scripts/render/expected/) |
| Line coverage | [Coverage guide](../testing.md#line-coverage) | Local report in `build/coverage/` |
| Tab behavior and concurrent saves | [Tabs](../tabs.md), [conflicts](../file-conflicts.md) | [Autosave](2026-12-13/saving.md) |
| Startup, input and indexing | [Measurement protocol](../performance.md) | [Startup](2026-12-11/report.html), [indexing](2026-12-12/README.md) |
| Idle CPU and threads | [Idle tests](2026-12-12/idle/README.md) | [Single JSON thread samples](2026-12-13/threads.csv) |
| Projects, single files and many tabs | [Session runner](../../scripts/benchmark/session.py) | [CPU and memory](2026-12-13/README.md), [Metal](2026-12-13/metal.md) |
| Six editors, eight inputs | [Replay](../../scripts/benchmark/README.md#replay-the-frozen-suite) | [Charts and trials](2026-12-13/editor-matrix.md) |
| Large files and save integrity | `python3 scripts/benchmark/large-files.py` | [500 and 1,000 MB](2026-12-13/large-files.csv), [100 MB](2026-12-13/light-ab.csv) |

## 100 MB Light comparison

On an M5 Max, generate 100,000,000-byte XML and JSON inputs with the
large-files.py fixture. Alternate the two Release builds, each in a fresh
process with a private document and state. Disable wrapping and full JSON
parsing. Enable autosave with a 60-second idle delay. Wait 900 ms, sample,
insert X before the last record's sample value, sample, trigger autosave
immediately, wait 750 ms and sample again. All saved SHA-256 hashes matched.

Exclude warmup run 0. Medians across six trials per build follow.
The frame column measures the first frame with the full line count.
Index time is measured from launch. The older build had no structural index
for these inputs. Autosave runs from the post-edit sample through commit.
Opening peak ends at the first probe. Overall peak includes saving.

| Input | Full frame ms | New index ms | Autosave ms | Opening peak MiB | Overall peak MiB |
|---|---:|---:|---:|---:|---:|
| XML | 142 → 147 | 244 | 41.5 → 35.0 | 357 → 365 | 462 → 366 |
| JSON | 154 → 151 | 206 | 40.1 → 26.5 | 357 → 366 | 462 → 367 |

## Thread samples

Three launches opened a JSON array with 1,000 records, waited six seconds,
typed 45 characters at 45 ms intervals with 250 ms autosave and waited
another six seconds. Samples count all process threads with proc_pidinfo,
including sleeping system workers. Sampling intervals were approximately
2 ms for the first 500 ms and 10 ms thereafter. The build revision was
not recorded. Treat these as historical observations, not a pass threshold.
