# Session CPU and memory profile

[Six-editor benchmark with charts for launch time, CPU and memory](editor-matrix.md)

Apple M5 Max, macOS 27.2.1, Release, warm local filesystem. Compare c09e545
with the tab-management build measured in after.csv. Each build ran three fresh processes
per case, baseline first. Some runs overlapped builds and tests. Use the
large repeatable differences to prioritize work. Small timing changes are noisy.

Run after building the integration app with scripts/test.sh.

```sh
python3 scripts/benchmark/session.py build/integration/Build/Products/Release/Modest.app output/session-lab > build/session.csv
```

All files are temporary. Each project has 50 JSON files and 80 folders
with 20 empty files each, no Git repository. The active file contains
1,000 records (95,002 bytes) or 300,000 records (28,500,002 bytes, indexed
JSON with line highlighting). Autosave runs after 250 ms. Word wrap is off.
The tree cases open the parent folder after the initial document.
The benchmark uses background actions and CPU frame construction. It does
not measure display latency or foreground scrolling.

## Findings

- With 50 tabs and the tree open, median typing time fell from 1.07 to
  0.34 ms. Without the tree it fell from 0.70 to 0.31 ms. Each trial
  averages 20 single-character inserts including CPU frame construction.
- A separate 1 ms sample during 1,500 insert/backspace pairs caught
  687 of 1,686 main-thread samples at the change handler calling updateTabs.
  This included path resolution for project membership and repeated title
  comparisons. With autosave, the visible dirty dot stayed off even when the
  buffer changed. Compare the same display state on both sides and count
  duplicate titles once per refresh. The stress loop took 3,502 ms before
  and 656 ms after in one sampled pair. The faster run finished well before
  sampling ended, so sample percentages are not directly comparable.
- Memory immediately after activity overstates retention. In a separate
  one-file run vmmap showed 55.5 MiB before editing, 246.6 MiB after 1.1 s
  and 68.0 MiB four seconds later. The malloc region stayed at 27.5 MiB
  across the latter two readings while graphics mappings shrank.
- Switching 50 tabs in a project still takes about 170 ms as a synchronous
  batch. Profile state serialization, path resolution and editor reattachment
  separately before changing that path. The scripted 650 ms settling window
  overlaps delayed suspension of inactive tabs. It cannot establish idle CPU.

## Reading the CSVs

Times are milliseconds. open_ms covers additional opens after the first
document. cpu_ready is cumulative process CPU through the next 1.6 s wait.
MiB is physical footprint after another 650 ms. settle_cpu covers that
window. switch_ms and switch_cpu cover a sweep through all 50 tabs when
present. switched_MiB follows a 450 ms pause. Search is a full absent
literal scan. Post CPU covers 1.1 s after edits, including autosave.
end_MiB and peak_MiB precede the test harness dump. CPU is sampled from
the parent on receipt of each marker and excludes subprocesses.

## Gigabyte documents

[Large file measurements](large-files.csv) cover the Release integration
app on the same machine with streaming saves and Light indexing enabled.
Run `python3 scripts/benchmark/large-files.py` to repeat the eight cases.
See [testing](../../testing.md#large-json-jsonl-and-yaml) for the fixture
layout and memory counters. The samples predate the final per-frame guard
for long JSON records. No record in this workload reaches the guard.

A 1,000,000,000-byte file contains about four million short records.
Opening, editing the last record, and autosaving peaked at 1,419 to
1,427 MiB. All saved hashes matched. First-frame times include process
startup. JSON at 500 MB ran first and reached 363 ms. With only one
observation per case, this run cannot establish a format-specific delay.

## Empty window footprint

Five fresh Release processes per state on the same Mac, with one on-screen window, default user session data replaced by an empty temporary state, and no open folder. The same debug driver verified each state, with no screenshot capture. The untitled case invoked New File. The on-disk case opened a zero-byte plain-text file outside a repository. The binary SHA-256 was `90546428224be997e1e9c4609b36b81637336484d28e7919736d544a4e3b0fc1`.

The sampler read the app’s physical footprint at 5, 8 and 11 seconds from launch. Each run had a single process. The table uses the last observation from each run and excludes WindowServer. [All 45 samples](empty-footprint.csv)

| Open window | Median at 11 s (MiB) | Range (MiB) |
|---|---:|---:|
| Welcome screen | 38.6 | 38.4–39.0 |
| New untitled document | 58.0 | 53.9–74.3 |
| Empty text file on disk | 53.9 | 53.6–74.4 |

## Ten-line YAML project

Apple M5 Max, 128 GB, macOS 27.2.1. Each trial started a separate application process and copied the [142-byte fixture](../../../scripts/benchmark/fixtures/yaml-project/config.yaml) to a fresh folder outside Git. Editors received the folder and the document. Modest opened the folder first, then its debug driver opened the file and verified YAML mode and the visible tree. Other editors were checked by document window title. Apple TextEdit opened only the file. The driver used application launch arguments and actions throughout.

Modest used the same Release binary as the empty-window series, with temporary session state and the local display preferences. Sublime Text used a temporary home. Zed and VS Code used temporary user data. VS Code used an empty user extensions directory, with updates and telemetry disabled. IntelliJ IDEA used a temporary configuration, empty index cache and a trusted copy of the fixture folder. Editora ran as a new instance with session restore disabled. TextEdit used a new instance. OS caches were warm.

The sampler summed macOS `ri_phys_footprint` for the launched process and its descendants at 5, 10 and 15 seconds after verifying the document. It excludes WindowServer and other processes outside that tree. The [comparison table](../../editor-comparison.md#memory-with-a-ten-line-yaml-file) uses the median and range of the last sample from three successful launches per editor. These are first-open measurements with a fixed observation time. Later idle memory can differ. [All 63 samples](yaml-project.csv)
