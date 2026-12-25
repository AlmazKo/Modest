# Rendering, scrolling, and startup

Modest draws the editor, CSV tables, and rendered Markdown with Metal. This chapter explains how it builds and schedules frames, draws glyphs and carets, scrolls content, applies themes, and traces startup. See [performance](../performance.md) for measurements and budgets and [pixel regression tests](../testing.md#pixel-regression-tests) for visual checks.

Related chapters cover [editing](editor.md), [syntax highlighting](syntax.md), the [file tree](tree.md), [documents](documents.md), [table and Markdown views](views.md), and [window controls](window.md).

## Metal pass

A frame is an array `Instance`, drawn in a single pass. No other primitives exist.

- **`Instance` — 32 bytes**: `x, y, w, h, u, v` (`Float`, pixels), `color` (`UInt32`), `pad` (`UInt32`). The shader reads the same layout as `Inst { float2 pos, size, uv; uint color, pad }`.
- **Rectangle or glyph is decided by `u`**: `u < 0` — solid rectangle of color `color`; otherwise `u, v` — top-left pixel of the glyph in the atlas, and `w, h` — both screen size and readable atlas chunk size.
- **`pad == 1` — glyph with its own colors** (emoji, image): read from the second texture, only alpha is taken from `color`. Otherwise, the glyph is coverage from the first texture, multiplied by alpha `color`, color is `color`.
- **Color is packed with R in the lower byte, alpha in the upper**; `rgb(_:_:)` derives it from `0xRRGGBB` in `Theme.swift`.
- **Coordinates are drawable pixels, origin at top-left**; viewport size is passed to the vertex shader via a second buffer (`SIMD2<Float>`).
- **Quad is a triangle strip of 4 vertices**, one instance per `Instance` (`instanceCount`); no geometry vertex buffer, angle is computed from `vertex_id`.
- **Texels are read `read(uint2(uv))`, without sampler or filtering**: glyph maps pixel to pixel.
- **Order is array order** (painter's algorithm): no depth buffer, later additions lie on top. Blending is standard alpha (`sourceAlpha` / `oneMinusSourceAlpha`; destination alpha `one` / `oneMinusSourceAlpha`).
- **Target format is `bgra8Unorm`**, layer in sRGB. Pass starts with clearing to background color (`loadAction = .clear`).
- **Without `batches` — one draw call per frame** with the view atlas. With `batches` — one call per `GPU.Batch` (`count` consecutive instances with their two textures, `baseInstance` — where they start); batches exceeding the array end are skipped.
- **Instance buffer — one of three slots in rotation** (`FrameSlot`): slot is occupied until its command buffer completes (semaphore), grows up to `max(bytes × 2, 64 KB)` and does not shrink, `storageModeShared`.
- **Encoding — only on the main thread** (`@MainActor`).

Structure: `GPU.device`, `GPU.queue`, `GPU.pipeline` (functions `vs`/`fs` from `Sources/Shaders.metal`), `GPU.pass(_:_:width:height:atlas:batches:)` returns uncommitted `MTLCommandBuffer`; `GPU.warmUp` — see “Launch”.

Why: the entire frame is a single instanced call, assembled in fractions of a millisecond (comment on `GlyphAtlas`). The layer is a bare `CAMetalLayer`, not `MTKView`: MetalKit and ModelIO do not add startup load.

## Editor Glyph Atlas

Editor text is monospaced: each character is a CoreText bitmap in an atlas cell.

- **Atlas key — `AtlasKey`**: family, style, bold style, ligatures, size in pixels (`Settings.fontSize × scale`), line spacing. A different key means a different atlas.
- **Cell**: width is the rounded advance of the letter 'M', at least 1; height is `(ascent + descent + leading) × lineSpacing`, rounded. The baseline centers the font line in the cell.
- **Coverage texture** starts at 1024 × 1024 in `r8Unorm`, with one slot per cell.
- **Image texture (`pictures`)** starts at 512 × 512 in premultiplied `bgra8Unorm`. It holds glyphs from the color font (`traitColorGlyphs`). The shader divides the color back by alpha.
- **Four styles**: regular, bold, italic, bold italic (`Settings.fonts`); style is the lower 2 bits. A family without bold or italic gets what CoreText returns, otherwise regular.
- **ASCII 33…126 of the regular style is rasterized into `init`** — the first frame finds them ready. The rest are on first access (`slot`), with a system fallback font.
- **Two cells are occupied by**: a surrogate pair, a character with selector `U+FE0F`, a wide character (`isWideUnit`), and any color glyph (centered in two cells). A pair of cells is always on the same grid row.
- **Font smoothing**: Core Text draws glyphs and ligatures using the gray levels of the theme's default text and background. Each bitmap is converted to coverage once, so syntax colors share the same mask. Subpixel quantization stays disabled.
- **Ligatures** (when enabled in settings and the line is drawn without a column map): a series of 2…8 characters `!#$%&*+-./:;<=>?@\^_|~[]{}` of the same kind, not broken by a line break and not under a link, is passed to CoreText as a whole. If the font returns one glyph per character, all from the requested font and not those for individual characters, the series is placed in the atlas as a row of cells, one per character; each glyph is placed at the start of its cell. The result (and failure, `-1`) is cached by series and style.
- **Overflow** rebuilds the frame from an empty atlas. If a single frame still needs more slots, only the texture that ran out of space doubles in each dimension, up to 8192 for coverage and 4096 for color.
- **Underline and strikethrough** are rectangles: `underlineY`, `strikeY`, `lineThickness` calculates the atlas from font metrics.
- **One atlas for all Metal views** (`EditorView.sharedAtlas`, yields `EditorView.atlas(scale:theme:)`): editors of all tabs, table, page. The atlas is replaced when the font key or the two gray levels change. Theme changes preserve table column widths.

How it works: `GlyphAtlas` (`slot`, `ligature`, `ligatureSlot`, `rasterize`, `shape`, `forget`), `AtlasKey.current(scale:)`.

Why bitmaps, not SDF or curves: font size changes rarely, glyph is rasterized once and occupies one tile; CoreText preserves system hinting — text is pixel-perfect like in other Mac apps, while SDF blurs at these sizes. The cost is the grid: proportional fonts and scripts with connected glyphs do not fit into cells.

## Prose Atlas

Text is not in cells — Markdown page prose — takes glyphs from `ProseAtlas`.

- **One per application** (`ProseAtlas.shared`), created on first access.
- **Coverage — `r8Unorm` 2048 × 2048, colored glyphs — `bgra8Unorm` 1024 × 1024.**
- **Each glyph has its own rectangle**: bounding box plus one pixel of padding on each side; packing by shelves (left to right, new shelf — based on the height of the tallest in the previous one).
- **Key — font (PostScript name and size) and glyph number**; fonts are numbered as encountered (`index(of:)`), because the run font is chosen by CoreText.
- **`Slot`** returns atlas location (`u, v, w, h`), offset from pen on baseline (`dx, dy`, y down) and image flag. Glyph without ink (space) — `nil`; glyph smaller than texture — also `nil`.
- **Overflow** — like `GlyphAtlas`: forget everything, `didReset`, rebuild frame (`MetalCanvas.otherAtlasReset`).

How it works: `ProseAtlas.slot(font:glyph:)`, `rasterize`; added to page frame as separate `GPU.Batch`. Page layout — [views.md](views.md).

## Editor Frame

`EditorView.build` repopulates `inst` every frame; only visible lines are included.

- **Visible lines**: screen rows from `scrollY / cellH` to `(scrollY + viewH) / cellH`; row is a file line, or with wrapping or folding — row `WrapLayout`. Folded lines (0 rows) are skipped.
- **Before assembly**: change popup position (`placePeek`), caret lines (`caretLinesMoved`), `clampScroll`.
- **Without wrapping, line text is taken no further than the right edge** (`displayLine(…, columns: (scrollX + W) / cw + 8)`), and the character loop breaks as soon as `x` exceeds text width. Character left of gutter is not drawn, but occupies a column.
- **Tab — to next column divisible by 4** (`tabWidth`); characters ≤ 32 and `0x7F` do not produce glyphs.

Instance order (lower in list — higher on screen):

1. Block guide between matching brace at caret and its pair — only with empty selection and when pair is beyond adjacent line; thickness `max(1, scale)` px.
2. For each visible line, top to bottom:
   1. current line highlight across full text width (`theme.currentLine`) — only with empty selection;
   2. line flash after navigation (`theme.link`, alpha `0x66 × left²`, fades in `flashTime` = 1 s);
   3. differing line segments while change popup is open (`theme.modified`, alpha `0x50`);
   4. search matches (`theme.searchMatch`);
   5. highlight the main caret, then the others (`theme.selection`); in a non-last line of the selection, it is one cell longer than the text;
   6. cells of matching brackets (`theme.matchedBrace`);
   7. fill the line that highlighting called "with background" (`tokenize` returned `true`): `theme.fg` with alpha `0x0E`;
   8. syntax error wave (except for the line currently being typed in);
   9. line characters; under a series of "toned" cells (code in a Markdown line) — `roundedFill`, inserted into the array before its glyphs; under a character — underline (link, style) and strikethrough;
   10. `↵` at the end of the line, if invisible characters and line endings are enabled;
   11. at the head of a folded block — a rounded badge 3 cells wide with `…`.
3. Gutter (not in `excerpt`): on `scrollX > 0` — background fill over scrolled-away text and re-highlight the current line; vertical ruler `max(1, scale / 2)` px; per line — number (current line in text color, others `theme.lineNumber`), color square (`smoothFill`), fold chevron (always at a folded block, for others — while pointer is over the gutter), change marker against git HEAD (strip `max(3, 4 × scale)` px wide with rounded ends of the series; short transverse dash where lines are deleted).
4. Carets — only in the off-screen snapshot; on screen they are layers (see "Carets").
5. Minimap, if enabled and the file is fully loaded: background, visible area frame (`theme.fg`, alpha `0x16`), change markers, series of characters of one kind (character — 1 × 1 unit, line — 2 units, unit — `max(1, scale)` px; first 90 columns).
6. Scrollbar thumb (`ScrollBar.fill`) — absent when minimap is present and in `excerpt`.
7. Syntax error markers at the right edge (5 × `scale` px wide).
8. Found markers at the right edge — no more than ~2000 per file (every `count / 2000`th match).

- **Character color** — `theme.kinds[kind]`, under a link — `theme.link`; bold and italic — atlas font weight, underline, strikethrough, and tone — flags `Kind.styles`.
- **Invisible characters** (`Settings.showInvisibles`) are drawn with a replacement glyph in color `theme.fg` with alpha `0x78`: all, only in selection, or only trailing (`Settings.whitespace`).
- **`excerpt`** (old lines in the change popup) — same `build` without gutter, carets, strips, or wrapping; background — theme with 10% of color `modified`.
- **`maxCols` counter** (widest seen line) grows during rendering and sets the horizontal scroll limit.

How it works: `EditorView.build(onScreen:)`, `rect`, `glyph`, `render` (build, repeat on `atlas.didReset`, `GPU.pass`), `drawFrame`. What token types are — [syntax.md](syntax.md); folding, selection, search — [editor.md](editor.md).

## Rounded corners and wavy underlines

The renderer only knows rectangles, so everything round is assembled from them.

- **`roundedFill(x, y, w, h, color, scale:)` — stepped**: radius `max(2, 2 × scale)` px (no more than half the sides), each corner is rows of 1 px, each shorter along the arc than the inner one. The box is shorter by `max(1, scale)` px at the top and bottom so that badges of adjacent lines do not merge. Used to draw: code background in a line, folding badge, scrollbar thumb.
- **`smoothFill(x, y, w, h, radius, color)` — smoothed**: each pixel of the arc is its own 1 × 1 rectangle with alpha by coverage (4 × 4 sample grid), the solid part of the row is one rectangle. For shapes where steps are visible: color square in the gutter, page code block.
- **Change marker ends** are rounded with the same technique as `roundedFill`, but only on the relevant side of the series.
- **Error wave** — alternating rectangles `max(2, 2 × scale)` px wide and `max(1, scale)` px thick, every other shifted down by the thickness; not narrower than one cell; runs under the underline, along wrap rows.
- **Folding chevron** — diagonals of `max(1, 1.3 × scale)` px squares, arm `3.5 × scale` px.

How it works: free functions `roundedFill`, `smoothFill` in `Scrolling.swift` (common for editor, table, and page); wave, chevron, and markers are in `EditorView.build`.

## `MetalCanvas`

Everything that takes the editor’s place but is not the editor (`GridCanvas`, `PageCanvas`) inherits `MetalCanvas`.

- **Base provides**: its own `CAMetalLayer`, shared atlas (`atlas`), theme, scale, pixel size (`viewW`, `viewH`), arrays `inst` and `batches`, `redraw()`, `drawWithScreen()`, `snapshot()`.
- **Subclass overrides**: `build()` (fill frame), `styleChanged(atlasChanged:)`, `sizeChanged()`, `otherAtlasReset()` (foreign atlas restarted — rebuild frame).
- **Style updates** (`restyle`) on `Settings.changed`, backing property changes, appearance changes, and on entering the window.
- **Hidden canvas gets a new 1 × 1 layer**; on show, drawable size is restored and frame is set.
- **Frame**: `build()`, on atlas reset — again, `GPU.pass`, `commit`, `waitUntilScheduled`, `present`.
- **Differences from editor**: after resize, canvas sets normal `redraw()` (editor draws immediately, see below); canvas has no caret layers or line flash.

How it works: `MetalCanvas.swift`; `EditorView` holds its own copy of the same mechanics (layer, `redraw`, display link, snapshot) and does not inherit `MetalCanvas`. What table and page draw — [views.md](views.md).

## Frame scheduling

AppKit does not reach backing layer `CAMetalLayer` with its own drawing cycle, so the view sets frames itself.

- **`redraw()` — frame at the end of the current run loop turn** (`RunLoop.main.perform`, modes `.common`), no more than one per turn. This is the path for typing, clicks, and anything that changes state at once.
- **`drawWithScreen()` — frame on the next screen update** via view’s `CADisplayLink`. This is the path for scrolling and line flash.
- **While display link is not paused, `redraw()` goes to `drawWithScreen()`**: frame will draw on the nearest update.
- **Display link is created on the first movement** and pauses after 7 consecutive updates without a frame request (`idleRefreshes > 6`). Static text does not consume frames.
- **Fallback**: if the screen is not called within 50 ms (window off-screen), the requested frame is drawn via timer `asyncAfter`.
- **Each frame is rendered with a transaction** (`presentsWithTransaction = true`; `commit`, `waitUntilScheduled`, `present`): the frame is applied together with other window changes.
- **Frame is not drawn** when size is zero, view is outside the window or hidden, or `nextDrawable()` returned `nil`.
- **Same size in `setFrameSize` — no action** (except when pixel size is still unknown). New size: recalculate `viewW`/`viewH`, `drawableSize`, mark wrapping as stale; editor that already had a size and whose window is visible draws a frame immediately, without waiting for the next cycle.
- **Changing `topInset`** (toolbar strip height above text) shifts `scrollY` by the same amount — text on screen does not move — and sets `redraw()`.
- **Hidden editor** (`viewDidHide`) and **editor leaving the window** (tab switch) receive a new 1 × 1 layer (`dropDrawables`); upon return `drawableSize` is restored.
- **Editor outside window “sleeps”** (`suspendIfDetached`): immediately if file has line index, otherwise after 2 s; rendering caches are cleared (`inst`, minimap, wrapping, token views), `redraw()` does nothing for sleeping editor. Returning to window wakes it. What is preserved — [tabs.md](../tabs.md#memory-used-by-background-tabs).
- **`redraw()` of editor also** unfolds the fold containing the caret, and reports position and error at caret to status bar.

How it works: `EditorView.redraw`, `drawWithScreen`, `screenRefresh`, `drawFrame`, `setFrameSize`, `resizeDrawable`, `dropDrawables`; `ScreenTicks` / `CanvasTicks` — weak layer between display link and view (link holds target strongly, through it closed view still goes away).

Why:
- Frame with transaction right after normal one waits for drawable exactly one second, so rendering method is one for all frames, and repeated `setFrameSize` with same size (AppKit sends it on each layout pass) does not produce a frame.
- Display link, not frame on scroll event: two events fall into one screen update and none into the next — scrolling jerks. Link runs at screen frequency (120 on ProMotion).
- Layer returns issued drawables only when it itself disappears; reducing it is insufficient. Full-size drawables cost ~20 MB GPU for background tab and 33 MB for hidden editor on Retina.

## Scrolling

Each view keeps its own `scrollX` and `scrollY` offsets in pixels. All views share gesture handling and scrollbar drawing. `ScrollBar.fill` appends thumb rectangles directly to the frame’s instance buffer.

- **Precise gesture (trackpad)**: delta in points × `scale`. **Mouse wheel**: delta × cell height (for table — row height).
- **Gesture moves along one axis** (`WheelAxis`): the axis is chosen when the sum of absolute deltas on one axis reaches 3; before that, movement follows the majority direction. A new touch (`began` / `mayBegin`) resets the axis choice; inertia after finger lift preserves the gesture axis. This does not apply to the mouse wheel.
- **Inertia is provided by the system**: it generates events with decaying deltas; there is no custom physics in the code. Text shifts immediately, displayed on the next screen update (`drawWithScreen`).
- **Vertical boundaries**: from `−inset` (`scrollY` is the first line immediately below the toolbar) to `totalRows × cellH + 4 × cellH − viewH` — 4 lines of padding remain below the last line.
- **Horizontal boundaries**: from 0 to `(maxCols + 4) × cellW + gutterW − textW`; with word wrap, `scrollX` is always 0. The gutter does not scroll horizontally.
- **Locking occurs at the start of frame assembly** (`clampScroll` in `build`), not in the event handler.
- **Caret following** (`scrollToCursor`): the caret line stays close to the top (below the toolbar) or bottom; horizontally, it maintains a 4-cell margin.
- **Editor scrollbar is vertical only**; it is hidden when content fits, minimap is enabled, or this is `excerpt`. The track starts below the toolbar.
- **Thumb**: length `room² / content`, not shorter than `24 × scale` px and not longer than the track; width `4 × scale` px, under pointer or during drag — `8 × scale`; color — `theme.fg` with alpha `0x40`, active — `0x70`.
- **Pointer captures a strip `14 × scale` px from the right edge.** Clicking the thumb drags it from the grab point; clicking the track centers the thumb under the pointer.
- **Minimap replaces scrollbar**: click and drag moves the center of the visible area to the click point; content above the view scrolls in the minimap at a speed that aligns its end with the text end at the bottom.
- **Table** uses the same `ScrollBar` on both axes (bottom is `across: true`), page scrolls vertically.

How it works: `WheelAxis.deltas(of:)`, `ScrollBar` (`thumb`, `take`, `offset`, `fill`, `reach`) in `Scrolling.swift`; `EditorView.scrollWheel`, `scroll(dx:dy:precise:)`, `clampScroll`, `scrollThumb`, `scrollDrag`, `miniRange`, `miniScroll`.

Why one axis: fingers do not move strictly straight, and a fast downward swipe would otherwise drag text sideways. Why shared code: the strip and gesture feel must not differ between the editor and what replaces it.

## Carets

Carets are the only element in the editor area not drawn by Metal: Core Animation layers on top of the Metal layer.

- **Shape** (`Settings.caret`): `bar` — a `max(2, 2 × scale)` px bar before the character, cell height; `underline` — a line of the same thickness under the character, cell width; `block` — a cell over the character with 0.4 alpha.
- **Color is `theme.cursor`.**
- **Shown** only when the window is key, the editor is the first responder, the window is visible (occlusion), and there is no pending IME input (`marked`). Otherwise, layers are removed.
- **Caret hidden under the gutter is not drawn**; the frame is clipped to the text width (the minimap does not receive it).
- **Blinking is a system transparency animation** on the layer: discrete values 1 → 0 → 1, period 1.06 s (visible and hidden for 0.53 s each), infinite. No smooth fade-out.
- **All carets blink together**: when any caret moves, the animation is restarted for all — only the just-moved caret is visible.
- **Layers are updated in `drawFrame`** after frame assembly, without implicit animations; if frames have not changed, nothing is touched.
- **Changing shape or theme** resets `caretsShown` — layers are set up again.
- **No carets in off-screen snapshot** (background window); `MODEST_CARET=1` draws them in the frame as a rectangle (block — with alpha `0x66`).

How it works: `build(onScreen: true)` calculates `caretFrames` in points, `updateCaret` lays out `caretLayers` as sublayers of `metalLayer`, `blink()` — `CAKeyframeAnimation`, `stopBlinking`, `focusChanged`.

Why: blinking does not rebuild text and does not use a drawable — it is driven by the system, without a timer. Multiple carets and commands on them — [editor.md](editor.md).

## Themes and Settings

- **`Theme`** — a set of packed colors: background, text, line numbers, current line, selection, caret, found, modified, added, matching bracket, guide (line number color with alpha 150), error, link, and `kinds` — color by token type.
- **Three families of two themes**: `IDEA` (`ideaLight` / `ideaDark`), `IDEA Classic / Darcula`, `GitHub`; unknown name — `IDEA`. Selection — `Theme.named(Settings.themeFamily, dark:)`.
- **Dark or light — based on `effectiveAppearance` appearance**; mode `Settings.appearance` (`system` / `light` / `dark`) sets `NSApp.appearance`, at startup — before window creation.
- **Any setting sends `Settings.changed`**]; each `EditorView` (`reloadStyle`) and `MetalCanvas` (`restyle`) re-reads scale, theme, and the rest, compares `AtlasKey` and sets the frame. The same functions are called on appearance change, screen change (backing scale), and window entry.
- **Font, weights, ligatures, size, spacing** are part of `AtlasKey`: changing them creates a new common atlas. Editor size — 8…48 pt, default 12 (⌘+/⌘− change by 1, reset — 12); spacing — 1.0…3.0, default 1.1; empty family — system monospace font.
- **Ligatures are disabled by default** (`d.bool(forKey: "ligatures")`).
- **Caret shape, wrapping, line numbers, minimap, invisible characters, syntax errors** are read in `reloadStyle` into editor fields; in `excerpt` wrapping, numbers, minimap, invisible characters, and errors are always disabled.
- **Background** — `clearColor` pass; the editor paints `window.backgroundColor` with the same color.
- **Strip below the toolbar** — blur (`NSVisualEffectView`, material `.menu`) and on top of it `wash` of the theme background color with alpha 0.86; a hairline below it; status bar — theme background color (`RootView.tint`).

How it works: `Theme.swift` (`Theme`, `Settings`, `rgb`), `EditorView.reloadStyle`, `MetalCanvas.restyle`, `RootView.tint`. Settings window — [window.md](window.md).

## Window Layout

`RootView` — window content — manually lays out children in `arrange()`; `layout()` and `setFrameSize` call it too.

- **Editor occupies all content from the top of the window** (full-size content view) minus the status bar; `topInset` tells it how much of its top is covered by the toolbar (plus the height of the search strip when open).
- **Table, page (`table`) and placeholder (`notice`) start below the strip**, not hidden under it; while any of them is active, the editor is hidden (and keeps a 1 × 1 layer).
- **Frame is set only if it changed** — AppKit resets individual frames during layout.
- **Space for the status bar** is kept from launch (`keepsStatusRoom`), it itself is built later.

How it works: `RootView.arrange`, `place`. Window and toolbar details — [window.md](window.md).

## Launch

Window and first frame are shown before `NSApplication.run()`; everything not needed for the first frame — after it. Numbers — in [performance.md](../performance.md#modest-launch-and-open-budgets).

Before the first frame, in order (`main.swift`, end of file):

1. `Boot.start()` starts two background tasks (`userInteractive`):
   - **GPU**: `GPU.pipeline` (device, queue, shaders), `GlyphAtlas` for current settings and main screen scale (`Boot.scale` — from `CGDisplayCopyDisplayMode`, without AppKit), `GPU.warmUp` — one pass 8 × 8 into a private texture with completion wait;
   - **file**: command-line argument (first, not starting with `-`) or last file from `State` — read, decode, detect language, prepare parse tree (for JSON — only if the file is not read in two passes and not “large JSON”).
2. `NSApplication.shared`, `Settings.appearance.apply()`, delegate.
3. `showWindow()` in `autoreleasepool`:
   - window 1000 × 680, frame from `windowFrame` in defaults (if it is on some screen), otherwise centered;
   - first `Doc` with `EditorView` — here the main thread waits for the GPU task (`Boot.takeAtlas`);
   - `Boot.takeFile()` — waiting for the file; no file — editor is hidden from the start and does not request a frame sized to the window;
   - `RootView`, `topInset` from saved `toolbarInset`, `keepsStatusRoom`;
   - `contentView`, then `.fullSizeContentView`, then `raiseTitleBar()`; minimum size 560 × 240;
   - `editor.load` with ready buffer and tree; large file is read later (`loadRest`), otherwise caret and scroll are restored;
   - other tabs from the previous session are created unread (only checking that the path exists);
   - `makeKeyAndOrderFront`, `editor.drawFrame()`, `CATransaction.flush()`.
4. `debugHooks()` — only with debug environment variables.

After the first frame:

- `applicationWillFinishLaunching`: menu, open folder (argument or last) — async, toolbar (`attachToolbar`: tabs, buttons, status bar), save to recent documents.
- `applicationDidFinishLaunching`: first git access, subscriptions for app activation and settings.

Rules:

- **Toolbar attaches after the first frame.** Before that, the editor sits lower by `topInset` — the height the toolbar raises the title by; after `attachToolbar`, the offset resets to zero, and the measured difference is written to `toolbarInset` for the next launch. The window frame is held (`setFrame`), text does not move.
- **Window frame is stored by its own key, not `setFrameAutosaveName`**: that one saves the frame without toolbar height, and the window would return lower each time.
- **`Boot.takeAtlas()` provides the atlas once**; if the key mismatches (different window scale, changed font), the atlas is rebuilt on the main thread.
- **First pass with the pipeline pays for shader binding** — `warmUp` pays this off the main thread.
- **Under XCTest** (DEBUG build) the window is not created: immediately `NSApplication.shared.run()`.

How it works: `Boot` (`start`, `gpuWork`, `fileWork`, `takeAtlas`, `takeFile`, `scale`, `argument`, `restored`), `AppDelegate.showWindow`, `attachToolbar`, `raiseTitleBar`. File and encoding reading — [documents.md](documents.md).

Why: toolbar assembly costs a third of startup (comment on `RootView`); status bar is built with it, and space for it is reserved in advance so text does not shrink visibly.

## Tracing

- **`MODEST_TRACE=<any value>`** enables `Trace.mark`: line in stderr like `  87.6 ms  label`, time — from process start (taken from kernel via `sysctl`), not from `main`.
- **Launch markers in order**: `main`, `NSApplication`, `window created`, `editor view (waits for GPU + atlas)`, `window configured`, `window ordered front`, `first frame presented`, `menu`, `did finish launching`.
- **Each editor frame**: `frame, N lines, drawable waited M ms, y <scrollY>`; canvas frame — `canvas frame, drawable waited M ms`. Waiting about 1000 ms indicates mixing of frame output methods.
- **`MODEST_TRACE=exit`** — exit immediately after the first frame.
- **`MODEST_TRACE=metal`** — additionally instance buffer growth (`metal buffer <bytes>`) and, at step `profile`, `metal allocated <bytes>` device.
- **`MODEST_TRACE=tree`** — additionally reading file tree folders.
- **Step `profile`** (`Trace.sample`) writes editor state, highlight mode, line count, current and peak `phys_footprint` of the process.
- Other markers: `tab suspended` / `tab resumed`, `open <name>`, `whole file read…`, `git …`, `page compose…`, `table …`, `autosave commit …`.

How it works: `Trace.mode`, `Trace.mark`, `Trace.sample` in `Trace.swift`.

## Verification

See [integration tests](../testing.md#integration) for the debug launch settings and test steps.

| What | How |
|---|---|
| Editor frame to file | `MODEST_SNAPSHOT=<png>` — offscreen frame (`EditorView.snapshot`), nearby `<png>.window.png` (window, without button glass), `<png>.table.png`, `<png>.page.png`, `<png>.preview.png` |
| Caret in snapshot | `MODEST_CARET=1` |
| Folding chevrons in snapshot | `MODEST_GUTTER_HOVER=1` |
| Line flash in snapshot | `MODEST_FLASH=<seconds>` — fade duration |
| Active toolbar strip in background window | `MODEST_BAR_ACTIVE=1` |
| Real window | `MODEST_HOLD=1` — do not exit; after 3 s `screencapture -x -o -l <window ID>` |
| Time and drawable wait | `MODEST_TRACE=1`, lines `frame` / `canvas frame` |
| Launch | `MODEST_TRACE=exit` |
| Frame build time | step `bench` in `MODEST_DO` (`frame`, `scroll-jump`, `scroll-smooth`, `type`, `newline`, `undo`; `bench-read` — no edits, with search); `MODEST_BENCH_ALL=1` — all measurements individually |
| Scroll to line | step `scroll:N`; for table `tablescroll:R`, `tablebar:N`; for page `pageline:N` |
| Scroll inertia | step `glide:N:dy` — N steps of `dy` items with uneven interval 4–12 ms; numbers are meaningful only in the active window |
| Memory | step `profile` with `MODEST_TRACE`, `MODEST_TRACE=metal` |
| Render settings | launch arguments: `-fontSize`, `-fontFamily`, `-lineSpacing`, `-caret bar\|underline\|block`, `-theme`, `-appearance`, `-ligatures YES`, `-minimap YES`, `-softWrap YES` — not as a toggle step |
| Pixel regression | `python3 scripts/test-render.py`, see [testing.md](../testing.md#pixel-regression-tests) |

Not checked by hooks: caret flickering and layers (absent in snapshot), toolbar glass, smooth scrolling in background window (macOS updates it less frequently).
