import CoreGraphics
import Foundation
import Testing

@testable import SkitchoCore

@Suite struct MosaicPatternTests {
  // MARK: tileSize

  @Test func tileSizeDividesShortSideByRows() {
    #expect(MosaicPattern.tileSize(forShortSide: 100, rows: 9) == 12)
  }

  @Test func tileSizeClampsRows() {
    // rows 1 clamps to 4 (100 / 4 = 25); rows 99 clamps to 20 (100 / 20 = 5).
    #expect(MosaicPattern.tileSize(forShortSide: 100, rows: 1) == 25)
    #expect(MosaicPattern.tileSize(forShortSide: 100, rows: 99) == 5)
  }

  @Test func tileSizeNeverBelowMinimum() {
    #expect(MosaicPattern.tileSize(forShortSide: 10, rows: 20) == MosaicPattern.minTileSize)
    #expect(MosaicPattern.tileSize(forShortSide: 1, rows: 9) == 2)
  }

  // MARK: tiles

  @Test func tilesCoverRegionExactlyWithClippedEdges() {
    let region = CGRect(x: 0, y: 0, width: 25, height: 10)
    let tiles = MosaicPattern.tiles(in: region, tileSize: 4, seed: 1)
    #expect(tiles.count == 7 * 3)
    let area = tiles.reduce(0.0) { $0 + $1.rect.width * $1.rect.height }
    #expect(area == 250)
    for (i, a) in tiles.enumerated() {
      #expect(region.contains(a.rect))
      for b in tiles[(i + 1)...] { #expect(!a.rect.intersects(b.rect)) }
    }
    // Last column and last row are clipped.
    #expect(tiles.last?.rect == CGRect(x: 24, y: 8, width: 1, height: 2))
  }

  @Test func tilesAreRowMajorFromRegionOrigin() {
    let region = CGRect(x: 7, y: 5, width: 9, height: 6)
    let tiles = MosaicPattern.tiles(in: region, tileSize: 4, seed: 3)
    #expect(
      tiles.map(\.rect.origin) == [
        CGPoint(x: 7, y: 5), CGPoint(x: 11, y: 5), CGPoint(x: 15, y: 5),
        CGPoint(x: 7, y: 9), CGPoint(x: 11, y: 9), CGPoint(x: 15, y: 9),
      ])
    #expect(tiles[0].rect == CGRect(x: 7, y: 5, width: 4, height: 4))
    #expect(tiles[2].rect == CGRect(x: 15, y: 5, width: 1, height: 4))
    #expect(tiles[5].rect == CGRect(x: 15, y: 9, width: 1, height: 2))
  }

  @Test func sameSeedGivesIdenticalTiles() {
    let region = CGRect(x: 0, y: 0, width: 40, height: 40)
    #expect(
      MosaicPattern.tiles(in: region, tileSize: 5, seed: 42)
        == MosaicPattern.tiles(in: region, tileSize: 5, seed: 42))
  }

  @Test func differentSeedsGiveDifferentShades() {
    let region = CGRect(x: 0, y: 0, width: 40, height: 40)
    let a = MosaicPattern.tiles(in: region, tileSize: 5, seed: 1).map(\.gray)
    let b = MosaicPattern.tiles(in: region, tileSize: 5, seed: 2).map(\.gray)
    #expect(a != b)
  }

  @Test func grayStaysInRange() {
    let region = CGRect(x: 0, y: 0, width: 200, height: 200)
    for seed in [0, 1, UInt64.max, 0xDEAD_BEEF] as [UInt64] {
      for tile in MosaicPattern.tiles(in: region, tileSize: 4, seed: seed) {
        #expect(MosaicPattern.grayRange.contains(tile.gray))
      }
    }
  }

  @Test func gridHasVarietyAndNoFlatPatches() {
    let region = CGRect(x: 0, y: 0, width: 9, height: 9)
    for seed in [1, 2, 3, 99, 12345] as [UInt64] {
      let tiles = MosaicPattern.tiles(in: region, tileSize: 1, seed: seed)
      #expect(tiles.count == 81)
      #expect(Set(tiles.map(\.gray)).count >= 5)
      var same = 0
      for row in 0..<9 {
        for column in 0..<9 {
          let g = tiles[row * 9 + column].gray
          if column < 8 && tiles[row * 9 + column + 1].gray == g {
            same += 1
            continue
          }
          if row < 8 && tiles[(row + 1) * 9 + column].gray == g { same += 1 }
        }
      }
      #expect(same <= 15)
    }
  }

  @Test func hugeTileSizeGivesOneTile() {
    let region = CGRect(x: 3, y: 4, width: 20, height: 10)
    let tiles = MosaicPattern.tiles(in: region, tileSize: Int.max, seed: 5)
    #expect(tiles.count == 1)
    #expect(tiles[0].rect == region)
  }

  @Test func fractionalRegionIsRoundedToIntegral() {
    let region = CGRect(x: 0.4, y: 0.4, width: 9.2, height: 9.2)
    let tiles = MosaicPattern.tiles(in: region, tileSize: 100, seed: 5)
    #expect(tiles.count == 1)
    #expect(tiles[0].rect == region.integral)
  }

  @Test func hostileSizesGiveNoTilesInsteadOfTrapping() {
    #expect(MosaicPattern.tiles(in: CGRect(x: 0, y: 0, width: 1e30, height: 4), tileSize: 4, seed: 1).isEmpty)
    #expect(MosaicPattern.tiles(in: CGRect(x: 0, y: 0, width: 4, height: 1e30), tileSize: 4, seed: 1).isEmpty)
    let over = CGFloat(ImageOps.maxSide + 1)
    #expect(MosaicPattern.tiles(in: CGRect(x: 0, y: 0, width: over, height: 4), tileSize: 4, seed: 1).isEmpty)
    // The largest image side still gets tiles.
    let edge = CGRect(x: 0, y: 0, width: CGFloat(ImageOps.maxSide), height: 2)
    #expect(MosaicPattern.tiles(in: edge, tileSize: ImageOps.maxSide, seed: 1).count == 1)
  }

  @Test func tileSizeOfAHugeSideDoesNotOverflow() {
    #expect(MosaicPattern.tileSize(forShortSide: Int.max, rows: 4) == Int.max / 4 + 1)
    #expect(MosaicPattern.tileSize(forShortSide: Int.max, rows: 20) == Int.max / 20 + 1)
    #expect(MosaicPattern.tileSize(forShortSide: 101, rows: 4) == 26)
  }

  @Test func emptyRegionGivesNoTiles() {
    #expect(MosaicPattern.tiles(in: .zero, tileSize: 4, seed: 1).isEmpty)
    #expect(MosaicPattern.tiles(in: CGRect(x: 0, y: 0, width: 5, height: 5), tileSize: 0, seed: 1).isEmpty)
  }

  // MARK: cgColor

  @Test func cgColorIsSRGBGray() throws {
    let color = MosaicPattern.cgColor(gray: 51)
    #expect(color.colorSpace?.name == CGColorSpace.sRGB)
    let c = try #require(color.components)
    #expect(c.count == 4)
    #expect(abs(c[0] - 0.2) < 1e-9 && abs(c[1] - 0.2) < 1e-9 && abs(c[2] - 0.2) < 1e-9)
    #expect(c[3] == 1)
  }
}
