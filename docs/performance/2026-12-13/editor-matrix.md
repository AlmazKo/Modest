# Six Mac editors on eight local files

Each editor started as a fresh process three times per file on an Apple M5 Max with 128 GB RAM and macOS 27.2.1. The graphs show medians. Each panel starts at zero and scales to its largest value. [Individual trials](editor-matrix.csv) · [Tested builds](editor-builds.json) · [Frozen fixtures](../../../scripts/benchmark/fixtures/README.md)

Modest 0.1, TextEdit 1.21, Zed 1.32.0, Sublime Text 4215, VS Code 1.150.0 and IntelliJ IDEA 2026.3.1 ran sequentially, with editor order rotated between rounds. Each received a private copy outside Git. IDEA opened the containing project and file with an empty index cache. TextEdit used a new instance through NSWorkspace and displayed the XML as text. Syntax highlighting, validation and indexing differ across editors. The other editors received the file on the command line. Modest used installed preferences and isolated document state. Zed, Sublime and VS Code used temporary profiles.

Title time starts at the launch request and ends when the sampler first observes the target filename in a window owned by the new process. Polling includes off-screen windows and does not establish when pixels appeared. TextEdit launch includes the NSWorkspace helper. The sampler watches the editor and its descendants. Idle is confirmed after the title appears and a full second passes with CPU below 10% of one core, checked every 100 ms. Later background work can still occur.

CPU is cumulative for processes still present at the endpoint. Memory is the sum of physical footprints. Peak is the largest observed sum, sampled about every 10 ms after the observer attaches. WindowServer is excluded. Other workloads were active on this shared Mac, including a build during the second round. Small timing differences may reflect system load. Each run has a 45-second measurement limit. Only successful trials contribute to the displayed medians. An asterisk marks a chart entry with fewer than three completed trials. Counts appear in the tables. The CSV retains all outcomes.

## Time to document title

![Time to document title for six editors on eight files](../../images/editors-title_ms.svg)

| File (ms) | Modest | TextEdit | Zed | Sublime Text | VS Code | IntelliJ IDEA |
|---|---:|---:|---:|---:|---:|---:|
| empty.txt | 183.6 | 394.2 | 454.9 | 516.2 | 1,588.6 | 6,103.3 |
| config.yaml | 194.7 | 345.2 | 446.0 | 595.5 | 2,541.5 | 8,537.4 |
| notes.txt | 151.8 | 323.3 | 240.2 | 361.1 | 1,024.7 | 3,042.3 |
| config.json | 167.0 | 283.5 | 246.1 | 361.1 | 1,028.3 | 2,881.0 |
| reference.md | 215.5 | 302.0 | 374.5 | 468.1 | 1,363.7 | 5,401.5 |
| mixed.md | 141.9 | 290.0 | 228.9 | 350.8 | 1,034.3 | 3,083.5 |
| sqlite3.c | 184.0 | 588.9 | 532.4 | 510.6 | 1,730.9 | 15,491.8 (1/3) |
| records.xml | 177.0 | 721.8 | 681.5 | 471.6 | 1,903.3 | 4,448.1 |

## Time to confirmed idle

![Time to confirmed idle for six editors on eight files](../../images/editors-idle_confirmed_s.svg)

| File (s) | Modest | TextEdit | Zed | Sublime Text | VS Code | IntelliJ IDEA |
|---|---:|---:|---:|---:|---:|---:|
| empty.txt | 1.35 | 1.55 | 3.17 | 2.74 | 8.52 | 19.63 |
| config.yaml | 1.34 | 2.40 | 5.17 | 2.67 | 9.24 | 31.52 |
| notes.txt | 1.22 | 2.31 | 2.71 | 2.51 | 7.24 | 19.97 |
| config.json | 1.27 | 2.34 | 6.77 | 1.87 | 5.96 | 12.36 |
| reference.md | 1.43 | 1.44 | 1.76 | 2.20 | 9.39 | 20.51 |
| mixed.md | 1.23 | 2.33 | 3.37 | 2.62 | 7.64 | 19.64 |
| sqlite3.c | 2.40 | 2.69 | 3.17 | 2.40 | 16.29 | 43.42 (1/3) |
| records.xml | 1.44 | 2.76 | 5.22 | 3.04 | 7.42 | 17.44 |

## Process-tree CPU time

![Process-tree CPU time for six editors on eight files](../../images/editors-cpu_s.svg)

| File (s) | Modest | TextEdit | Zed | Sublime Text | VS Code | IntelliJ IDEA |
|---|---:|---:|---:|---:|---:|---:|
| empty.txt | 0.25 | 0.31 | 0.80 | 1.27 | 7.66 | 138.93 |
| config.yaml | 0.25 | 0.26 | 1.38 | 1.39 | 11.15 | 149.81 |
| notes.txt | 0.18 | 0.21 | 0.45 | 0.83 | 5.73 | 97.09 |
| config.json | 0.17 | 0.22 | 1.10 | 0.87 | 5.93 | 91.21 |
| reference.md | 0.24 | 0.22 | 0.73 | 1.11 | 7.71 | 131.86 |
| mixed.md | 0.30 | 0.20 | 1.04 | 1.07 | 6.73 | 98.16 |
| sqlite3.c | 1.15 | 0.33 | 2.87 | 1.96 | 13.38 | 167.46 (1/3) |
| records.xml | 0.45 | 0.60 | 4.32 | 2.65 | 8.36 | 122.81 |

## Memory at confirmed idle

![Memory at confirmed idle for six editors on eight files](../../images/editors-footprint_MiB.svg)

| File (MiB) | Modest | TextEdit | Zed | Sublime Text | VS Code | IntelliJ IDEA |
|---|---:|---:|---:|---:|---:|---:|
| empty.txt | 59.3 | 34.9 | 291.4 | 194.1 | 997.2 | 2,706.0 |
| config.yaml | 59.7 | 35.7 | 363.3 | 355.2 | 1,149.9 | 3,434.2 |
| notes.txt | 235.7 | 37.0 | 292.4 | 493.8 | 1,168.7 | 2,197.8 |
| config.json | 204.1 | 35.8 | 370.2 | 515.4 | 1,204.3 | 2,775.6 |
| reference.md | 75.0 | 36.1 | 348.4 | 532.6 | 1,229.9 | 2,597.1 |
| mixed.md | 290.6 | 35.9 | 355.5 | 526.0 | 1,345.9 | 2,486.7 |
| sqlite3.c | 435.1 | 46.4 | 515.2 | 560.2 | 1,270.1 | 2,349.9 (1/3) |
| records.xml | 400.9 | 132.6 | 575.7 | 676.2 | 1,365.1 | 2,087.7 |

## Peak sampled memory

![Peak sampled memory for six editors on eight files](../../images/editors-peak_MiB.svg)

| File (MiB) | Modest | TextEdit | Zed | Sublime Text | VS Code | IntelliJ IDEA |
|---|---:|---:|---:|---:|---:|---:|
| empty.txt | 234.6 | 35.0 | 295.8 | 514.1 | 1,379.6 | 3,025.7 |
| config.yaml | 237.1 | 35.7 | 363.4 | 519.2 | 1,592.0 | 3,794.2 |
| notes.txt | 236.1 | 37.0 | 297.6 | 516.6 | 1,472.5 | 3,435.6 |
| config.json | 236.1 | 35.8 | 370.2 | 518.9 | 1,603.8 | 3,158.5 |
| reference.md | 250.4 | 36.1 | 348.4 | 533.5 | 1,732.2 | 3,917.4 |
| mixed.md | 290.6 | 35.9 | 355.5 | 543.2 | 1,740.0 | 3,583.5 |
| sqlite3.c | 435.2 | 46.4 | 544.3 | 571.3 | 1,805.7 | 3,374.9 (1/3) |
| records.xml | 403.2 | 132.6 | 597.7 | 698.5 | 1,885.2 | 3,249.0 |

## Folder with a ten-line YAML file

![Memory after 15 seconds for six editors](../../images/editors-yaml-project.svg)

The folder series samples memory 15 seconds after the document appears. TextEdit opens the document alone. [Folder test conditions](README.md#ten-line-yaml-project) · [Individual samples](yaml-project.csv)
