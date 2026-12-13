# Censor-texture mosaic for the Pixelate tool

## Overview
- The Pixelate tool (P) currently replaces the region with averages of 2–64 px blocks (default 12). On large
  screenshots the blocks are tiny compared with the content. At fit zoom the canvas downsamples with smoothing,
  so the result reads as a soft blur, and text inside the region stays legible (reproduced: a 56 px
  "Password: hunter2-1234" pixelated at 12 px stayed readable).
- The user wants a stock "censor texture" look instead (reference: a grid of large, sharp-edged grey tiles in
  random light-to-dark shades). Nothing of the original shows through.
- Behaviour: drag a region, see the mosaic live on the canvas (while dragging and while moving the slider),
  Apply (Return) bakes exactly what the preview showed into the bitmap as one "Pixelate" undo step, and
  Cancel (Esc) discards it. The tool stays destructive.
- Also: above 100% zoom the canvas draws the bitmap with nearest-neighbour scaling, so tiles (and screenshot
  pixels) stay crisp. Export is unchanged.

## Context (from discovery)
- `Sources/SkitchoCore/Ops/ImageOps.swift`: `pixelate(_:rect:blockSize:)` (block averaging, `pixelRegion`, `makeContext`).
- `Sources/SkitchoCore/Editor/EditorModel.swift`: `pixelate(rect:blockSize:)` → `performImageOp("Pixelate")`.
- `Sources/SkitchoUI/Canvas/PixelateToolController.swift`: region drag, `blockSize` (2...64, default 12), apply/cancel, overlay (blue tint plus dashed outline).
- `Sources/SkitchoUI/Panels/PixelateBar.swift`: block-size slider plus Apply/Cancel.
- `Sources/SkitchoUI/Canvas/CanvasView.swift`: wires the controller and bar (`syncPixelateBar`); `draw(_:)` calls `DocumentRenderer.draw` with `scale: zoom` and sets no interpolation quality.
- Tests: `Tests/SkitchoCoreTests/ImageOpsTests.swift` (pixelate cases ~L56–100, L358, L365), `HostileInputTests.swift:197`, `EditorCommandTests.swift:211,251`, `Tests/SkitchoUITests/PixelateToolTests.swift`.
- Conventions: logic in Core (AppKit-free), thin UI; the only y-flip is in `DocumentRenderer`; colours come from tokens (tile greys are computed shades, not hex literals); Swift Testing; serial tests.

## Development Approach
- **testing approach**: TDD (tests first), as the user's development rules require.
- complete each task fully before moving to the next; make small, focused changes
- **CRITICAL: every task MUST include new/updated tests** for the code it changes (success and error cases)
- **CRITICAL: all tests must pass before starting the next task**
- **CRITICAL: update this plan file when scope changes during implementation**
- commands: `swift build --arch arm64`, `swift test --arch arm64 --no-parallel` (serial only), `swift format lint --strict --recursive Sources Tests`; SwiftPM needs the sandbox disabled.

## Testing Strategy
- unit tests in `SkitchoCoreTests` (pattern, image op, editor) and `SkitchoUITests` (controller, bar, canvas interpolation).
- no UI e2e framework in the project; the live look is checked manually (Post-Completion).

## Progress Tracking
- mark completed items with `[x]` immediately; new tasks get a ➕ prefix, blockers a ⚠️ prefix.

## Solution Overview
- **One source of truth for the tiles.** A pure Core type `MosaicPattern` computes the tile grid and each
  tile's grey from `(region, tileSize, seed)`. The canvas preview fills those rects. `ImageOps` writes the
  same rects into the bitmap. So the applied result is identical to the preview.
- **Deterministic randomness.** Shades come from a SplitMix64-style hash of `(seed, column, row)`, not from
  the system RNG, so tests are exact. The controller draws a new seed per drag (injectable for tests) and
  keeps it while you adjust, so the preview doesn't flicker when the slider moves.
- **Tile size follows the region.** The slider sets the number of rows across the region's shorter side
  (`rows`, 4...20, default 9; "Coarse" to "Fine"). `tileSize = max(minTile, ceil(shortSide / rows))` in image
  pixels, with `minTile = 2`. The grid is anchored at the region's top-left; edge tiles are clipped.
- **Opaque output.** Tiles are written opaque (alpha 255), so nothing from the original survives, including
  transparency.
- **Preview sits under annotations, like the result.** `DocumentRenderer.draw` gets an optional
  `afterBase: ((CGContext) -> Void)?` hook, called right after `drawBase` (in document space). The canvas passes
  the active controller's new `underlay(in:zoom:)` (a default no-op in `ToolController`). The pixelate
  controller fills the tiles there and keeps only the dashed outline in `overlay`. Arrows and text over the
  region stay visible in the preview, exactly as after Apply.
- **Crisp zoom.** `CanvasView` sets `interpolationQuality = .none` for zoom > 1, otherwise `.high`.
  `DocumentRenderer.flatten` (export) keeps `.high`.

## Technical Details
- `MosaicPattern` (new, `Sources/SkitchoCore/Ops/MosaicPattern.swift`):
  - `rowsRange = 4...20`, `defaultRows = 9`, `minTileSize = 2`, shade range `grayRange: ClosedRange<UInt8> = 90...242`
    (matches the reference: mid-dark to near-white, no pure black or white).
  - `tileSize(forShortSide:rows:) -> Int`: `rows` is clamped to `rowsRange`, and the result is `max(minTileSize, ceil(shortSide/rows))`.
  - `struct Tile: Equatable, Sendable { rect: CGRect; gray: UInt8 }` (rect in document space, whole pixels).
  - `tiles(in region: CGRect, tileSize: Int, seed: UInt64) -> [Tile]`: region is an integral rect. Tiles cover it exactly with no overlap, row-major.
  - `gray(seed:column:row:) -> UInt8`: hash mixed into `grayRange`.
  - `tiles` rounds the region to `.integral` first and clamps `tileSize` to `max(region.width, region.height)` (no
    `x += tileSize` overflow for `Int.max`). The grid starts at the region's top-left corner.
  - `static func cgColor(gray: UInt8) -> CGColor`: sRGB `CGColor(colorSpace: sRGB, components: [g/255, g/255, g/255, 1])`.
    The preview uses this, so its grey matches the sRGB RGBA8 bitmap that `ImageOps` writes.
- `ImageOps.pixelate(_ document:, rect:, tileSize:, seed:)` replaces the block-average version. It throws
  `.invalidArgument` for `tileSize < 1` and `.invalidRect` as today. The region is converted with `imageOrigin`
  (as today) and every tile from `MosaicPattern.tiles` is filled with `(g, g, g, 255)`. Elements are untouched. The grid starts at the top-left of the clipped
  integral region (`pixelRegion`), the same rect as the controller's `clippedRegion` minus `imageOrigin`.
- `EditorModel.pixelate(rect:tileSize:seed:)`: same `performImageOp("Pixelate")`.
- `PixelateToolController`:
  - `rows` replaces `blockSize` (clamped to `MosaicPattern.rowsRange`, `stateDidChange` plus `needsDisplay` on change).
  - `seed` is set on each `mouseDown` from `seedSource: () -> UInt64` (init parameter, default `{ UInt64.random(in: .min ... .max) }`).
  - `tileSize: Int?` comes from `clippedRegion` (shorter side), and `previewTiles: [MosaicPattern.Tile]` from `clippedRegion`, `tileSize` and `seed`.
  - `apply()` calls `editor.pixelate(rect: clippedRegion, tileSize:, seed:)`.
  - `underlay(in:zoom:)`: fills `previewTiles` with `MosaicPattern.cgColor` and `setShouldAntialias(false)` (sharp edges at any zoom). `overlay` keeps the white plus blue dashed outline; the blue tint goes away. The preview also draws while dragging.
  - `previewTiles` is cached, keyed on (clipped region, tile size, seed), so a long thin region isn't recomputed on every frame.
- `ToolController`: new `underlay(in:zoom:)` requirement with a default empty implementation in an extension.
- `DocumentRenderer.draw(..., afterBase:)`: optional closure, `nil` by default, called after `drawBase` in document space. `flatten` doesn't use it.
- `PixelateBar`: `rows` / `onRows`; slider over `rowsRange` with "Coarse" and "Fine" captions; accessibility value "\(rows) rows".
- `CanvasView`: `static func interpolationQuality(forZoom:) -> CGInterpolationQuality` (.none when zoom > 1, strictly; 100% keeps `.high`); `draw(_:)` applies it and passes `afterBase: { activeController.underlay(in: $0, zoom: zoom) }` to `DocumentRenderer.draw`; `syncPixelateBar` passes `rows`.

## What Goes Where
- Implementation Steps: code, tests and docs in this repo.
- Post-Completion: a manual look in `build/Skitcho.app`.

## Implementation Steps

### Task 1: MosaicPattern tile grid and shades (Core)

**Files:**
- Create: `Sources/SkitchoCore/Ops/MosaicPattern.swift`
- Create: `Tests/SkitchoCoreTests/MosaicPatternTests.swift`

- [x] write tests: `tileSize` (100 px short side and 9 rows → 12; clamps rows to 4...20; never below 2; 1 px region → 2)
- [x] write tests: `tiles` covers the region exactly with no overlaps, edge tiles clipped (e.g. 25×10 with tile 4), row-major order, region not at origin
- [x] write tests: same seed gives identical tiles; different seeds give different shade sequences; every gray is within `grayRange`; a 9×9 grid uses at least 5 distinct shades, and at most 15 of its 81 tiles equal their right-hand or lower neighbour (no flat patches)
- [x] write tests: `tileSize: Int.max` gives one tile with no overflow; a fractional region is rounded to `.integral`; `cgColor(gray:)` is sRGB with the expected components
- [x] implement `MosaicPattern` (constants, `tileSize`, `Tile`, `tiles` with integral/clamp, `gray` hash, `cgColor`)
- [x] run `swift test --arch arm64 --no-parallel --filter MosaicPattern`, then the full suite; must pass before Task 2

### Task 2: ImageOps.pixelate writes the censor texture

**Files:**
- Modify: `Sources/SkitchoCore/Ops/ImageOps.swift`
- Modify: `Tests/SkitchoCoreTests/ImageOpsTests.swift`
- Modify: `Tests/SkitchoCoreTests/HostileInputTests.swift`

- [x] rewrite the pixelate tests first: every pixel inside each tile equals `(g,g,g,255)` from `MosaicPattern.tiles`; pixels outside the region unchanged; region clipped to the image; transparent source becomes opaque; `imageOrigin` offset honoured; elements untouched
- [x] write a test: an unclipped rect partly outside the image gives the same pixels as the pre-clipped rect
- [x] keep and adapt the error tests: `.invalidRect` (empty or outside), `.invalidArgument` (`tileSize` 0); hostile: `tileSize: Int.max` gives a single tile without overflow
- [x] replace the block-average body with the tile fill (`pixelate(_:rect:tileSize:seed:)`) and update the doc comment
- [x] run the tests; they must pass before Task 3

### Task 3: EditorModel API

**Files:**
- Modify: `Sources/SkitchoCore/Editor/EditorModel.swift`
- Modify: `Tests/SkitchoCoreTests/EditorCommandTests.swift`

- [x] update the tests: "Pixelate" is still one undo step with that name (undo restores, redo reapplies identical pixels); invalid `tileSize` throws and registers nothing
- [x] change `pixelate(rect:tileSize:seed:)`
- [x] run the tests; they must pass before Task 4

### Task 4: DocumentRenderer afterBase hook and ToolController underlay

**Files:**
- Modify: `Sources/SkitchoCore/Render/DocumentRenderer.swift`
- Modify: `Sources/SkitchoUI/Canvas/ToolController.swift` (protocol `ToolController`)
- Modify: `Sources/SkitchoUI/Canvas/CanvasView.swift`
- Modify: `Tests/SkitchoCoreTests/RendererShapeTests.swift`

- [x] write tests: `afterBase` paints above the base image and below elements (a red fill in the hook, a rect element on top: the element's pixels are the element colour, the pixels next to it are red); `nil` renders exactly as before
- [x] add `afterBase` to `DocumentRenderer.draw`; add `underlay(in:zoom:)` with a default no-op; have `CanvasView.draw` pass the active controller's underlay
- [x] run the tests; they must pass before Task 5

### Task 5: PixelateToolController with rows, seed and live preview

**Files:**
- Modify: `Sources/SkitchoUI/Canvas/PixelateToolController.swift`
- Modify: `Tests/SkitchoUITests/PixelateToolTests.swift`

- [x] write tests: `rows` is clamped to the range and defaults to 9; a new seed per drag (injected `seedSource` sequence); the seed is kept when `rows` changes; `previewTiles` is empty with no region and non-empty during a drag; `tileSize` follows the clipped region
- [x] write tests: after `apply()` the document pixel at each preview tile's centre equals that tile's gray (preview equals result), both on a plain document and on one with `imageOrigin != 0` (after `expandCanvas(.left)` and `expandCanvas(.top)`); one undo step; Esc and Return behaviour unchanged
- [x] write a drawing test: render `DocumentRenderer.draw(..., afterBase: { controller.underlay(in: $0, zoom: 1) })` into an sRGB RGBA8 context at scale 1, apply, flatten, and compare the pixels at the tile centres (preview drawing equals result); an arrow element inside the region keeps its colour in the preview render
- [x] implement `rows`, `seedSource`/`seed`, `tileSize`, `previewTiles`, and `apply` with the new API
- [x] implement `underlay` (tile fill, sRGB, no antialiasing) and the `previewTiles` cache; trim `overlay` to the dashed outline (no tint)
- [x] run the tests; they must pass before Task 6

### Task 6: PixelateBar Coarse/Fine slider and canvas wiring

**Files:**
- Modify: `Sources/SkitchoUI/Panels/PixelateBar.swift`
- Modify: `Sources/SkitchoUI/Canvas/CanvasView.swift`
- Modify: `Tests/SkitchoUITests/PixelateToolTests.swift`

- [x] update the bar tests (construction with `rows`, error message shown); moving the slider through the canvas updates `controller.rows` and redraws
- [x] change `PixelateBar` to `rows`/`onRows` with "Coarse"/"Fine" captions (Typography and BrandColor tokens) and the accessibility value
- [x] pass `rows` in `CanvasView.syncPixelateBar`
- [x] run the tests; they must pass before Task 7

### Task 7: Crisp canvas scaling above 100%

**Files:**
- Modify: `Sources/SkitchoUI/Canvas/CanvasView.swift`
- Modify: `Tests/SkitchoUITests/CanvasMappingTests.swift`

- [x] write tests: `interpolationQuality(forZoom:)` is `.none` for 1.25, 2 and 8, and `.high` for 1, 0.5 and 0.1
- [x] implement it and apply it in `draw(_:)` before `DocumentRenderer.draw`; `flatten` (export) unchanged
- [x] run the tests; they must pass before Task 8

### Task 8: Verify acceptance criteria
- [x] the live preview shows grey tiles while dragging and while moving the slider; Apply matches the preview pixel for pixel (test from Task 5) (verified by automated tests: previewDrawingEqualsTheAppliedResultAndKeepsAnnotationsOnTop, applyMatchesThePreviewWithAnImageOrigin, livePreviewIsInDocumentDuringDrag, movingTheSliderThroughTheCanvasUpdatesRowsAndRedraws; the visual look stays a manual Post-Completion check)
- [x] about 9 rows by default on the shorter side; Coarse to Fine changes the tile count (rowsDefaultToNineAndAreClampedToTheRange, tileSizeDividesShortSideByRows, tileSizeClampsRows, rowsChangeNotifiesAndRedraws)
- [x] original content fully hidden (opaque tiles); one "Pixelate" undo step (pixelateFillsEveryTileWithItsGrey, pixelateMakesTransparentPixelsOpaque, applyWritesThePreviewTilesAsOneUndoStep, pixelateIsOneUndoStepAndRedoReappliesIdenticalPixels)
- [x] `swift build --arch arm64`, `swift test --arch arm64 --no-parallel`, `swift format lint --strict --recursive Sources Tests`, `scripts/bundle.sh`, `scripts/test-bundle.sh`, all green, with output shown (523 tests in 41 suites passed, 0 failures; lint clean; bundle ok and test-bundle ok)

### Task 9: [Final] Update documentation
- [x] README.md: Pixelate row says it covers the region with a grey mosaic of tiles (Coarse/Fine), with a live preview
- [x] CLAUDE.md: note that the mosaic preview and Apply share `MosaicPattern` (preview equals result), the `afterBase`/`underlay` layering, and the zoom > 1 nearest-neighbour rule
- [x] move this plan to `docs/plans/completed/` (done by the harness at the end)

## Post-Completion
*Manual, no checkboxes*

- open a Retina screenshot with text in `build/Skitcho.app`, press P, drag over the text: large grey tiles appear live, the text is unreadable, the slider changes the tile count, Return applies the same pattern, and ⌘Z restores it
- check fit zoom and 400%: tile edges stay square. At exactly 100% on Retina a one-pixel blend at the edges is expected (smoothing stays on at 100%)
- put an arrow across the region: it stays visible in the preview and after Apply
- the patch version bump and release follow the usual flow (`docs/RELEASING.md`), not part of this plan
