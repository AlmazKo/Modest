# Modest changelog

## 0.4 — From Meshes to Tables

Explore 3D models, preview fonts and HTML, browse SQLite databases, and work with better tables. All without leaving your editor.

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>Better tables · SQLite, CSV &amp; TSV</strong><br>
      <a href="docs/images/sqlite-grid.png"><img width="307" src="docs/images/sqlite-grid.png" alt="SQLite rows filtered and sorted by two columns, with a formatted JSON cell open"></a>
    </td>
    <td width="50%" valign="top">
      <strong>HTML · Local page preview</strong><br>
      <a href="docs/images/html-preview.png"><img width="307" src="docs/images/html-preview.png" alt="A local HTML journal entry with a river illustration in dark mode"></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>3D · GLB and glTF models</strong><br>
      <a href="docs/images/glb-preview.png"><img width="307" src="docs/images/glb-preview.png" alt="A GLB model of a camera in Materials mode"></a>
    </td>
    <td width="50%" valign="top">
      <strong>Fonts · Custom sample text</strong><br>
      <a href="docs/images/font-preview.png"><img width="307" src="docs/images/font-preview.png" alt="A custom phrase in Didot at six sizes"></a>
    </td>
  </tr>
</table>

### HTML preview

- Switch between source and preview to see unsaved edits. Press ⌘F to search the rendered page.
- Use **HTML Preview Options** to turn styles and images on or off for the current document.
- Previews load local assets from the document folder and its subfolders. Each preview has its own temporary storage and blocks network access.
- JavaScript is off by default. You can enable it for a trusted document. Modest turns it off again when you edit the HTML or the preview tries to load a changed script.

### Better tables

- Browse SQLite tables and views in read-only mode. Inspect column types and the SQL that created a table or view.
- Filter rows with a `WHERE` expression, choose how many rows to show per page and use **Copy SQL** to reuse the query.
- Open a long cell to read its contents. Modest formats JSON for display and keeps the original value when you copy from the grid.
- Sort by several columns in SQLite, CSV and TSV. Click the first heading, then Shift-click another to break ties. Hide columns without losing the sort order.
- Large CSV and TSV files scroll and edit faster. Long sorts run in the background.

### Fonts and 3D models

- Preview fonts without installing them. Type your own sample, compare sizes, change the typeface or weight and browse the glyph grid.
- Open GLB and glTF 2.0 models with Draco-compressed geometry and WebP textures. Switch between a `.gltf` file’s JSON and its preview.

### Editor and file handling

- Type precise font sizes and spacing values in **Settings**. General and Editor now have separate sections.
- Text and ligatures now use font smoothing matched to the light or dark theme.
- Syntax highlighting now covers Objective-C, HTTP requests, GraphQL, Protocol Buffers, Nginx, Apple strings files, shaders, 3D assets and ignore files.
- Save and autosave check for changes on disk even when the file size and modification time stay the same. A failed reload keeps your edits. Moving a folder to the Trash keeps its edited documents open.
- 3D imports run in a separate sandboxed process. HTML and 3D previews limit how much data they load.
- Fixed a rendering issue in documents with many distinct glyphs.

## 0.3

### Git history and diffs

- Browse and search commit history by message or hash.
- Review changes across multiple commits in a single diff per file.
- Compare text files side by side.
- Compare images in **Wipe**, **Split**, **Overlay** and **Diff** modes.

![Reviewing changes across four commits](docs/images/git-review.png)

![Comparing two versions of an image in Wipe mode](docs/images/image-diff.png)

### Markdown

Press ⌘F to search rendered Markdown. The search skips formatting syntax.

![Search results in a rendered Markdown page](docs/images/markdown-search.png)

### CSV and TSV

- See color-coded columns in text mode.
- Choose separators and quotation marks.
- Edit multiline fields and fill multiple cells at once.
- Keep your place when switching between text and table views.

![Color-coded columns in a CSV file](docs/images/csv-source.png)

### 3D preview

Open USD, USDA, USDZ, OBJ, STL and other 3D files. Switch between **Materials**, **Solid** and **Wireframe**.

### Other improvements

Folders open faster. The sidebar has more room for files, and closing tabs during image review is more reliable.

## 0.2 — December 16, 2026

### View pictures

Open images directly in Modest. Switch between fit and actual size, check transparency against a checkerboard, or zoom in to see the pixel grid. Open **Info** to inspect metadata and locate geotagged photos in Maps. For SVG files, switch between the picture and its editable source.

### Read Markdown

- Table cells wrap long text. Pages display local images, footnotes, reference links and GitHub alerts. Code blocks show their language.
- Click a file reference such as `@AGENTS.md` or `Sources/Page.swift:120` to open the file at the indicated location.
