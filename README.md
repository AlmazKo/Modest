# Modest

**A fast, native text editor for Mac. Free and open source.** Open a note from Finder and fix a typo. Open a huge log and jump straight to the line you need. When the answer is in another file, open the surrounding folder and keep going.

Modest brings the simplicity of Sublime Text to a Mac editor with a few familiar moves from IntelliJ IDEA. Say a coding agent has just edited your project. Pick a changed file in the sidebar, click a mark beside a line to see the previous version, then follow a method call to its declaration. Press **Back** and you’re right where you can make the fix.

![TrailNotes open with three tabs, a file tree, a folded JSON object and Git change markers](docs/images/folder.png)

*Reviewing a settings change in TrailNotes. Blue gutter marks show the edited lines. The red underline flags a trailing comma.*

## Install on macOS 26 or later

```sh
brew install --cask AlmazKo/tap/modest
```

You can also [download the signed universal DMG](https://github.com/AlmazKo/Modest/releases/download/v0.1/Modest-0.1.dmg) and drag Modest to Applications.

## A few everyday edits

**CSV and TSV tables.** Select the distances for four hikes to see their total and average in the status bar. Edit a cell in place to update the file.

[![Four selected distances in a CSV table, with a sum of 30.8 km and an average of 7.7 km in the status bar.](docs/images/csv-table.png)](docs/images/csv-table.png)

| | |
|---|---|
| **Quick YAML edit**<br>[![Set the preview server port to 8080 in a single-file window.](docs/images/single-file.png)](docs/images/single-file.png)<br>Set the preview server port to 8080 in a single-file window. | **Large C file**<br>[![Jump to line 120,000 of SQLite with the minimap and status bar visible.](docs/images/large-file.png)](docs/images/large-file.png)<br>Jump to line 120,000 of SQLite with the minimap and status bar visible. |
| **TypeScript**<br>[![Filter a typed list of trails by distance and sort the results.](docs/images/typescript.png)](docs/images/typescript.png)<br>Filter a typed list of trails by distance and sort the results. | **Rust**<br>[![Calculate elevation gain from successive samples and check it with a unit test.](docs/images/rust.png)](docs/images/rust.png)<br>Calculate elevation gain from successive samples and check it with a unit test. |
| **SQL**<br>[![Join trails to trip reports and sort by the most recent visit.](docs/images/sql.png)](docs/images/sql.png)<br>Join trails to trip reports and sort by the most recent visit. | **Markdown**<br>[![Read a trail guide with a route table and highlighted TypeScript in light mode.](docs/images/markdown.png)](docs/images/markdown.png)<br>Read a trail guide with a route table and highlighted TypeScript in light mode. |

## Folder scopes

A **scope** is a lightweight alternative to a project. Any folder can be your focus. Make a module the root of the sidebar and both **Go to File** (⇧⌘O) and **Find in Files** (⇧⌘F) search just that module. Move up to the repository root to widen the search again. If you often return to a folder, right-click its name and choose **Add to Scopes**. The star menu above the sidebar lets you switch between saved folders, even across repositories.

## Editing and navigation

- **Browse changes as you read.** Git marks changed files in the tree and changed lines in the gutter. Click a line marker to see what was there at HEAD.
- **Move through code with the keyboard.** Jump to a declaration, return to your last edit, or expand a selection to the enclosing expression. Use multiple carets to edit repeated text in one pass.
- **Read Markdown as a formatted page.** Use the heading outline to jump between sections, read tables and highlighted code blocks, then switch to source to make an edit.
- **Keep the window tidy.** Arrow through files in the sidebar to reuse a single preview tab. Start editing or double-click to keep a file open.

## Performance on macOS

![Time to open the small text file in six Mac editors](docs/images/startup.svg)

![Memory with a ten-line YAML project in six Mac editors](docs/images/editors-yaml-project.svg)

![Memory after opening 100 MB of XML in six Mac editors](docs/images/memory.svg)

On an M5 Max, the median time from launch to the small text file’s name appearing in the window title was **152 ms for Modest and 361 ms for Sublime Text**. Modest used **66.1 MiB** with a folder and its ten-line YAML file open. The folder series sampled memory after 15 seconds. The XML series sampled when the process tree reached one second of low CPU activity. [Eight file workloads, five metrics, charts and raw trials](docs/performance/2026-12-13/editor-matrix.md)

## Where Modest draws the line

Modest stays focused on classic text editing and syntax highlighting. Folder navigation works without a project file or a repository-wide symbol index. Builds, debugging and agent conversations live in the tools you already use.

## Where Modest is headed

Development focuses on faster startup, smoother scrolling in large files, and lower memory use across tabs. The benchmark suite tracks launch time and memory use across six Mac editors.

Run opens the current script in your terminal. Build configuration and debugging remain in external tools.

## Build from source

Use macOS 26 or later, Xcode with the macOS SDK and Metal Toolchain, Git and XcodeGen. From the repository root, run:

```sh
xcodegen generate
xcodebuild -project Modest.xcodeproj -scheme Modest -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Modest.app
```

Project generation downloads pinned tree-sitter dependencies on first use. The default development build targets Apple Silicon and uses ad hoc signing.

<details>
<summary>Preparing a GitHub release and Homebrew cask</summary>

The release script builds a universal Developer ID app and a versioned DMG. Set the version in `project.yml` before building. Set `MODEST_SIGN_ID` to select a signing identity and `MODEST_NOTARY_PROFILE` to the name of the notarytool credentials in your keychain.

| Command | Result |
|---|---|
| `./release.sh prepare` | Build and sign Modest for Apple Silicon and Intel. |
| `./release.sh notarize-app` | Submit the app to Apple, staple its ticket and verify it with Gatekeeper. |
| `./release.sh package` | Package the app in a signed `build/distribution/Modest-<version>.dmg`. |
| `./release.sh notarize-dmg` | Submit the DMG to Apple and staple its ticket. |
| `./release.sh cask` | Verify the DMG and bundled app, then generate `build/distribution/Casks/modest.rb` with the final SHA-256. |

For publication, attach that exact DMG to the `v<version>` GitHub release in `AlmazKo/Modest` and copy the generated cask to `Casks/modest.rb` in `AlmazKo/homebrew-tap`. Once both are published, the install command is `brew install --cask AlmazKo/tap/modest`.

</details>

## License

Modest is licensed under the [MIT License](LICENSE). The [third-party notices](Resources/ThirdPartyNotices.txt) list the licenses for the bundled parser runtime and grammars.
