# Syntax highlighting and code navigation

Modest detects the language of a file and chooses how to parse it. The editor uses the tree-sitter parse tree, the text on each line, and the folder structure on disk to highlight code, mark errors, fold blocks, match brackets, build the Outline, and find declarations. These features work without a compiler, a project index, or a language server.

See [editing and folding controls](editor.md), [rendering and themes](rendering.md), [loading and encodings](documents.md), [table and Markdown views](views.md), [window controls and search](window.md), and the [file tree](tree.md).

## Highlighting modes

A file has one of five modes (`Language`):

| Mode | Coloring method | Tree | Errors | In dump `@language` |
|---|---|---|---|---|
| `.plain` | none | no | no | `plain` |
| `.markdown` | line tokenizer with language-specific highlighting in fenced blocks | only for blocks with a grammar | no | `markdown` |
| `.code(language)` | tree-sitter and language highlight query | yes | yes, with exceptions below | `json`, `swift`, … |
| `.lexical(dialect)` | line lexer for shaders, assets and ignore patterns | no | no | `metal-light`, `glsl-light`, `hlsl-light`, `usda-light`, `mtl-light`, `gitignore-light` |
| `.light(language)` | lexical index without tree: JSON, YAML (`StructuredLight`), XML, HTML (`MarkupLight`) | no | no | `json-light`, `yaml-light`, `xml-light`, `html-light` |

How it works: `Language.init(url:lines:bytes:)` selects the mode, `Highlighter` (one per `EditorView`) holds the tree or index and answers all editor syntax questions.

Files with the extensions `.csv`, `.tsv` and `.tab` use `.plain` without language sniffing. Their source views and the minimap use the [table format](views.md) for column colors. Colors cycle through six theme entries. Empty fields advance the cycle. Quoted separators and newlines keep the current color. An edit invalidates continuation positions from the changed line. For a distant jump the skipped lines are scanned in the background and colors refresh on completion.

The [SQLite viewer](views.md#sqlite-databases) colors fragments independently of file language selection. `SnippetSyntax` uses `SQLLight` for SQL, the JSON line scanner for objects and arrays, and the XML lexer from `MarkupLight`. These produce token colors without a tree, folding index, validation or diagnostics. The WHERE field and schema source always use SQL. Text cells use prefix detection. The expanded cell editor displays precomputed colors in plain text mode.

`SQLLight` follows the SQL vocabulary and token groups from highlight.js 11.13.0 in Swift. It recognizes case-insensitive keywords, multi-word types, literals, operators, numbers, strings and comments. Only known calls such as `COUNT (*)` and built-ins such as `CURRENT_TIMESTAMP` receive function colors. Quoted and qualified identifiers keep the normal text color. SQLite keywords, types, functions and bind parameters extend the common vocabulary. The viewer uses the current editor theme and runs no JavaScript.

## How language is selected

Check order — first match wins:

1. **Extension** (case-insensitive). Markdown uses `md`, `markdown` or `mdx`. Other extensions are listed below.
2. **File name** (case-sensitive) — for files without descriptive extension.
3. **Shebang**: first line starts with `#!`; take last word of first 120 chars, not starting with `-`, separators — `/` and space (`#!/usr/bin/env python3` → `python3`).
4. **Text start** (`CodeLanguage(sniffing:)`): the first 100 significant characters from the first 40 lines, for JSON, XML, HTML, and PHP only, and only when the format is unambiguously declared.
5. Otherwise — `.plain`.

Steps 2 and 3 are skipped for files of 32 MiB or more; step 4 always runs.

| Language | Extensions | File names | Shebang |
|---|---|---|---|
| metal | `metal` `msl` | | |
| glsl | `glsl` `vert` `frag` `vsh` `fsh` `vs` `fs` | | |
| hlsl | `hlsl` `hlsli` `fx` `fxh` | | |
| usda | `usda` `usd` (text source) | | |
| mtl | `mtl` | | |
| gitignore | `gitignore` `npmignore` `dockerignore` | `.gitignore` `.npmignore` `.dockerignore` | |
| objc | `m` | | |
| http | `http` `rest` | | |
| proto | `proto` | | |
| graphql | `graphql` `gql` `graphqls` | | |
| strings | `strings` | | |
| nginx | `nginx` | `nginx.conf` `*.nginx.conf` `nginx.conf.template` | |
| wgsl | `wgsl` `wesl` | | |
| json | `json` `jsonc` `json5` `geojson` `gltf` `webmanifest` `jsonl` `ndjson` | `.prettierrc` `.eslintrc` `.babelrc` `composer.lock` `Pipfile.lock` | |
| yaml | `yaml` `yml` | `.clang-format` `.yamllint` | |
| toml | `toml` | `Cargo.lock` `poetry.lock` `Pipfile` `uv.lock` | |
| xml | `xml` `plist` `svg` `xaml` `wsdl` `atom` `xib` `storyboard` `xsd` `xsl` `xslt` `pom` `csproj` `entitlements` `xcscheme` `iml` `rss` | | |
| html | `html` `htm` `xhtml` | | |
| css / scss | `css` / `scss` | | |
| swift | `swift` | | |
| kotlin | `kt` `kts` | | |
| java | `java` | | |
| groovy | `groovy` `gradle` | `Jenkinsfile` | |
| scala | `scala` `sbt` | | `scala` |
| python | `py` `pyi` | | `python*` |
| javascript | `js` `mjs` `cjs` `jsx` | | `node` |
| typescript / tsx | `ts` `mts` `cts` / `tsx` | | |
| go | `go` | | |
| rust | `rs` | | |
| c | `c` `h` | | |
| cpp | `cpp` `cc` `cxx` `hpp` `hh` `hxx` `c++` | | |
| csharp | `cs` `csx` | | |
| php | `php` `phtml` | | `php` |
| ruby | `rb` `rake` `gemspec` | `Gemfile` `Rakefile` `Podfile` `Fastfile` `Brewfile` `Vagrantfile` | `ruby` |
| lua | `lua` | | `lua` |
| r | `r` | `.Rprofile` | `Rscript` |
| bash | `sh` `bash` `zsh` | `.zshrc` `.bashrc` `.bash_profile` `.zprofile` `.zshenv` `.profile` | `sh` `bash` `zsh` `dash` `ksh` |
| sql | `sql` `ddl` `dml` `psql` `mysql` | | |
| hcl | `hcl` `tf` `tfvars` | | |
| dockerfile | `dockerfile` | `Dockerfile` `Containerfile` `Dockerfile.*` `*.Dockerfile` | |
| make | `mk` `mak` | `Makefile` `makefile` `GNUmakefile` | |
| ini | `ini` `cfg` `editorconfig` `gitconfig` `desktop` | `.editorconfig` `.gitconfig` `.npmrc` | |
| properties | `properties` `env` | `.env` `.env.*` | |
| diff | `diff` `patch` | | |

`CodeLanguage.allCases` has 40 tree-sitter languages. Six additional formats use lexical highlighting. Headers ending in `.h` use C. Files ending in `.conf` under an `nginx/` directory and extensionless site files under `nginx/sites-available/` or `nginx/sites-enabled/` use Nginx. Other `.conf` files retain normal detection.

Guessing by text start:

- `{` followed by `"` or `}` — JSON.
- `[` followed by `{`, `[`, `"`, or `]` — JSON; or the first scalar is entirely `true`/`false`/`null` or a number — and followed by `,` or `]`. `[2026-12-10] hello` is not JSON: a date is not a number.
- `<?php` followed by a space or end — PHP; `<!doctype html` and `<html` — HTML; `<?xml`, `<!--`, other `<!doctype` — XML.
- `<name` followed by a space, `>`, or `/` — XML; a dot in the name is not allowed (`<stdio.h>` is prose).
- BOM and whitespace characters at the start are skipped.

Name change: Save As and file rename or move recalculate the language based on the new name and buffer text (`EditorView.setLanguage`); if the language differs, folded blocks are unfolded.

How it works: `CodeLanguage.init(fileExtension:)`, `init(fileName:)`, `init(shebang:)`, `init(sniffing:)`; tests — `FileTypeTests`. The file icon in the tree determines the language using the same first two functions (`FileIcons.swift`).

## Size thresholds

Size is the file size in bytes when known (`bytes`), otherwise buffer bytes or UTF-16 units.

| What | Threshold | Result |
|---|---|---|
| Markdown | ≥ 32 MiB (`DocumentFile.plainSize`) | `.plain` |
| Any code except JSON, XML, HTML, YAML | ≥ 32 MiB | `.plain` |
| XML, HTML, YAML | ≥ 4 MiB (`MarkupLight.threshold`, 4 194 304) | `.light` |
| JSON | > 2 621 440 UTF-16 units (`Highlighter.jsonLimit`) | `.light(.json)` |
| JSON with an extension from the table | ≥ 640 MiB (`DocumentFile.jsonSize`) | `.light(.json)` always |
| `jsonl`, `ndjson` | any size | `.light(.json)` always |

- The JSON unit threshold is disabled by argument `-fullJSONParsing YES` (defaults key `fullJSONParsing`); the 640 MiB threshold and JSONL are not.
- JSON recognized only by text start remains `.plain` in files of 32 MiB or more; XML/HTML recognized similarly — `.light`.
- **Thresholds are checked during editing.** The editor counts text units on every edit (including undo), without bypassing the file: JSON exceeding 2 621 440 units, and XML/HTML/YAML exceeding 4 194 304, switch to `.light` in place.
- **The tree mode does not revert automatically**: `.light` persists until the file is reloaded or the name is changed.

Why: a dense JSON tree costs more than 30 bytes per UTF-16 unit (comment at `jsonLimit`). Measurements and large file benchmarks — [testing.md](../testing.md#large-xml-and-html) and [testing.md](../testing.md#large-json-jsonl-and-yaml).

## Grammars and build

- **Grammars are compiled into the application**, not loaded dynamically. `scripts/fetch-grammars.sh` downloads tree-sitter and pinned version grammars to `Vendor/` (not in git: generated parsers are tens of megabytes of C). XcodeGen runs it before project generation (`preGenCommand` in `project.yml`); if everything is in place with the correct version (`Vendor/<name>/.version`), it does nothing.
- `tree-sitter/lib/src/lib.c` and `parser.c`/`scanner.c` of each grammar are built; TypeScript has two parsers (`typescript`, `tsx`), PHP has `php`, XML has `xml`. Entry points are declared in `Sources/Bridge.h`.
- **A new language is added in four places**: `fetch-grammars.sh`, `project.yml`, `Bridge.h`, `CodeLanguage`.
- **Versions**: tree-sitter v0.27.2; json v0.24.8, yaml v0.7.2, swift 0.7.4-with-generated-files, kotlin 0.3.8, java v0.23.5, python v0.25.0, javascript v0.25.0, typescript v0.23.2, go v0.25.0, rust v0.24.2, bash v0.25.1, toml v0.7.0, html v0.23.2, css v0.25.0, scss v1.0.0, dockerfile v0.2.0, xml v0.7.0, ini v1.4.0, properties v0.3.0, make v1.1.1, diff v0.2.0, lua v0.5.0, c v0.24.2, cpp v0.23.4, ruby v0.23.1, groovy `initial`, c-sharp v0.24.0, php v0.25.2, scala v0.26.14, r v1.3.0, hcl v1.2.0. Additional grammar revisions are pinned in `scripts/fetch-grammars.sh` for Objective-C, HTTP, Protobuf, GraphQL, Apple Strings, Nginx and WGSL (WESL grammar). SQL is pinned to commit `2d088525…` of the gh-pages branch: tags do not contain the generated parser.
- **JSON parser is custom.** `scripts/json-grammar.sh` regenerates it from the upstream grammar with one modification: `_value` is embedded (`inline`), not a supertype. The result is in git — `Resources/grammars/json` (`parser.c` and headers `tree_sitter/`), — and `fetch-grammars.sh` overlays it on top of the downloaded one. Why: on a 28 MB file, wrappers `_value` yielded 2.6 million out of 10.9 million nodes, 250 MB out of 1125 MB tree; Modest queries `_value` do not call them. The script requires Node (`npx`) and network; version `tree-sitter-cli` in it (0.27.2) must match the runtime — change together.
- **Highlighting queries** — one `.scm` per language in `Vendor/queries`, in the bundle — folder `queries`. Usually these are `queries/highlights.scm` of the grammar. Merges: `typescript` = javascript + typescript; `tsx` = javascript + jsx + typescript; `cpp` = c + cpp; `scss` = css + scss. Objective-C extends C and skips an unsupported ancestor predicate.
- **Custom queries** in `Resources/queries` are copied last and replace the grammar query: `json.scm` (in the grammar query, the key pattern comes before the string pattern, and keys appeared as strings), `yaml.scm` (value without quotes remains text color, as in IDEA; strings — only in quotes and block scalars), `hcl.scm` (HCL query from the grammar is not used at all). `nginx.scm` highlights directives, variables and routes. `strings.scm` distinguishes keys, translations and comments.

## Parsing Lifecycle

**Language query** (`QuerySet`) is compiled once per language per launch and cached; for large grammars this takes up to ~100 ms, so the first file of the language compiles it off the main thread, and the text until then is shown uncolored.

**First parse** (`SyntaxTree.init` → `parseInBackground`):

- 8 ms parsing runs directly in the calling thread — sufficient for most files, tree ready immediately.
- If not completed — parsing continues on queue `modest.parse`; text visible without tree colors, upon completion `onParsed` → `Highlighter.onChange` → repaint, minimap and errors (after 0.2 s).
- **Run file** starts parsing while AppKit creates the window (`Boot.fileWork` → `SyntaxTree.Preparation`); editor takes ready tree immediately or receives it on main queue. JSON is not prepared this way if loaded in two passes or exceeds threshold.
- Request already compiled — tree created on main thread (same 8 ms); otherwise entirely in background (`Highlighter.plant`).

**Edit** (`willEdit` before buffer change, `edited` after):

- `willEdit` stops background parsing of old text and calculates byte offset of edit from remembered anchor (`anchor`), not from file start.
- `edit` applies `ts_tree_edit` and parses incrementally with 15 ms budget (approximately one frame; `MODEST_PARSE_BUDGET_US`, in microseconds). Usually significantly less than a millisecond.
- **Not completed** — old tree with applied edit remains on screen (colors shifted with text, no jumping), parsing finishes in background. For now, next edit gets no more than 1 ms: waiting is pointless.
- Tree not yet available (large file parsing) — parsing restarts with new text.
- Background result published only if no edits occurred since its start (`generation`).

**Line colors** (`SyntaxTree.kinds`):

- Calculated by window: 20 lines above requested and 160 below; window recalculated when tree changed or line outside window.
- After edit, only lines overwritten by edit and those where new tree differs from old are repainted (`ts_tree_get_changed_ranges`). `MODEST_CHECK_PAINT=1` verifies this against full repaint and writes to stderr.
- Captures applied from wide to narrow; at equal length, later query pattern wins.
- From query predicates, `#eq?`, `#match?`, `#lua-match?`, `#any-of?` and their `not-` are executed; others considered true. Capture text for predicate — only first line of node.

**File larger than 1 MB** loaded in two passes ([documents.md](documents.md)): language selected immediately by full size, first megabyte parsed as regular file, entire file — reparsed. JSON does not build tree in first pass and colors line by line.

**Tab not on screen**: 2 s after leaving window (for large indexed buffer — immediately) `Highlighter.suspend()` releases tree, index and line states; language remains for edit commands. Upon return, everything rebuilt (`tab suspended` / `tab resumed` in trace).

Architecture: `SyntaxTree` (parser, tree, cursor query, queue, `Budget`), `Reader` (feeds the parser buffer lines as UTF-16LE, one line per call; background parsing reads a line snapshot and releases it before editing, otherwise the array would be copied entirely on every keystroke). Tests — `GrammarEditTests`.

## Token Types and Colors

Each UTF-16 unit in a line is assigned a type (`Kind`, byte); color is `Theme.kinds[kind]`, style is `Kind.styles[kind]`.

| Type | Theme Color | Style |
|---|---|---|
| `plain`, `punct` | text (`fg`) | |
| `key` | `key` | |
| `string` | `string` | |
| `number` | `number` | |
| `keyword` | `keyword` | |
| `comment` | `comment` | |
| `meta` | `meta` | |
| `yamlKey` | `yamlKey` | |
| `function`, `type`, `constant` | custom theme colors | |
| `heading` | `keyword` | bold |
| `strong` | text | bold |
| `emphasis` | text | italic |
| `strongEmphasis` | text | bold italic |
| `code` | text | fill (`tinted`, rounded) |
| `strike` | `comment` | strikethrough |
| `link` | `number` | underline |
| `marker` | `comment` | |
| `quote` | `comment` | italic |
| `codeBlock` | text | |
| `codeInfo` | `key` | italic |

Query capture → type (`CodeLanguage.kind(forCapture:)`); checks full name, then the first part before the dot:

| Capture | Type |
|---|---|
| `comment.*` | `comment` |
| `string.*`, `character.*` | `string`; with `escape` in name — `keyword` |
| `escape` | `keyword` |
| `number`, `float` | `number` |
| `boolean`, `keyword`, `conditional`, `repeat`, `include`, `exception`, `storageclass`, `tag`, `preproc`, `use`, `return`, `while`, `supports`, `mixin`, `define` | `keyword` |
| `type.builtin`, `variable.builtin`, `constant.builtin`, `function.builtin`, `punctuation.special` | `keyword` |
| `constant.*` | `constant` |
| `function.*`, `method.*`, `constructor.*` | `function` |
| `type.*`, `namespace.*`, `module.*` | `type` |
| `property.*`, `field.*`, `variable.member`, `string.special.key` | `key` |
| `operator.*`, `punctuation.*`, `delimiter` | `punct` |
| `attribute.*`, `annotation.*`, `label.*`, `decorator.*` | `meta` |
| `variable.*` (except `member`), `parameter.*`, `none`, `embedded` | `plain` |
| name starting with `_` and all unknown | not colored |

Language exceptions: YAML — `property` → `yamlKey`, `type` and `label` → `meta`; diff — `diff.plus*` → `string`, `diff.minus*` → `meta`, `diff.delta*` → `keyword`. `none`/`embedded` are `plain` so that string interpolation (`"$name"`, `${a + b}`) is colored as code, and its signs (`punctuation.special`) with keyword color, as in IDEA.

Theme palettes and rendering — [rendering.md](rendering.md).

## Lexical highlighting

Metal, GLSL and HLSL files under 32 MiB share `LineLexer`. It colors comments, literals, directives, function calls and member access. Type names and calls are inferred from the spelling and surrounding tokens. This mode does not resolve symbols, read headers, compile shaders or report syntax errors.

- Metal reads the C++ grammar’s keyword vocabulary once on first use and adds stage qualifiers, address spaces, vector and matrix types, textures and `[[attributes]]`.
- GLSL recognizes vertex and fragment shaders, including OpenGL ES precision qualifiers, vector and matrix types, samplers, images and `gl_` built-ins. Names such as `location` and `binding` are highlighted as attributes inside `layout(...)` only. Vector swizzles such as `.xy`, `.rgba` and `.st` keep the default text color.
- HLSL uses C++ keywords with shader resources, semantics, registers, scalar, vector and matrix types.
- Text USD sources highlight primitives, typed attributes, scene paths, asset references and multiline strings. Switching to the 3D view preserves the source. Binary USD bypasses the lexer.
- Wavefront material files distinguish directives, material names, numeric parameters, map options and texture paths. Ignore patterns highlight comments, negations, escapes, wildcards and character classes.

The background index stores the state entering each line for shaders and USDA. Materials and ignore patterns need only the visible lines. When an edit preserves the line count, scanning stops at the first unchanged state beyond the edit. Adding or removing lines rebuilds the affected tail. The editor colors visible text and uses C++ editing rules for Metal and HLSL, C rules for GLSL and hash comments for the other three formats. Folding follows indentation. Git review highlights each revision independently. Markdown fences accept all lexical extensions in the table above.

## Lightweight Modes

General: index is built in background (`Task.detached`, `.userInitiated`) in blocks of 256 lines; color is calculated only for the visible line; edits without changing line count reuse blocks outside the edit with the same input state, inserting and deleting lines recalculate the tail; new edit cancels ongoing indexing; on completion — `light indexed N lines` in trace and repaint. Editor provides these modes with the line trimmed to visible columns (`displayLine`). Details and limitations — [testing.md](../testing.md#large-xml-and-html).

**JSON** (`.light(.json)`; `.code(.json)` is also colored this way until the tree is available):

- Line is colored on its own (`jsonLine`): strings — `string`, line before `:` — `key`, escapes (`\n`, `\uXXXX`) — `keyword`, numbers — `number`, word with `t`, `f` or `n` — `keyword`, `//` and `/* */` — `comment`. Multiline `/* */` takes state from the index.
- Index (`StructuredLight`) stores only `{}`/`[]` pairs opened and closed on different lines; pairs within a line are found by scanning the line on demand. Limits: 16,384 unmatched brackets per block, one million per file; an overflowed block does not provide pairs.
- From index: folding, bracket pair at caret, Extend Selection, block start and end.

**YAML** (`.light(.yaml)`):

- Colors (`colorYAML`): key — `yamlKey`, `:` and `- [ ] { } ,` — `punct`, quoted strings (including multi-line) — `string`, `#` after space — `comment`, `|` and `>` — `meta`, block scalar body — `string`, `&anchor`, `*alias`, `!tag`, `%directive` — `meta`, `true`/`false`/`null`/`~` — `keyword`, numbers — `number`.
- The index stores the indentation of each line and the minimum per block; folding is based on indentation.

**XML and HTML** (`MarkupLight`):

- Colors: `<`, `</`, `>`, `/>`, `=` — `punct`; tag name — `keyword`; attribute name — `meta`; value (quoted and unquoted) — `string`; comment — `comment`; CDATA — `string`; `<?…?>` and `<!…>` — `meta`; entity `&name;` (up to 64 characters) — `constant`.
- HTML: tag names are case-insensitive; void elements (`br`, `img`, `meta`, …) do not open a block; content of `script`, `style`, `textarea`, `title` is raw text up to its closing tag, nested language is not highlighted.
- If no index exists, line state is restored by scanning backward — no more than 256 lines and 32,768 units.
- Limits: 8192 events per block, one million per file; a block with overflow does not yield.

Tests — `StructuredLightTests`, `MarkupLightTests`.

## Syntax Errors

- **File errors are shown in `.code` mode** — `ERROR` and `MISSING` nodes of the tree. There are none in `.lexical`, `.light`, `.plain` and Markdown; code in Markdown blocks is not checked (often intentional fragments), `<script>` and `<style>` in HTML — also.
- **SQL, Groovy, HTTP, Nginx, Apple Strings and WGSL suppress diagnostics.** Their grammars can flag valid dialects or templates. Highlighting remains enabled.
- **Files with 1,000,000 lines or more are not checked**; no more than 300 errors are collected (`SyntaxError.displayLimit`).
- **Appearance, like in IDEA**: red wavy underline under error (not narrower than one cell; composed of steps), marker on the right edge, error text under the caret — in the status bar. Multi-line errors are shown on the first line, to the end of the line.
- **Messages**: `MISSING` — `Missing <node>` (anonymous node name — in quotes, for named `_` replaced with spaces); `ERROR` — `Unexpected "<first 24 characters of text>"`; empty text — `Syntax error`. Strings are localized.
- **When Modest checks for errors**: immediately after loading the file or changing its language; 0.5 s after last edit; 0.2 s after background parsing is ready. While typing, the line being typed does not show errors (`typingLine`); errors in edited lines disappear immediately, errors below shift with their lines.
- **Status**: error under the caret in words, otherwise number of errors (`13 errors`; at 300 — `300+ errors`). Button in toolbar with error list — [window.md](window.md).
- **Commands**: Next Error — F2, Previous Error — ⇧F2 (cyclic; no errors — beep).
- **Toggle**: View → Syntax Check and Settings (`Settings.syntaxErrors`, enabled by default).

How it works: `Highlighter.errors` → `SyntaxTree.errors` (traversing only subtrees with `has_error`), `EditorView.findErrors(after:)`.

## Embedded languages

**Markdown code block.** Language name after ```` ``` ```` or `~~~`: skips spaces, `{` and `.` (```` ```swift ````, ```` ``` swift ````, ```` ```{.swift} ````), takes letters, digits and hyphens, case-insensitive. Matches a language name from the list, any extension from the table, and aliases: `shell`, `console`, `shellscript` → bash; `docker` → dockerfile; `makefile` → make; `c-sharp` → csharp; `terraform` → hcl; `golang` → go; `python3` → python; `node` → javascript, `objective-c` → objc.

- The first request for a line in a block creates its own tree or lexical highlighter over a copy of the block.
- Blocks of 5000+ lines and blocks with unknown language are single-colored (`codeBlock`).
- An edit resets the trees of all blocks ending on its line or below; they are rebuilt from scratch.
- The first block of a language compiles its request off the main thread.
- Blocks with a syntax tree support bracket pairs, Extend Selection, commenting and statement wrapping. Lexical blocks use their base language for comments. Go to Declaration is unavailable in blocks.

**`<script>` and `<style>` in HTML** (only `.code(.html)`): `<style>` content is CSS, `<script>` is JavaScript; with `type=` and `json` it is JSON; with other `type=`, except `javascript`, `ecmascript`, `module`, `jsx`, `babel`, it remains text (template, shader). Inserts of 5000+ lines are not colored. The insert list is rebuilt on every file tree change; the insert tree is preserved if its text is unchanged.

**HTTP bodies.** Inline JSON objects and arrays under 5000 lines use the JSON highlighter, including compact bodies parsed as raw text. The editor never sends requests or reads external bodies.

## Markdown in the editor

Markdown colors its own line-by-line tokenizer (`markdown(…)` in `Syntax.swift`), not tree-sitter. State at line start (`states`): 0, 1 — inside a fenced block, 2+ — open selection above (which sign and how many); calculated lazily top-down.

- **Fence** ```` ``` ```` / `~~~` (three or more, after spaces): signs are `string`, language name is `codeInfo`. Code lines get full-width fill; fences themselves do not, like in IDEA.
- **Heading** `#`…`######` with space after: hashes are `marker`, text is `heading`.
- **Quote** `>`: sign is `marker`, rest is `quote`.
- **List**: `-`, `*`, `+` with space and `1.` / `1)` — `keyword`; checkbox `[ ]` — `marker`, `[x]` — `keyword`.
- **Thematic break** `---`, `***`, `___` (three or more, only these and spaces) — `marker`.
- **Emphasis**: `*`/`_` — `emphasis`, double — `strong`, triple — `strongEmphasis`, `~~` — `strike`; signs themselves are `marker`. `_` inside a word does not open emphasis. Inline code: backticks are `string`, text between them is `code`.
- **Multi-line emphasis**: open and unclosed on a line searches for closing sign below, no more than 30 lines (`markdownReach`) and up to paragraph end; edit therefore resets states for the same 30 lines of paragraph upward.
- **Links**: `[text](url)` — brackets `marker`, text `link`, address `comment`; bare `http://`/`https://` — `link`.
- **Tables**: `|` — `marker`, entire row `---|---` — `marker`, header cells (row directly above) — bold. Columns are drawn aligned without modifying text: `TableLayout` / `MarkdownTable.columnMaps` provide each table row with a column map; row `---|---` is drawn as a ruler until the caret is on it. Column width is at least 3; table search does not extend beyond 20,000 lines from the requested line.
- **Reformat (⌘⌥L)** rewrites text of all file tables with aligned single edit (`MarkdownTable.format`), skipping code blocks; table line count remains unchanged. In non-Markdown — signal.

**“No markup in editor” mode is disabled.** `MarkdownRender` hides markup characters via column map, without changing text: heading hashes, selection and code markers, link brackets and address, `!` images, fence markers, escaping backslash; `>` is drawn as a bar, list marker as a dot, ruler as a line; line with caret (`rawLines`) is shown as written. All this works only when `EditorView.inlineMarkdown == true`; currently flag `false`, set nowhere. Markdown “rendering” today is a page (`Page`), see [views.md](views.md).

## Foldable blocks

Here only where the block originates; chevrons, keys, and folded behavior — [editor.md](editor.md). `FoldScanner.end(line)` determines which line ends the block opened by the starting line; empty block line does not open. End search does not extend beyond 20,000 lines. Answers are cached by lines until next edit (`foldEnds`).

**Code and plain text** — by indentation, without file tree; checks in order:

1. **Imports** (only `.code`): first line of a group of non-indented lines starting with `import`, `from`, `#include`, `#import`, `use`, `using` (space, tab, `"` or `<` after word). Group includes empty lines between imports and multiline import continuations (indented lines starting with `}` or `)`).
2. **Comment** (only `.code`): block — from line starting with opening marker to line with closing marker (single-line does not form block); series of two or more line comments — from first to last.
3. **Indent**: next non-empty line deeper — block until last line deeper than opening line. Closing bracket on its own line remains visible; trailing empty lines are not included in block.

**Markdown**: fence — up to the closing fence; heading — up to the line before the next heading of the same or higher level (headings inside code blocks do not count), with no empty lines in the tail; multi-line paragraph — from the first line (after an empty line, heading, or file start) to the last before an empty line, heading, or fence. Lines inside a code block do not open anything.

**Light modes** — from the index, and only for lines it has reached: XML/HTML — a pair of opening and closing tags with the same name on different lines, as well as multi-line comments, CDATA, and `<?…?>`; JSON — the first bracket of a line, closed on another line; YAML — up to the last line with deeper indentation (empty lines and comment lines do not count).

**Collapsed on open** (only `.code`, only what exists at read time): first import group in the first 400 lines — `Settings.foldImports`, enabled by default; multi-line comments in the first 50,000 lines — `Settings.foldComments`, disabled by default.

Tests — `FoldingTests`.

## Brackets and other syntax-tree features

- **Bracket pair at caret** (no selection): the bracket under or before the caret and its pair are highlighted (`Theme.matchedBrace`); if there is more than one line between them, a guide goes down the block. In the tree, a pair is nodes `(`/`)`, `[`/`]`, `{`/`}`, `<`/`>` with a common parent; in `.light(.json)` — from the index (only `{}` and `[]`, lines longer than 4096 units in the frame are skipped); in a Markdown code block — by the block tree. In `.plain`, Markdown prose, and light XML/HTML/YAML, there is no highlighting.
- **Tag and its pair** in XML and HTML — `SyntaxTree.tagPair`: from the node under the caret up to `STag`/`ETag` (`start_tag`/`end_tag`), the pair is in the same `element`. **Indentation guide** — for all languages with blocks (`Language.hasBlocks`). Rules are in [editor.md](editor.md).
- **Matching Brace (⌃M)**: pair from the tree; if none, text search `(`/`[`/`{` with nesting count, no further than 2,000,000 characters; a bracket inside a string or comment has no pair.
- **Block Start / Block End (⌘⌥[ / ⌘⌥])**: in languages with bracket blocks (`usesBraces`) — the nearest enclosing pair from the tree or by the same text search; in others (YAML, Python, TOML, HTML, XML, Dockerfile, INI, properties, make, diff, Lua, Ruby, SQL) — by indentation.
- **Extend Selection (⌥↑ / ⌥↓)**: word, then tree nodes around the selection from inner to outer, without a tree — line, then all text.
- **Move Statement (⌘⇧↑ / ⌘⇧↓)** takes a line construct and its named neighbor from the file tree; both must occupy their lines entirely (trailing `,` and `;` are allowed).
- **Commenting** takes symbols from `CodeLanguage.lineComment` / `blockComment` (for Markdown code blocks, the block language); comment boundaries under the caret are taken from the file tree; auto-indent and auto-pairs are taken from `indent`, `prefersTabs`, `usesBraces`, and `isInert`. The commands themselves are in [editor.md](editor.md).

## Outline (File Structure)

- **Markdown only.** The `outline` button in the toolbar is hidden in other files, the menu item is inactive, and the command emits a signal.
- **Key**: ⌘F12 (File Structure, as in IDEA).
- **List contents**: headings `#`…`######` with a space after hashes, outside fenced blocks; trailing hashes and spaces are discarded; an empty heading is labeled `(untitled)`. Setext headings (underlined `===`) are excluded.
- **Tree**: nesting by level; a heading that skips a level (`###` directly under `#`) attaches to the nearest ancestor. All expanded; the section containing the caret is selected (the last heading not below its line).
- **View**: popup under the button (`Popup.Drop`), 340 pt wide, up to 18 lines, then scrollable; level 1 is bold, levels 3+ are in secondary color.
- **Navigation**: click or Return moves the caret to the start of the heading line, focuses the editor, and closes the popup. Arrows use system `NSOutlineView`.
- The list is rebuilt on each display from the buffer text.

The heading list shares the [file tree’s disclosure buttons and indentation](tree.md#what-is-shown-and-in-what-order). It uses headings as row labels and keeps the popup selection style.

How it works: `MarkdownOutline.headings`, `OutlineController`, `TreeOutlineView`, `AppDelegate.showOutline`.

## Go to Declaration and ⌘ Link

**Gestures**:

- **⌘ and pointer over text** (exactly ⌘, no other modifiers): the item under the pointer is searched; if it leads somewhere, it becomes a link: color `Theme.link`, underline, hand cursor. Releasing ⌘ or moving the pointer away dismisses the link and cancels the search.
- **⌘-click** (single) — navigate. **⌘B** — navigate from caret; caret immediately after a name also implies that name.
- No destination — signal. One destination — navigate immediately. Multiple — list near the name (`ChoiceController` in `Popup`): code line and `path:line`, up to 14 lines, click or Return to navigate, Esc to close.
- **On the declaration itself** are its usages: on hover, only a link; project traversal starts on click or ⌘B.
- Navigation within the same file moves the caret; another file opens via `open(_:)` according to tab rules ([tabs.md](../tabs.md): a file outside the folder gets its own tab, preview becomes permanent), and the departure point is added to Back/Forward history.
- While the file is loading (`isLoading`), navigation is unavailable.

**What counts as a name or path** (`SyntaxTree.symbol`, only in `.code` mode):

- In a comment — nothing.
- In a string (node with `string` in type, up to three levels up): text without quotes, if the string is on one line, no longer than 300 characters, without spaces and `$`, — this is a **path**. Interpolation inside the string is code again.
- Otherwise, a named node with `identifier` in type or of type `constant` — this is a **name**; a chain is assembled to its left via dots (`java.net.URI` → `java`, `net`, `URI`).

**Search** runs on the `modest.navigation` queue; the disk is not read from the main thread. The project is the git root of the file; if no git, the open folder if the file is in it; otherwise, the file's folder. The file list is `git ls-files` (with untracked, without ignored) or folder traversal; cached for 5 seconds.

General rules for a name:

- **In this file**: declarations with the same name in the innermost scope visible from the location; for local ones declared repeatedly, the last one above the location.
- **In the project**: first, files named as the name (`HttpClient` → `HttpClient.*` with a matching extension), those closest by common folders first; then any files where the name appears in bytes and is declared. A single-character name is not searched across the project.
- **Declaration** — a node whose type ends with `_declaration`, `_definition`, `_declarator`, `_item`, `_signature`, `_spec`, parameter, enum element, `type_alias`; its name is the `name`/`pattern`/`declarator` field or the first name among children. In a file, the outermost declarations of the name are taken (multiple — overloads).
- **Limits**: a file larger than 1.5 MB is not read; no more than 400 parsed files for search, 20,000 candidates, 50 declarations, 300 usages; file parsing is cached for the duration of the search (up to 256 files).

By language families:

| Languages | Where it searches | Project file extensions |
|---|---|---|
| Kotlin, Java, Groovy | imports → this file → folder neighbors → imports with `*` → project | `kt` `kts` `java` `groovy` |
| JavaScript, TypeScript, TSX | imports and `require` → this file → project | `ts` `tsx` `js` `jsx` `mts` `cts` `mjs` `cjs` |
| others | this file → project | current file extension |

**Kotlin, Java, Groovy**:

- An import naming the name (or its `as`-alias) resolves whether it is found or not: JDK and libraries are not here.
- Full name `a.b.C` — file `a/b/C.*`; `a.b.function` — package folder files; `a.b.C.member` and `Outer.Inner` — in the class file.
- `Type.member` (owner with capital letter): member is searched in the type file; if not found, the type itself.
- On line `import`/`package`, an unfound full name leads nowhere.
- Class found by filename, but declaration in it is not parsed — the file opens without a line.

**JavaScript, TypeScript**:

- Bindings: `import X from`, `import { a as b } from`, `import * as ns from`, `import type`, `const x = require('…')`, `const { a, b: c } = require('…')`, `await import('…')`.
- Module: relative and absolute path; `paths` and `baseUrl` from the nearest upward `tsconfig.json`/`jsconfig.json`; `node_modules` up through folders, including `@types/…`. Module file: the path itself; with extension `ts`, `tsx`, `d.ts`, `js`, `jsx`, `mts`, `cts`, `mjs`, `cjs`, `json`, `vue`, `svelte`, `css`, `scss`; `.js` → `.ts`/`.tsx` (and `jsx`→`tsx`, `mjs`→`mts`, `cjs`→`cts`); folder — `types`, `typings`, `module`, `main` from `package.json`, then `index.*`.
- Export is searched in the module by traversing `export … from` up to 6 files deep; `default` — `export default` and its name declaration; `ns.member` — in the namespace module. An import whose module is not found leads nowhere.

**Path in string** (any language `.code`): in JS/TS first as a module; otherwise a path with `/` or `.`, existing relative to the file's folder or project root, opens the file.

**Usages**: local name (declared inside a function) — within its scope in this file; others — in this file and across project files, by name only (a homonym from another class is also in the list), not in comments and not in strings.

**Markdown links** (outside code blocks and inline code; answer is known immediately, without background search):

- Forms: `[text](url)`, `![image](url)`, `[text][label]` and `[label]` with line `[label]: url`, the definition line itself, `<https://…>`, bare `http(s)://…` (trailing sentence punctuation is not part of the address).
- `http://`, `https://` — page in browser. `file://` — path. Any other scheme (`mailto:`, `ftp:`) leads nowhere.
- Path: relative — from the file's folder; with `/` — absolute, then from the open folder (as on GitHub); `~` expands. The file must exist and not be a folder, otherwise there is no link.
- `#L12` — file line. One `#heading` — header of this file with an anchor as on GitHub (lowercase, punctuation removed, spaces to hyphens); does not work for unsaved files.

**YAML** (both `.code` and `.light`; file up to 500,000 lines, saved to disk):

- `*name` leads to `&name` — nearest above, then below.
- On `&name` — list of all lines with `*name`; one — immediate jump.
- Name — letters, digits, `_`, `-`, `.`, `/`. The sign must start the value (after space, tab, `[`, `{`, `,`, `:`), not stand in a word (`a*b`) and not in a comment.

How it works: `Navigation.Query` (captured on the main thread) → `Navigation.resolve` → `Resolver.run` → `Navigation.Result` (`targets`, `usages`, `web`); `Ticket` cancels unnecessary search; `SyntaxTree.outline` and `occurrences` parse the file from disk with a separate parser in any thread; `EditorView.hoverLink`, `follow`, `arrive`; `AppDelegate.follow`, `choose`. No compiler and no index: a package is considered a folder, a module is a path, the rest is a file search that declares the name.

## Verification

- `MODEST_DUMP=<file>` — lines `@language` (mode), `@errors` (`12:3 message | …`), `@folds` (`3-10 14-20 rows N top M`), `@link` (`line:columns -> file:line`, `usages`, URL; `opened <url>` after following a web link), `@choice` (list location lines), `@outline` (popup lines, `<` — selected).
- Steps `MODEST_DO`: `decl:L:C` (caret and Go to Declaration), `hover:L:C` (hover with ⌘) — after them `wait:600`: background search; `choice:N` (Nth list line, starting from 1); `outline:` (show) and `outline:N` (select line, starting from 0); `fold:L`, `click:L` (chevron); `goto:L:C`; `profile` with `MODEST_TRACE=1` — mode in trace (`swift-tree`, `swift-pending`, `json-lines`, `xml-light`, …).
- Variables: `MODEST_OUTLINE=<png>` — snapshot of Outline list and line `@outline` without showing popup; `MODEST_PARSE_BUDGET_US` — parsing budget for editing; `MODEST_CHECK_PAINT=1` — verification of partial repainting.
- Arguments: `-fullJSONParsing YES`, `-syntaxErrors NO`, `-foldImports NO`, `-foldComments YES`.
- Debug run does not open the browser. Link under ⌘ and location list hooks are invoked as actions, not by real mouse.
- Fixtures for Go to Declaration and `run.sh` — `output/navigation-lab/` (`fx/kt`, `fx/ts`, `fx/pipelines.yml`).
- Tests: `FileTypeTests`, `GrammarEditTests`, `StructuredLightTests`, `MarkupLightTests`, `FoldingTests`; end-to-end — `scripts/test-integration.py`. Large files — [testing.md](../testing.md#large-xml-and-html).
