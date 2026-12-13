import AppKit
import CoreGraphics
import Foundation
import SkitchoCore

/// A pending pixelate region could not be applied before an output, so the output was stopped: writing the
/// document without the mosaic the canvas shows would expose what it covers.
public struct PendingRegionError: Error, LocalizedError, Equatable {
  public let message: String
  public var errorDescription: String? { message }
}

/// The P tool: drag a region (shown with dashed "ants") and see the grey censor mosaic live, pick the number of
/// tile rows, then Apply (Return) or Cancel (Esc). Nothing touches the document until Apply, which runs
/// `EditorModel.pixelate` once (one "Pixelate" undo step) with exactly the tiles the preview showed.
/// A new drag replaces the pending region (and draws a new seed); switching tools discards it.
/// The preview looks like the result, so an explicit output (Save, Copy Image, Export, drag-out) applies a
/// pending region first (`CanvasView.commitPendingRegion`).
@MainActor
public final class PixelateToolController: ToolController {
  public static let supportedTools: [Tool] = [.pixelate]
  /// Drags smaller than this many view points (per side) are ignored.
  public static let minimumSide: Double = 3

  private let editor: EditorModel
  private let zoom: () -> Double
  private let seedSource: () -> UInt64
  private var origin: CGPoint?
  /// The last computed preview, keyed on what it depends on.
  private var tileCache: (region: CGRect, tileSize: Int, seed: UInt64, tiles: [MosaicPattern.Tile])?

  /// The pending region in document space (unclipped), or nil.
  public private(set) var region: CGRect?
  public private(set) var isDragging = false
  /// Tile rows across the region's shorter side, clamped to `MosaicPattern.rowsRange`.
  public var rows = MosaicPattern.defaultRows {
    didSet {
      let clamped = min(max(rows, MosaicPattern.rowsRange.lowerBound), MosaicPattern.rowsRange.upperBound)
      if clamped != rows { rows = clamped }
      if rows != oldValue {
        stateDidChange?()
        needsDisplay?()
      }
    }
  }
  /// The shade seed of the current drag; drawn on each mouse-down and kept while `rows` changes.
  public private(set) var seed: UInt64 = 0
  /// Message of the last failed Apply, cleared by the next gesture.
  public private(set) var errorMessage: String?

  public var needsDisplay: (() -> Void)?
  /// Called when the region, rows or error changed (the canvas updates the options bar).
  public var stateDidChange: (() -> Void)?
  /// Writes the mosaic instead of `EditorModel.pixelate` when set (tests make Apply fail with it).
  var pixelateOperation: ((_ rect: CGRect, _ tileSize: Int, _ seed: UInt64) throws -> Void)?

  public init(
    editor: EditorModel, zoom: @escaping () -> Double,
    seedSource: @escaping () -> UInt64 = { UInt64.random(in: .min ... .max) }
  ) {
    self.editor = editor
    self.zoom = zoom
    self.seedSource = seedSource
  }

  public var cursor: NSCursor { ToolCursors.cursor(for: .pixelate) }

  /// True when a finished region is waiting for Apply or Cancel.
  public var hasPendingRegion: Bool { !isDragging && clippedRegion != nil }

  /// The pending region clipped to the base image and rounded outward to whole pixels, or nil when empty.
  public var clippedRegion: CGRect? {
    guard let region else { return nil }
    let document = editor.document
    let image = CGRect(
      x: document.imageOrigin.x, y: document.imageOrigin.y,
      width: Double(document.baseImage.width), height: Double(document.baseImage.height))
    let clipped = region.standardized.intersection(image)
    guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
    return clipped.integral.intersection(image)
  }

  /// The tile edge in image pixels for the clipped region, or nil without one.
  public var tileSize: Int? {
    guard let rect = clippedRegion else { return nil }
    return MosaicPattern.tileSize(forShortSide: Int(min(rect.width, rect.height)), rows: rows)
  }

  /// The tiles the preview shows and Apply writes; empty without a region.
  public var previewTiles: [MosaicPattern.Tile] {
    guard let rect = clippedRegion, let tileSize else { return [] }
    if let cache = tileCache, cache.region == rect, cache.tileSize == tileSize, cache.seed == seed {
      return cache.tiles
    }
    let tiles = MosaicPattern.tiles(in: rect, tileSize: tileSize, seed: seed)
    tileCache = (rect, tileSize, seed, tiles)
    return tiles
  }

  // MARK: Apply / cancel

  /// Pixelates the clipped region. Returns false (document untouched, region kept) when there is nothing to
  /// apply or the operation failed; the failure text is in `errorMessage`.
  @discardableResult
  public func apply() -> Bool {
    guard !isDragging, let rect = clippedRegion, let tileSize else { return false }
    do {
      if let pixelateOperation {
        try pixelateOperation(rect, tileSize, seed)
      } else {
        try editor.pixelate(rect: rect, tileSize: tileSize, seed: seed)
      }
    } catch {
      errorMessage = "Could not pixelate: \(error.localizedDescription)"
      stateDidChange?()
      return false
    }
    clear()
    return true
  }

  /// Discards the pending region.
  public func cancel() { clear() }

  private func clear() {
    origin = nil
    region = nil
    isDragging = false
    errorMessage = nil
    tileCache = nil
    stateDidChange?()
    needsDisplay?()
  }

  // MARK: Pointer

  public func mouseDown(at point: CGPoint, modifiers: ToolModifiers) {
    errorMessage = nil
    seed = seedSource()
    origin = point
    region = CGRect(origin: point, size: .zero)
    isDragging = true
    stateDidChange?()
    needsDisplay?()
  }

  public func mouseDragged(to point: CGPoint, modifiers: ToolModifiers) {
    guard isDragging, let origin else { return }
    region = CGRect(
      x: min(origin.x, point.x), y: min(origin.y, point.y),
      width: abs(point.x - origin.x), height: abs(point.y - origin.y))
    needsDisplay?()
  }

  public func mouseUp(at point: CGPoint, modifiers: ToolModifiers) {
    guard isDragging else { return }
    mouseDragged(to: point, modifiers: modifiers)
    isDragging = false
    origin = nil
    let minimum = Self.minimumSide / max(zoom(), 0.0001)
    if let region, region.width < minimum || region.height < minimum { self.region = nil }
    stateDidChange?()
    needsDisplay?()
  }

  public func keyDown(_ key: ToolKey, modifiers: ToolModifiers) -> Bool {
    switch key {
    case .escape:
      guard region != nil else { return false }
      cancel()
      return true
    case .character(let character) where character == "\r" || character == "\n" || character == "\u{3}":
      guard hasPendingRegion else { return false }
      apply()
      return true
    default:
      return false
    }
  }

  // MARK: Underlay and overlay

  /// Fills the preview tiles (sharp edges at any zoom) between the base image and the elements.
  public func underlay(in context: CGContext, zoom: Double) {
    let tiles = previewTiles
    guard !tiles.isEmpty else { return }
    context.saveGState()
    defer { context.restoreGState() }
    context.setShouldAntialias(false)
    // One colour space per frame and plain components per tile: a `CGColor` per tile is too slow for the
    // thousands of tiles of a large, fine region. Same sRGB grey as `MosaicPattern.cgColor`.
    context.setFillColorSpace(CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
    var components: [CGFloat] = [0, 0, 0, 1]
    for tile in tiles {
      let gray = CGFloat(tile.gray) / 255
      components[0] = gray
      components[1] = gray
      components[2] = gray
      context.setFillColor(components)
      context.fill(tile.rect)
    }
  }

  /// The dashed outline of the region; the tiles themselves are drawn by `underlay`.
  public func overlay(in context: CGContext, zoom: Double) {
    guard let region, region.width > 0 || region.height > 0 else { return }
    let px = 1 / max(zoom, 0.0001)
    context.saveGState()
    defer { context.restoreGState() }
    context.setLineWidth(1 * px)
    context.setStrokeColor(BrandColor.white.nsColor().cgColor)
    context.stroke(region)
    context.setStrokeColor(BrandColor.blue.nsColor().cgColor)
    context.setLineDash(phase: 0, lengths: [4 * px, 3 * px])
    context.stroke(region)
  }
}
