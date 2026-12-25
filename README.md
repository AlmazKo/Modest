# Modest

**A fast, native Mac editor and viewer, free for personal and commercial use.** From a ten-line config to a gigabyte log, Modest keeps the focus on the file. It’s open source, with an AppKit interface and Metal text rendering. Every feature is included.

**Coming from Sublime Text?** Keep the lightweight workflow and familiar key bindings. Modest also opens CSV and TSV files as editable tables and Markdown as a formatted page. These views are built in. In our small-file launch test, Modest opened faster than Sublime Text. [See the measurements below](#performance).

**Coming from IntelliJ IDEA?** Keep your editing habits when a task is too small to open a project. The IDEA keymap, Go to Declaration, and inline Git changes make an unfamiliar folder feel familiar. You can review a patch or make a quick fix without waiting for a project index.

![Modest with a folder open, several tabs, and Git changes visible](docs/images/folder.png)

## Install

Download the [DMG](https://github.com/AlmazKo/Modest/releases/latest) for Apple Silicon Macs running macOS 26 or later, or install with Homebrew.

```sh
brew install --cask AlmazKo/tap/modest
```

[See what’s new in Modest](CHANGELOG.md)

## From one file to a folder

Work in a single file or a whole repository. Any folder can be your **scope** for browsing, search, and Git changes. Save the folders you come back to and switch between them without setting up a project.

## Inspect files

- Preview local HTML as you edit. JavaScript is off by default, and the preview blocks network access.
- Browse SQLite databases in read-only mode. Filter rows, inspect table definitions and copy the SQL behind a result.
- Sort CSV, TSV and SQLite tables by multiple columns. Shift-click a column heading to add it to the sort.
- Try a font with your own text or browse its glyphs without installing it.

## Review changes

Search Git history by message or hash. Select one commit or several to see what changed in each file. Read text diffs side by side, or drag the divider across two versions of an image.

![Comparing two versions of an image in Wipe mode](docs/images/image-diff.png)

## Gallery

Preview 3D models in Materials, Solid or Wireframe mode. GLB and glTF previews support Draco compression and WebP textures. Search rendered Markdown with ⌘F. Switch between a CSV or TSV table and its source without losing your place.

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>Review several commits together</strong><br>
      <a href="docs/images/git-review.png"><img src="docs/images/git-review.png" width="460" alt="A combined text diff for four commits"></a>
    </td>
    <td width="50%" valign="top">
      <strong>Search rendered Markdown</strong><br>
      <a href="docs/images/markdown-search.png"><img src="docs/images/markdown-search.png" width="460" alt="Matches highlighted in a formatted README"></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>Edit CSV and TSV as tables</strong><br>
      <a href="docs/images/csv-table.png"><img src="docs/images/csv-table.png" width="460" alt="CSV data in the table view"></a>
    </td>
    <td width="50%" valign="top">
      <strong>Follow columns in text mode</strong><br>
      <a href="docs/images/csv-source.png"><img src="docs/images/csv-source.png" width="460" alt="CSV source with color-coded columns"></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>Quick edits without opening a project</strong><br>
      <a href="docs/images/single-file.png"><img src="docs/images/single-file.png" width="460" alt="A YAML file in a single-file window"></a>
    </td>
    <td width="50%" valign="top">
      <strong>Stay oriented in large files</strong><br>
      <a href="docs/images/large-file.png"><img src="docs/images/large-file.png" width="460" alt="SQLite source at line 120,000 with the minimap visible"></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>TypeScript</strong><br>
      <a href="docs/images/typescript.png"><img src="docs/images/typescript.png" width="460" alt="Highlighted TypeScript source"></a>
    </td>
    <td width="50%" valign="top">
      <strong>Rust</strong><br>
      <a href="docs/images/rust.png"><img src="docs/images/rust.png" width="460" alt="Highlighted Rust source"></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>SQL</strong><br>
      <a href="docs/images/sql.png"><img src="docs/images/sql.png" width="460" alt="A highlighted SQL query"></a>
    </td>
    <td width="50%" valign="top">
      <strong>Markdown as a formatted page</strong><br>
      <a href="docs/images/markdown.png"><img src="docs/images/markdown.png" width="460" alt="Rendered Markdown with a table and code samples"></a>
    </td>
  </tr>
</table>

## Performance

On an M5 Max, Modest showed a small file’s name in the window title after a median of **152 ms**, compared with **361 ms** for Sublime Text and **3.04 s** for IntelliJ IDEA. IDEA opened the containing project in this test. With a folder and a ten-line YAML file open, Modest used **66.1 MiB** of memory.

![Time to open the small text file in six Mac editors](docs/images/startup.svg)

![Memory with a ten-line YAML project in six Mac editors](docs/images/editors-yaml-project.svg)

![Memory after opening 100 MB of XML in six Mac editors](docs/images/memory.svg)

[Benchmark setup and results for six Mac editors](docs/performance/2026-12-13/editor-matrix.md)

## Project direction

Modest stays focused on editing files. Development priorities are faster startup, smooth scrolling in large files, and lower memory use across tabs. Scripts run in your terminal. Builds and debugging stay in your existing tools.

[Editor specification](docs/spec/README.md)

## Build from source

Use macOS 26 or later, Xcode with the macOS SDK and Metal Toolchain, Git and XcodeGen. From the repository root, run:

```sh
xcodegen generate
xcodebuild -project Modest.xcodeproj -scheme Modest -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Modest.app
```

Project generation downloads pinned versions of tree-sitter, its grammars, cgltf and Draco on first use. The default development build targets Apple Silicon and uses ad hoc signing.

## License

Modest is licensed under the [MIT License](LICENSE). The [third-party notices](Resources/ThirdPartyNotices.txt) list the licenses for cgltf, Draco, the highlight.js SQL vocabulary, the bundled parser runtime and grammars.
