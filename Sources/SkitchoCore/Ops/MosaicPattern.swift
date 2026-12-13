import CoreGraphics
import Foundation

/// The grey censor mosaic: tile grid and per-tile shades. Pure and deterministic, so the canvas preview and
/// `ImageOps.pixelate` fill exactly the same rects with exactly the same greys.
public enum MosaicPattern {
  /// The allowed number of tile rows across the region's shorter side.
  public static let rowsRange = 4...20
  /// The default number of rows.
  public static let defaultRows = 9
  /// The smallest tile edge in image pixels.
  public static let minTileSize = 2
  /// Shades run from mid-dark to near-white (no pure black or white).
  public static let grayRange: ClosedRange<UInt8> = 90...242

  /// One tile: a whole-pixel rect in document space and its grey level.
  public struct Tile: Equatable, Sendable {
    public var rect: CGRect
    public var gray: UInt8

    public init(rect: CGRect, gray: UInt8) {
      self.rect = rect
      self.gray = gray
    }
  }

  /// The tile edge for a region whose shorter side is `shortSide` pixels: `rows` (clamped to `rowsRange`)
  /// tiles fit across it, never smaller than `minTileSize`.
  public static func tileSize(forShortSide shortSide: Int, rows: Int) -> Int {
    let rows = min(max(rows, rowsRange.lowerBound), rowsRange.upperBound)
    let side = max(shortSide, 0)
    // Rounded up without `side + rows - 1`, which overflows for a huge side.
    return max(minTileSize, side / rows + (side % rows == 0 ? 0 : 1))
  }

  /// The tiles covering `region` (rounded to `.integral`) row-major from its top-left corner. Edge tiles are
  /// clipped, tiles never overlap. Empty for an empty region, a `tileSize` below 1 or a side longer than
  /// `ImageOps.maxSide` (no image is that large, and the conversion to `Int` would trap).
  public static func tiles(in region: CGRect, tileSize: Int, seed: UInt64) -> [Tile] {
    guard region.origin.x.isFinite, region.origin.y.isFinite, region.width.isFinite, region.height.isFinite
    else { return [] }
    let region = region.integral
    let limit = CGFloat(ImageOps.maxSide)
    guard tileSize >= 1, (1...limit).contains(region.width), (1...limit).contains(region.height) else { return [] }
    let width = Int(region.width)
    let height = Int(region.height)
    // Clamping keeps `offset += step` from overflowing for huge tile sizes.
    let step = min(tileSize, max(width, height))
    var tiles: [Tile] = []
    var row = 0
    var y = 0
    while y < height {
      var column = 0
      var x = 0
      while x < width {
        let rect = CGRect(
          x: region.minX + CGFloat(x), y: region.minY + CGFloat(y),
          width: CGFloat(min(step, width - x)), height: CGFloat(min(step, height - y)))
        tiles.append(Tile(rect: rect, gray: gray(seed: seed, column: column, row: row)))
        x += step
        column += 1
      }
      y += step
      row += 1
    }
    return tiles
  }

  /// The grey of the tile at (`column`, `row`): a SplitMix64-style hash mixed into `grayRange`.
  public static func gray(seed: UInt64, column: Int, row: Int) -> UInt8 {
    var z = seed
    z = z &+ 0x9E37_79B9_7F4A_7C15 &* (UInt64(truncatingIfNeeded: column) &+ 1)
    z = z ^ (0xC2B2_AE3D_27D4_EB4F &* (UInt64(truncatingIfNeeded: row) &+ 1))
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z = z ^ (z >> 31)
    let span = UInt64(grayRange.upperBound - grayRange.lowerBound) + 1
    return grayRange.lowerBound + UInt8(z % span)
  }

  /// The sRGB colour of a grey level, matching the sRGB RGBA8 bitmap that `ImageOps` writes.
  public static func cgColor(gray: UInt8) -> CGColor {
    let g = CGFloat(gray) / 255
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CGColor(colorSpace: space, components: [g, g, g, 1]) ?? CGColor(gray: g, alpha: 1)
  }
}
