# Mac editor benchmarks

The full replay runs the six-editor comparison before the Modest diagnostics. It measures document-title latency, time to confirmed idle, CPU, peak memory and memory at idle on eight inputs. To run just that comparison from the repository root:

```sh
python3 scripts/benchmark/fixtures/unpack.py output/editor-v1
python3 scripts/benchmark/editor-matrix.py output/editor-v1 output/editor-matrix.csv
python3 scripts/benchmark/editor-charts.py output/editor-matrix.csv docs/performance/2026-12-13/yaml-project.csv docs/images
```

## Historical startup and frame protocol

Run from a logged-in macOS desktop with Python 3.9+ and the Xcode command line tools. The terminal needs Screen Recording access to read other processes’ window titles. The watcher queries window metadata and saves no screenshots.

```sh
python3 scripts/benchmark-editors.py
```

By default the runner uses the installed Modest, Editora, Sublime Text and Zed bundles in `/Applications`. To test a release build and select its competitors:

```sh
python3 scripts/benchmark-editors.py --runs 10 \
  --app Modest=build/Build/Products/Release/Modest.app \
  --app 'Sublime=/Applications/Sublime Text.app'
```

Sublime Text starts with a separate instance and a temporary home directory. Its benchmark profile has session restore and update checks disabled and is reused across rounds. Your normal editor can stay open. Only processes started by the runner are stopped.

Each run generates TXT, JSON and 710-line Markdown fixtures. The report directory contains the offline HTML charts, individual measurements in CSV, the input files, and machine and binary identifiers. A missing window title or frame marker is reported as an error. A nonzero exit status indicates an incomplete requested measurement. Use `--output PATH` for a new report directory.

The cross-editor test follows Editora’s published launch-to-window-title method. The additional Modest-only test uses the app’s frame submission marker. The Markdown fixture is generated locally. Treat the published figures from another machine as context and use the same local run for editor comparisons. [Editora comparison](https://editora-project.dev/compare/) · [Apple launch metric](https://developer.apple.com/documentation/xctest/xctapplicationlaunchmetric)

See [How we measure editor performance](../../docs/performance.md) for the archived report, budgets and diagnostic commands.

## Replay the frozen suite

Use a Release build, a visible desktop, the same power source and display settings, warm filesystem caches and a quiet Mac. Use local storage to avoid network latency. Allow a few GiB of temporary space. Run these commands from the repository root, one benchmark at a time.

```sh
scripts/benchmark/replay.sh
# Or select a different build
APP=build/Build/Products/Release/Modest.app scripts/benchmark/replay.sh
```

The default is /Applications/Modest.app. The runner verifies [corpus v1](fixtures/README.md), compiles helpers, measures Modest and removes temporary fixtures on exit. Each run prints a fresh output/bench-lab.* path. Only trust a run ending in `Complete`. Record the app hash from startup/environment.json, the source revision, power and corpus. The Git revision in corpus.txt describes the checkout and can differ from an installed app. Use `--private` only on the measurement Mac to repeat the real JSONL workload.

- startup contains the five-round title and frame reports. opening contains four rounds per large file, including process-tree CPU and physical footprint.
- internal.csv measures 10 × 20 EOF edits. input-1ms.csv is a five-run diagnostic with a shorter initial parse budget.
- cycles, small and seven have 250 ms process footprint samples in .txt and lifecycle markers in .log. They cover two open/close cycles, 24 small tabs and seven large tabs with a return to a small Swift document and back.
- read-* logs include 20 frame preparations, 100 jumps, 100 smooth steps and three absent ASCII searches per file. Check that the whole-file marker precedes the benchmark. queries-* covers seven queries with three trials each on the two largest sessions.
- See the [December 12 results](../../docs/performance/2026-12-12/README.md) for units, aggregation windows and historical experiments.

### Compare editors and run individual probes

Use the portable inputs below. The third-party applications are separate local installations. Adjust the Editora path or omit its argument if unavailable. The opening comparison uses Zed and Sublime Text in /Applications. Pass `--modest-only` to skip both.

```sh
mkdir -p output
lab=$(mktemp -d "$PWD/output/bench-lab.XXXXXX")
app=/Applications/Modest.app
f="$lab/fixtures"
python3 scripts/benchmark/fixtures/unpack.py "$f"
python3 scripts/benchmark-editors.py --fixtures "$f/startup" --runs 5 --output "$lab/startup" \
  --app "Modest=$app" --app 'Sublime=/Applications/Sublime Text.app' \
  --app Zed=/Applications/Zed.app --app Editora=output/editora-lab/Editora.app
python3 scripts/benchmark/opening.py "$f/opening/sqlite3.c" "$lab/opening" --xml "$f/opening/records.xml" --app "$app"
xcrun swiftc -O scripts/tree-memory/tabs.swift -o "$lab/tabs"
"$lab/tabs" "$app" --read "$f/sessions/01.jsonl"
"$lab/tabs" "$app" --tabs "$f"/sessions/*.jsonl
"$lab/tabs" "$app" --small "$f/small"
"$lab/tabs" "$app" "$f/tabs/large.json"
```

To probe the upper JSON threshold, join three copies with one extra LF between copies. This gives 635.3 MiB. A fourth copy crosses the 640 MiB guard.

```sh
src="$f/sessions/01.jsonl"
{ cat "$src"; printf '\n'; cat "$src"; printf '\n'; cat "$src"; } > "$lab/triple.jsonl"
"$lab/tabs" "$app" --read "$lab/triple.jsonl"
```

### Buffer correctness and grammar costs

Use the project’s pinned Vendor directory populated by scripts/fetch-grammars.sh during project generation. Use bash or zsh for brace expansion.

```sh
xcrun swiftc -O Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/index.swift -o "$lab/index-tests"
"$lab/index-tests"
for probe in harness survey walk; do
  xcrun clang -O2 -DLANG_FN=tree_sitter_json -I Vendor/tree-sitter/lib/include -I Vendor/tree-sitter/lib/src \
    Vendor/tree-sitter/lib/src/lib.c Vendor/tree-sitter-json/src/parser.c scripts/tree-memory/"$probe".c -o "$lab/$probe"
  "$lab/$probe" "$f/tabs/large.json"
done
"$lab/harness" "$f/tabs/large.json" utf16
```

These probes force a full tree regardless of editor thresholds. For another language change LANG_FN and supply its parser and scanner to survey. Hidden-node totals estimate potential savings. Verify with a regenerated grammar and the same file before claiming a reduction.

### Isolate mapping from indexing

Use the lab and portable fixtures from the individual probes above on local APFS. Each invocation starts a new process. Both paths build the same UTF-8 line index. The read path uses the production reader. The map path reproduces the former APFS clone and mapping strategy and fails if cloning is unavailable.

```sh
xcrun swiftc -O Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/mapping.swift -o "$lab/mapping"
{
  echo mode,lines,read_ms,total_ms,footprint_MiB,resident_MiB
  for mode in map read read map map read read map map read; do
    "$lab/mapping" "$mode" "$f/sessions/01.jsonl"
  done
} > "$lab/mapping.csv"
```

### Apple Silicon indexing and search

Use the lab and fixtures from the individual probes above. For exact local replay substitute the private corpus at extraction. Compile with optimization and record the chip, logical CPU count, power and revision.

```sh
for probe in index-bench query-bench; do
  xcrun swiftc -O Sources/{TextBuffer,Encoding,Search}.swift "scripts/tree-memory/$probe.swift" -o "$lab/$probe"
done
for file in "$f"/sessions/0{1,2}.jsonl "$f"/synthetic/{big.jsonl,big.log} "$f/tabs/large.json"; do
  "$lab/index-bench" "$file" > "$lab/${file##*/}-index.csv"
done
for file in "$f"/sessions/0{1,2}.jsonl; do
  "$lab/query-bench" "$file" > "$lab/${file##*/}-search.csv"
done
```

The index sweep reads once and measures three passes per requested partition count, reversing order on the middle pass. Partitions ending in the same record coalesce. The search probe runs after indexing. For app latency alternate the two Release builds with `tabs --read` on 01.jsonl and the triple fixture above. Separate warmup and keep all trials. Use the [December 12 results](../../docs/performance/2026-12-12/README.md#apple-silicon) as a reference.

### Choosing when to parallelize

Use the verified fixture directory and lab above. Save the two Release builds under different paths before running. For local original sessions use the private corpus and keep output local. A full app sweep launches 64 fresh processes. Allow room for a temporary 1 GiB session.

```sh
xcrun swiftc -O Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/index-cost.swift -o "$lab/index-cost"
python3 -B scripts/benchmark/index-cost.py "$f" "$lab/index-cost" > "$lab/cost.csv"
python3 -B scripts/benchmark/index-open.py "$f" /Applications/Modest.app \
  build/Build/Products/Release/Modest.app > "$lab/open.csv"
```

The cost sweep forces an index even at 1 MiB to measure overhead. Each row is a fresh process. The timer starts after reading the bytes. CPU sums user and system time across threads. Peak delta subtracts the footprint just before indexing from the process lifetime maximum after indexing, so earlier loading peaks can contribute. Use `--counts 0` for the production policy. Scaled inputs repeat complete records from session 01 until the target is reached. The bytes column gives the actual size.

The app sweep uses normal size checks. Build 0 is the first argument and build 1 the second. Exclude run 0 for each file and build. Process CPU includes startup and shutdown. A blank whole-file field means the editor loaded synchronously. See the [cost and latency results](../../docs/performance/2026-12-12/README.md#choosing-the-indexing-policy).

### Exact threshold sweep

Use the current Release build with the `profile` benchmark hook. Run separately from the other benchmarks on local storage. From the repository root run

```sh
mkdir -p output
lab=$(mktemp -d "$PWD/output/threshold-lab.XXXXXX")
python3 scripts/benchmark/boundaries.py > "$lab/boundaries.csv"
python3 scripts/benchmark/boundaries.py --runs 1 --sizes 0.09375 28 212 1024 --close-wait 3500 > "$lab/settled.csv"
python3 scripts/benchmark/boundaries.py --retention > "$lab/retention.csv"
```

By default the sweep warms up once, then starts three processes per file. Use `--app PATH` to select another build. `--sizes 8 64` tests only those thresholds, one byte below, exactly at and one byte above each. Other sizes are single points in MiB. The runner generates the exact ASCII bytes in temporary storage, records their SHA-256 and removes them. XML exercises the 32 MiB policy. The other cases use JSON. The 2.5 MiB threshold corresponds to 2,621,440 UTF-16 units only for this ASCII corpus. Use the private replay separately to test real JSONL.

The three profile checkpoints sample physical footprint before read probes, immediately afterwards and after closing the tab. Peak is the lifetime maximum through the second checkpoint. Retention mode checks nominal delays of 0.5, 3.5 and 10 seconds after closing a 1 GiB JSON, including a control without read probes. The later-open case uses normal preferences with a fresh state file. See [measurements and limitations](../../docs/performance/2026-12-12/thresholds/README.md).

### Large-buffer release regression

Run `python3 scripts/benchmark/boundaries.py --check-release > "$lab/release.csv"` with the installed Release app. This runs the three 1 GiB retention cases and fails if any process sheds less than 768 MiB between the pre-close and final samples. The margin allows for unrelated process resources. Keep `--retention` for recording a baseline without enforcing that threshold. [Before and after](../../docs/performance/2026-12-12/thresholds/README.md#returning-the-input-buffer-after-close)

## Idle CPU and threads

Run on a quiet, unlocked Mac. The full run switches focus and hides each test instance. Leave the keyboard and mouse alone until it finishes. To skip activation requests, append `--background-only`. Use `--foreground-only` to measure just the active application. The runner checks application activation and hidden state every second and exits on a mismatch. Discard interrupted runs.

```sh
mkdir -p output
lab=$(mktemp -d "$PWD/output/idle-lab.XXXXXX")
python3 scripts/benchmark/fixtures/unpack.py "$lab/fixtures"
xcrun swiftc -O scripts/benchmark/idle.swift -o "$lab/idle"
"$lab/idle" /Applications/Modest.app "$lab/fixtures/startup" 10 > "$lab/idle.csv"
```

The duration is seconds per state. After it, optionally specify `one` (config.json), `two` (notes.txt then config.json), or `empty` (no document arguments). Each scenario uses a fresh process, temporary state and copies of the v1 fixtures. The helper terminates only its own child. Use the same display and window size across builds. See [measurements and units](../../docs/performance/2026-12-12/idle/README.md).

## Small documents and retained memory

Run `scripts/benchmark/small.sh` from a logged-in macOS desktop with the vendored parsers, Xcode tools, Python 3.9+, and permission to inspect the test process with `vmmap` and `heap`. Set `APP` to override /Applications/Modest.app. Keep the executable and source checkout aligned. The buffer and parser probes compile from local sources. The script prints a new output directory and finishes with `Complete`.

The generator writes nine exact-size ASCII inputs under files/. It creates fresh temporary copies for the editor so Git and saved session state do not affect the results. The TXT control changes only the first byte of the JSON array to defeat automatic language detection. Kotlin consists of short generated functions. Use the same display, window size and preferences across runs. Allow several minutes. See [December results and metric definitions](../../docs/performance/2026-12-12/small/README.md).

To stress parser teardown independently, run `python3 -B scripts/benchmark/close-tabs.py /Applications/Modest.app --runs 10`. Each fresh process opens eight generated 500 KiB Kotlin files, waits for suspension and closes the tabs in a burst. The probe requires seven suspensions, seven resumptions, an empty editor and normal process exit.

The small suite also checks suspension round trips in suspend.swift and writes suspend.csv. To compare the process footprint of 24 tabs, run `python3 -B scripts/benchmark/many-tabs.py OLD.app NEW.app > many.csv` with two Release builds. The order is old, new, new, old. Compare the final return to the first tab in each process. A snapshot during a transient graphics allocation can be much larger than the steady footprint.

## Indexed search and save preparation

```sh
mkdir -p build
xcrun swiftc -O -whole-module-optimization Sources/{TextBuffer,Encoding,Search}.swift \
    scripts/tree-memory/edit-cost.swift -o build/edit-cost
build/edit-cost > build/edit-cost.csv
```

The probe generates 432,000 ASCII log records (about 32 MiB), edits one line in the middle and checks the encoded bytes and match counts outside the timed sections. Each operation has one warm-up and ten recorded trials. Compare medians across alternating runs of both builds. The encode time excludes disk I/O. The literal and whole-word misses scan the entire file. The frequent whole-word query stops at the editor's match limit.

## Line storage and incremental wrapping

From the repository root, run the isolated Swift benchmark with optimizations.

```sh
mkdir -p build
swiftc -O Sources/TextBuffer.swift Sources/Wrap.swift scripts/benchmark/line-blocks.swift -o build/line-blocks
build/line-blocks
```

The benchmark uses 200,000 native UTF-16 lines and 1,000,000 indexed UTF-8 lines.
Each result is the median of 51 samples after three warmups. Text edits exclude
layout, parsing and drawing. The snapshot case keeps a copy of the pre-edit
line collection alive during each write. The layout tests time only the update
after the text has changed. Reflow changes the height of the first line at a
fixed width of 100 columns. Splitting a line also rebuilds the block index.

The editor rebuilds the full layout when the available width changes, an edit
opens a fold, or Markdown formatting can affect other lines.
