# Modest and other Mac editors

[Six-editor benchmark with charts for launch time, CPU and memory](performance/2026-12-13/editor-matrix.md)

Modest is a free, open-source editor for macOS. Sublime Text is our reference for opening a file and getting straight to work. Modest adds folder scopes, Git changes in the gutter, and keyboard navigation familiar to IntelliJ IDEA users. The interface uses AppKit and the text renderer uses Metal.

## Feature matrix

Sublime Text, Visual Studio Code and Zed are the primary comparisons for someone choosing a graphical code editor on a Mac. Apple TextEdit is the built-in reference for opening a single document. IntelliJ IDEA is included for its editing and navigation conventions. The selection reflects these use cases rather than a measured market-share ranking.

| Everyday workflow | Modest | Sublime Text | VS Code | Zed | TextEdit | IntelliJ IDEA |
|---|---|---|---|---|---|---|
| Edit a plain-text file | Yes | Yes | Yes | Yes | Yes | Yes (LightEdit) |
| Browse a folder in a file tree | Yes | Yes | Yes | Yes | No | Yes |
| Edit several locations with multiple carets | Yes | Yes | Yes | Yes | No | Yes |
| See Git line changes in the gutter | Yes, vs. HEAD | Yes | Yes | Yes | No | Yes |
| Navigate to a code declaration | Syntax-based lookup | Symbol index | Language support | Language server | No | Language support |
| Read Markdown documents | Rendered page with tables, highlighted code and a heading outline | Syntax highlighting | Highlighting and preview | Highlighting and preview | Plain text | Highlighting and preview |
| Launch a debugger inside the editor | Outside scope | Add-on | Yes | Yes | No | Yes |

The Git row covers visible change markers. Editors can use different comparison baselines. Declaration lookup depends on the language and available tooling.

## Historical launch measurements (December 11)

On the test Mac, Modest showed a window titled with the requested text file in **108 ms**, compared with **273 ms** for Sublime Text. The table gives median milliseconds from launching the executable to observing that window. Each trial started a fresh process with warm filesystem caches. A window title can appear before the document text reaches the screen.

| Editor and tested build | Plain text (1,599 B) | JSON (935 B) | Markdown (710 lines) |
|---|---:|---:|---:|
| Modest 0.1 | 107.8 | 106.8 | 107.2 |
| Sublime Text 4215 | 273.0 | 282.5 | 274.7 |
| Zed 1.32.0 | 278.5 | 284.4 | 274.7 |

December 11, 2026. Apple M5 Max, 128 GB, macOS 27.2.1, on battery. Five measured trials per editor and file after one warm-up, with rotating editor order. The results describe those builds. The archive also includes Editora. VS Code, TextEdit and IntelliJ IDEA have no local timings in this series. [Raw launch times](performance/2026-12-11/samples.csv) · [Environment and binary hashes](performance/2026-12-11/environment.json)

## Memory with a ten-line YAML file

Each editor opened a fresh copy of the same folder containing only `config.yaml` (142 bytes), outside a Git repository. TextEdit opened the document alone. The table shows the physical memory footprint of the application and its child processes 15 seconds after the document appeared, across three fresh launches per editor on the same Mac.

| Editor | Median at 15 s (MiB) | Range (MiB) | Launches |
|---|---:|---:|---:|
| Modest 0.1 | 66.1 | 65.4–66.9 | 3 |
| Sublime Text 4215 | 169.5 | 168.0–170.7 | 3 |
| Zed 1.32.0 | 135.9 | 135.8–142.3 | 3 |
| Visual Studio Code 1.150.0 | 1,191.3 | 1,112.8–1,350.9 | 3 |
| IntelliJ IDEA 2026.3.1 | 2,162.3 | 2,157.8–2,173.7 | 3 |
| Editora 0.22.0 | 495.9 | 494.5–508.4 | 3 |
| TextEdit 1.21 | 39.6 | 39.5–39.8 | 3 |

This fixed-time sample includes startup work still running at 15 seconds. [Fixture](../scripts/benchmark/fixtures/yaml-project/config.yaml) · [Test conditions and samples](performance/2026-12-13/README.md#ten-line-yaml-project)

## Historical large-file measurements (December 11–13)

Each cell gives the median of four opens. Memory is the physical footprint of the editor and its child processes in MiB. Peak is the highest sampled footprint in each run. Settled time measures how long the process tree takes to reach sustained low CPU usage.

| File | Editor | Settled footprint (MiB) | Peak (MiB) | Time to settle (s) |
|---|---|---:|---:|---:|
| 9 MB SQLite C source | Modest | 434 | 434 | 0.65 |
| | Sublime Text | 323.5 | 643.5 | 0.90 |
| | Zed | 335.5 | 538 | 1.40 |
| 100 MB XML | Modest | 318.5 | 400 | 0.38 |
|  | Sublime Text | 683.5 | 706 | 1.61 |
|  | Zed | 600.5 | 600.5 | 2.68 |

The C source trials are from December 11. The December 13 XML retest uses the same 100,000,021-byte fixture with Light indexing in Modest. It supports highlighting and folding and skips full syntax validation. [C source trials](performance/2026-12-11/opening.csv) · [XML trials](performance/2026-12-13/opening-xml.csv) · [Fixture and executable hashes](performance/2026-12-13/opening-xml-hashes.json)

## Product scope

| Status | Capabilities |
|---|---|
| Available | Single-file editing, folder browsing and saved scopes, Git status and line changes against HEAD, Markdown headings and highlighted code blocks, multiple carets, encoding selection, and configurable shortcuts |
| Benchmark coverage still missing | Comparable end-to-end keyboard-to-screen latency across editors. |
| Outside the current product scope | Build and run configurations, an integrated debugger, an extension marketplace, collaborative editing, and rich-text document layout |

## Additional Modest measurements

| Action | Median | Sample |
|---|---:|---|
| Open a file through macOS in a running Modest process, to document frame submission | 36.1 ms with tabs off, 44.4 ms with tabs on | [64 opens per setting](performance/2026-12-11/workspace.csv) |
| Open from Finder, from automated double-click to visible document text | 786 ms with Modest stopped, 85 ms with Modest running | [10 pairs](performance/2026-12-11/finder.csv) |
| Edit at the end of a large C file, measured inside the editor | 1.2 ms | [200 hook samples](performance/2026-12-11/internal.csv) |

The Finder observer waits for a screen region to match the settled text. The internal edit timer ends inside the application. Each answers a different question about what the user experiences. [Full methodology and reproduction commands](performance.md)
