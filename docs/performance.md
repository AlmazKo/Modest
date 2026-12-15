# How we measure editor performance on macOS

[Six-editor benchmark with charts for launch time, CPU and memory](performance/2026-12-13/editor-matrix.md)

[December 12 results and raw samples](performance/2026-12-12/README.md) · [Replay instructions](../scripts/benchmark/README.md#replay-the-frozen-suite) · [Frozen inputs](../scripts/benchmark/fixtures/README.md)

Our budgets for a small local file are about **100 ms from a stopped process** and **under 50 ms for another file in the running editor**. Always say what starts the clock and what stops it. A named window, a submitted document frame, and the text appearing in a captured screen frame can occur at different times.

[Open the December 11 comparison report with charts](performance/2026-12-11/report.html) · [Individual trials](performance/2026-12-11/samples.csv) · [Machine, versions and executable hashes](performance/2026-12-11/environment.json)

## Comparing editors

Start the executable directly with one file path. Poll the on-screen window list every 5 ms until a normal window **owned by the new PID** includes the file name in its title. This works across all four editors without instrumenting them. Each trial starts a fresh process. The filesystem and application caches are warm. This is a common repeat-open scenario, distinct from the first launch after installation or reboot.

Median times in milliseconds on one M5 Max, 128 GB, macOS 27.2.1, battery power, 1512 × 982 pt at 2×:

| Editor | TXT · 1,599 B | JSON · 935 B | Markdown · 710 lines |
|---|---:|---:|---:|
| Modest 0.1 | 107.8 | 106.8 | 107.2 |
| Sublime Text 4215 | 273.0 | 282.5 | 274.7 |
| Zed 1.32.0 | 278.5 | 284.4 | 274.7 |
| Editora 0.22.0 | 575.5 | 558.3 | 560.9 |

The harness creates the same three files for every editor, uses an isolated session/profile as described in the report, discards one warm-up per cell, and rotates editor order across five measured rounds. Charts show individual samples, median, range and nearest-rank P95. With five samples P95 is the maximum. Use more rounds to investigate changes of 20–30 ms. The Modest-only submission chart uses a separate series of processes. Subtracting its bars from the window bars would mix different trials.

The published reference is the editor vendor's [Editora comparison](https://editora-project.dev/compare/). We reproduced its document-title endpoint and Markdown line count using generated contents. Its hardware and file differ. Apple also defines [XCTApplicationLaunchMetric](https://developer.apple.com/documentation/xctest/xctapplicationlaunchmetric) for instrumented app tests. Our HTML contains local measurements using the title observer, with no claim of Apple certification.

On TXT, Sublime took 2.53× and Zed 2.58× as long as Modest to produce a titled window. In a separate seven-round audit the first large window and the matching title appeared in the same polling interval for all three editors. Modest overlaps file preparation, syntax work and graphics setup with window construction. Sublime's debug log and Zed's initialization code identify other startup work, including session setup in Sublime and settings, themes, fonts and language registration in Zed. The comparison does not assign the timing gap to individual subsystems, plugins or parsing. [Window audit](performance/2026-12-11/window-gap.csv) · [Zed 1.32.0 startup source](https://github.com/zed-industries/zed/blob/v1.32.0/crates/zed/src/main.rs)

## Modest launch and open budgets

| Start → endpoint | Trials | Median | P95 |
|---|---:|---:|---:|
| Direct executable → requested frame submitted, capture off | 32 | 87.6 ms | 95.4 ms |
| Direct executable → requested frame submitted, capture on | 32 | 96.2 ms | — |
| Direct executable → screen region matches settled text at 95% | 32 | 193.1 ms | 199.6 ms |
| NSWorkspace open → document frame, stopped, tabs off / on | 64 each | 199.0 / 194.3 ms | 210.6 / 212.4 ms |
| NSWorkspace open → document frame, running, tabs off / on | 64 each | 36.1 / 44.4 ms | 40.8 / 50.3 ms |

**Direct launch.** The observer starts its clock immediately before launching the executable with argv. Median cumulative milestones without capture were 8.4 ms at the main marker, 49.8 ms after acquiring NSApplication, 75.9 ms at window creation, 80.2 ms when configured, 81.4 ms when ordered front, and 87.6 ms after document frame submission and Core Animation flush. All 32 submissions met 100 ms. These are elapsed wall times, including stderr observation. In the captured cohort the median within-trial submission-to-visible gap was about 96 ms. ScreenCaptureKit observes the composited display and can affect timing. The cause of the entire gap is unresolved. [Control](performance/2026-12-11/terminal-control.csv) · [Capture](performance/2026-12-11/terminal-screen.csv)

**Opening through macOS.** NSWorkspace sends a file-open event. The probe waits for a submitted frame with the target buffer's line count, so a blank startup frame cannot satisfy the test. The series crossed tabs on/off with files inside/outside a repository and alternated TXT and JSON. This diagnostic ran with the screen locked and measures frame submission. For a running editor 64/64 trials with tabs off and 60/64 with tabs on met 50 ms. With tabs on, median delivery was 28.2 ms and work after receipt was 15.4 ms. Median file read was 0.1 ms. [Per-phase samples](performance/2026-12-11/workspace.csv)

**Finder.** In ten automated double-click pairs we measured from Finder's logged second mouse-up. On a stopped editor the medians were 199 ms to main, 397 ms to the initial frame, 577 ms to receipt of the file request, 612 ms to submission of the requested text, and 786 ms to a 95% screen match. Opening the second file in the running editor took 35, 54 and 85 ms to receipt, submission and screen match respectively. Both private-extension fixtures used the plain-text handler. No physical mouse was used. LaunchServices request to main was about 48 ms, including about 31 ms from spawn to main. In seven trials the Finder launch request followed the gesture marker by 137–159 ms, and in three it preceded that marker. These observations establish variability; they do not establish an artificial timer or a supported bypass. [Trials](performance/2026-12-11/finder.csv) · [Cumulative phases and intervals](performance/2026-12-11/cold-start-phases.csv) · [Pre-main breakdown](performance/2026-12-11/pre-main.csv)

## Which work actually got faster?

Commit `66c1832` starts syntax preparation while the window opens. We measured both the first frame and the first frame with the expected visible syntax colors to check for work merely shifted beyond the first frame. Across 20 alternating before/after pairs, Swift first-frame medians went from 79.3 to 74.2 ms and the first visibly highlighted Swift frame from 166.1 to 136.9 ms. Mixed Markdown went from 192.0 to 73.9 ms for the first frame and 257.8 to 151.9 ms for all four visible fenced samples. These historical A/B figures use the app trace. Another experiment suppressed a transient blank frame when creating a tab. Its roughly 2 ms local saving barely changed end-to-end warm opening (44.6 to 44.3 ms); it was not shipped. [Startup A/B](performance/2026-12-11/startup-ab.csv) · [Blank-frame A/B](performance/2026-12-11/empty-frame-ab.csv)

In the December 11 baseline, across four opens of a 100 MB XML fixture, Modest's median time to sustained idle was about 7.5 s with a 4,830 MiB footprint. The [December 13 retest](performance/2026-12-13/opening-xml.csv) measured 318.5 MiB with Light indexing on the same input. The sampler sums process-tree CPU and physical footprint; idle means one second below the busy threshold (10% of one core, checked every 100 ms). It does not measure when typing becomes possible. The internal EOF edit benchmark yielded a 1.2 ms median over 200 samples. Those timings cover the editor hook; an end-to-end keyboard-to-visible-pixel result is still outstanding. [XML](performance/2026-12-11/opening-xml.csv) · [9 MB SQLite C source](performance/2026-12-11/opening.csv) · [EOF typing samples](performance/2026-12-11/internal.csv)

## Reproduction

From the repository root on a logged-in Mac, generate the project with `xcodegen generate` if needed and build Release. Use a visible, unlocked desktop and grant the invoking terminal Screen Recording permission for title and pixel tests. Keep the display configuration, power source, fixture, editor versions and background load stable across comparisons.

```sh
xcodebuild -project Modest.xcodeproj -scheme Modest -configuration Release -derivedDataPath build build
python3 scripts/benchmark-editors.py --runs 5 --output output/editor-startup/repeat
python3 scripts/benchmark/timings.py terminal --runs 32 --output output/terminal-control.csv
```

The first command below builds a separate probe from local sources. It uses its own bundle identifier and state. Use a **new output directory** for each build. The NSWorkspace runner emits JSONL with a common monotonic clock. For the full matrix run two 16-pair blocks per combination, using a fresh fixture directory each time. Use a directory outside the repository for the outside runs. Use `defaults write app.modest.startup-probe tabs -bool true` for the tabs-on blocks. The analyzer reads files named `{outside,repo}-{0,1}-{block}.jsonl` and writes samples.csv alongside them.

```sh
lab="$PWD/output/perf-probe"
bash scripts/benchmark/probe/build.sh "$lab"
probe="$lab/build/Build/Products/Release/Modest.app"
defaults write app.modest.startup-probe tabs -bool false
"$lab/workspace" "$probe" "$lab/repo-fixtures" 16 > "$lab/repo-0-0.jsonl"
python3 scripts/benchmark/probe/phases.py "$lab"
```

For a screen run, choose a 240 × 120 pt region containing identifiable text that differs between fixtures and keep its location fixed. Start the recorder in another terminal **before** launching. In Terminal mode the harness samples the signature stream after all trials; keep the recorder running through the last trial. Use a fresh no-capture run as the control.

```sh
"$lab/frames" X Y > "$lab/frames.txt"
# In the measurement terminal:
python3 scripts/benchmark/timings.py terminal --runs 32 --frames "$lab/frames.txt" --output "$lab/terminal-screen.csv"
```

For Finder, register the probe with LaunchServices, confirm the two generated .modestbench files open in that probe, and quit it before measuring. Clear its isolated trace before collecting. Start the log stream in another terminal. Double-click First, then Second in Finder, at least a second apart. Quit only the probe after each pair and remove its isolated logs/state file before the next pair. Avoid other double-clicks. Stop logging after the last pair. Keep the machine awake between calibration and capture. The parser correlates Finder's continuous Mach timestamps with app uptime and requires one open callback per gesture. The screen matcher compares edge-count signatures against settled text across trials and flags missing matches.

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$probe"
: > "$lab/logs/trace"
python3 scripts/benchmark/timings.py clock > "$lab/clock.json"
/usr/bin/log stream --level debug --style ndjson --predicate 'process == "Finder" AND composedMessage CONTAINS "count:2 needed:2"' > "$lab/gestures"
# After the trials, with the recorder stopped:
python3 scripts/benchmark/timings.py finder --trace "$lab/logs/trace" --gestures "$lab/gestures" --clock "$lab/clock.json" --frames "$lab/frames.txt" --output "$lab/finder.csv"
```

Additional checks below accept the exact build and fixture you want to test. Record their hashes with the results. The window audit prints first-large-window and first-matching-title milliseconds from a single launch. The A/B runner measures first submission with alternating order and a discarded warm-up pair. For the historical highlighting test, apply [highlight.patch](../scripts/benchmark/probe/highlight.patch) to each disposable source checkout, rebuild both and add `--highlight`. Use the same Swift file for both builds, or the [mixed Markdown fixture](../scripts/benchmark/fixtures/mixed.md). The marker requires a non-default syntax kind for Swift or all four designated fenced lines for Markdown. For resource sampling, launch a dedicated editor process with a private profile.

```sh
xcrun swiftc -O scripts/benchmark/window.swift -o "$lab/window"
MODEST_STATE="$lab/audit-state" "$lab/window" --first-window /Applications/Modest.app/Contents/MacOS/Modest "$PWD/samples/sample.json"
python3 scripts/benchmark/compare-builds.py before.app after.app samples/sample.json > "$lab/ab.csv"
xcrun swiftc -O scripts/benchmark/resources.swift -o "$lab/resources"
python3 scripts/benchmark/fixtures/xml.py > "$lab/records.xml"
MODEST_STATE="$lab/resource-state" "$lab/resources" 120 /Applications/Modest.app/Contents/MacOS/Modest "$lab/records.xml"
python3 scripts/benchmark/input.py /Applications/Modest.app /path/to/sqlite3.c > "$lab/input.csv"
```

The archived large C input is the SQLite 3.50.4 amalgamation (sqlite3.c SHA-256 `e3f5d6901e7492af4a1fc8c4d745cae84c264942524c3fbfc02b82a5ca8818c8`). The EOF run used the separate [keypress fixture](https://github.com/hackermanai/keypress) (test_files/sqlite3.c SHA-256 `da6aa918c2728cd7adc105b85a5ed90fe623c17b75fabfa7315ca85fd93f29ac`).
