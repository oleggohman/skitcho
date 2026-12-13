import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SkitchoCore
import SwiftUI
import Testing

import struct SkitchoCore.Document

@testable import SkitchoUI

@MainActor
@Suite struct PixelateToolTests {
  /// A 40x20 opaque image whose pixel (x, y) is (x * 6, y * 10, 7), counted from the top-left.
  private static func gradientImage() -> CGImage {
    let width = 40
    let height = 20
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let i = (y * width + x) * 4
        bytes[i] = UInt8(x * 6)
        bytes[i + 1] = UInt8(y * 10)
        bytes[i + 2] = 7
        bytes[i + 3] = 255
      }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  /// RGBA of the pixel (x, y) from the top-left.
  private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
      let context = CGContext(
        data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    let i = (y * image.width + x) * 4
    return Array(bytes[i..<i + 4])
  }

  private func makeEditor() -> (EditorModel, UndoManager) {
    let manager = UndoManager()
    manager.groupsByEvent = false
    let editor = EditorModel(document: Document(baseImage: Self.gradientImage()), undoManager: manager)
    editor.currentTool = .pixelate
    return (editor, manager)
  }

  private func drag(_ tool: PixelateToolController, from a: CGPoint, to b: CGPoint) {
    tool.mouseDown(at: a, modifiers: [])
    tool.mouseDragged(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), modifiers: [])
    tool.mouseDragged(to: b, modifiers: [])
    tool.mouseUp(at: b, modifiers: [])
  }

  // MARK: Region

  @Test func dragDefinesRegionAndShowsNothingInTheDocument() {
    let (editor, manager) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    let before = editor.document.baseImage
    drag(tool, from: CGPoint(x: 30, y: 15), to: CGPoint(x: 10, y: 5))
    #expect(tool.region == CGRect(x: 10, y: 5, width: 20, height: 10))
    #expect(tool.hasPendingRegion)
    #expect(editor.document.baseImage === before)
    #expect(!manager.canUndo)
  }

  @Test func tinyDragIsDiscardedAndUsesZoomForTheThreshold() {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 4 })
    // 3 view points at zoom 4 = 0.75 document px.
    drag(tool, from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5.5, y: 5.5))
    #expect(tool.region == nil)
    #expect(!tool.hasPendingRegion)
  }

  @Test func regionIsClippedToTheImage() {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    drag(tool, from: CGPoint(x: -10, y: -10), to: CGPoint(x: 20, y: 25))
    #expect(tool.clippedRegion == CGRect(x: 0, y: 0, width: 20, height: 20))
    drag(tool, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 120, y: 120))
    #expect(tool.clippedRegion == nil)
    #expect(!tool.apply())
  }

  @Test func rowsDefaultToNineAndAreClampedToTheRange() {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    #expect(tool.rows == 9)
    #expect(tool.rows == MosaicPattern.defaultRows)
    tool.rows = 1000
    #expect(tool.rows == MosaicPattern.rowsRange.upperBound)
    tool.rows = -3
    #expect(tool.rows == MosaicPattern.rowsRange.lowerBound)
  }

  @Test func rowsChangeNotifiesAndRedraws() {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    var changes = 0
    var redraws = 0
    tool.stateDidChange = { changes += 1 }
    tool.needsDisplay = { redraws += 1 }
    tool.rows = 12
    #expect(changes == 1 && redraws == 1)
    tool.rows = 12  // unchanged: no notification
    #expect(changes == 1 && redraws == 1)
  }

  // MARK: Seed and preview tiles

  /// A seed source that returns the given values in order.
  private func seeds(_ values: [UInt64]) -> () -> UInt64 {
    var remaining = values
    return { remaining.isEmpty ? 0 : remaining.removeFirst() }
  }

  @Test func eachDragDrawsANewSeedAndRowsKeepIt() {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 }, seedSource: seeds([11, 22, 33]))
    drag(tool, from: CGPoint(x: 2, y: 2), to: CGPoint(x: 20, y: 18))
    #expect(tool.seed == 11)
    tool.rows = 5
    #expect(tool.seed == 11)
    drag(tool, from: CGPoint(x: 3, y: 3), to: CGPoint(x: 30, y: 18))
    #expect(tool.seed == 22)
  }

  @Test func previewTilesFollowTheRegion() {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 }, seedSource: seeds([7]))
    #expect(tool.previewTiles.isEmpty)
    #expect(tool.tileSize == nil)

    // While dragging the preview is already there.
    tool.mouseDown(at: CGPoint(x: -10, y: 2), modifiers: [])
    tool.mouseDragged(to: CGPoint(x: 30, y: 30), modifiers: [])
    #expect(tool.isDragging)
    // Clipped region: (0, 2, 30, 18); shorter side 18, 9 rows -> tile 2.
    #expect(tool.clippedRegion == CGRect(x: 0, y: 2, width: 30, height: 18))
    #expect(tool.tileSize == 2)
    let tiles = tool.previewTiles
    #expect(!tiles.isEmpty)
    #expect(tiles == MosaicPattern.tiles(in: CGRect(x: 0, y: 2, width: 30, height: 18), tileSize: 2, seed: 7))
    tool.mouseUp(at: CGPoint(x: 30, y: 30), modifiers: [])

    tool.rows = 4  // 18 / 4 -> 5
    #expect(tool.tileSize == 5)
    #expect(tool.previewTiles.first?.rect == CGRect(x: 0, y: 2, width: 5, height: 5))

    tool.cancel()
    #expect(tool.previewTiles.isEmpty)
    #expect(tool.tileSize == nil)
  }

  // MARK: Apply and cancel

  /// Checks that every preview tile's centre in the current base image has the tile's grey.
  private func expectResultMatches(
    _ tiles: [MosaicPattern.Tile], in editor: EditorModel, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let image = editor.document.baseImage
    let origin = editor.document.imageOrigin
    for tile in tiles {
      let x = Int(tile.rect.midX - origin.x)
      let y = Int(tile.rect.midY - origin.y)
      #expect(
        pixel(image, x, y) == [tile.gray, tile.gray, tile.gray, 255], "tile \(tile.rect)",
        sourceLocation: sourceLocation)
    }
  }

  @Test func applyWritesThePreviewTilesAsOneUndoStep() throws {
    let (editor, manager) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 }, seedSource: seeds([42]))
    let original = editor.document.baseImage
    drag(tool, from: CGPoint(x: -10, y: -10), to: CGPoint(x: 25, y: 12))
    #expect(tool.clippedRegion == CGRect(x: 0, y: 0, width: 25, height: 12))
    let tiles = tool.previewTiles
    #expect(tiles.count > 1)

    manager.beginUndoGrouping()
    #expect(tool.apply())
    manager.endUndoGrouping()

    expectResultMatches(tiles, in: editor)
    #expect(pixel(editor.document.baseImage, 30, 15) == pixel(original, 30, 15))  // outside the region
    #expect(tool.region == nil)
    #expect(tool.previewTiles.isEmpty)
    #expect(manager.undoActionName == "Pixelate")

    manager.undo()
    #expect(pixel(editor.document.baseImage, 0, 0) == pixel(original, 0, 0))
    #expect(!manager.canUndo)
  }

  @Test func applyMatchesThePreviewWithAnImageOrigin() throws {
    let (editor, manager) = makeEditor()
    manager.beginUndoGrouping()
    try editor.expandCanvas(edge: .left, amount: 7)
    try editor.expandCanvas(edge: .top, amount: 5)
    manager.endUndoGrouping()
    #expect(editor.document.imageOrigin == CGPoint(x: 7, y: 5))
    manager.removeAllActions()

    let tool = PixelateToolController(editor: editor, zoom: { 1 }, seedSource: seeds([99]))
    drag(tool, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 18))
    // Clipped to the image, which starts at (7, 5).
    #expect(tool.clippedRegion == CGRect(x: 7, y: 5, width: 23, height: 13))
    let tiles = tool.previewTiles
    #expect(tiles.first?.rect.origin == CGPoint(x: 7, y: 5))

    manager.beginUndoGrouping()
    #expect(tool.apply())
    manager.endUndoGrouping()
    expectResultMatches(tiles, in: editor)
    #expect(manager.undoActionName == "Pixelate")
    manager.undo()
    #expect(!manager.canUndo)
  }

  @Test func cancelLeavesTheDocumentUnchanged() {
    let (editor, manager) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    let before = editor.document.baseImage
    drag(tool, from: CGPoint(x: 2, y: 2), to: CGPoint(x: 20, y: 18))
    tool.cancel()
    #expect(tool.region == nil)
    #expect(editor.document.baseImage === before)
    #expect(!manager.canUndo)
    #expect(!tool.apply())
  }

  @Test func returnAppliesAndEscapeCancels() {
    let (editor, manager) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    // No region: keys are not consumed.
    #expect(!tool.keyDown(.escape, modifiers: []))
    #expect(!tool.keyDown(.character("\r"), modifiers: []))

    drag(tool, from: CGPoint(x: 2, y: 2), to: CGPoint(x: 20, y: 18))
    #expect(tool.keyDown(.escape, modifiers: []))
    #expect(tool.region == nil)
    #expect(!manager.canUndo)

    drag(tool, from: CGPoint(x: 2, y: 2), to: CGPoint(x: 20, y: 18))
    manager.beginUndoGrouping()
    #expect(tool.keyDown(.character("\r"), modifiers: []))
    manager.endUndoGrouping()
    #expect(tool.region == nil)
    #expect(manager.undoActionName == "Pixelate")
  }

  @Test func newDragReplacesThePendingRegion() {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    drag(tool, from: CGPoint(x: 2, y: 2), to: CGPoint(x: 10, y: 10))
    drag(tool, from: CGPoint(x: 20, y: 5), to: CGPoint(x: 30, y: 15))
    #expect(tool.region == CGRect(x: 20, y: 5, width: 10, height: 10))
  }

  private func makeBitmap(width: Int, height: Int) throws -> CGContext {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.interpolationQuality = .high
    return context
  }

  @Test func overlayDrawsOnlyTheOutline() throws {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    drag(tool, from: CGPoint(x: 5, y: 5), to: CGPoint(x: 30, y: 15))
    let context = try makeBitmap(width: 40, height: 20)
    tool.overlay(in: context, zoom: 1)
    let image = try #require(context.makeImage())
    // No tint inside, the outline on the border (y-up context: y = 5 in the context is row 14).
    #expect(pixel(image, 15, 10)[3] == 0)
    #expect(pixel(image, 1, 1)[3] == 0)
    #expect(pixel(image, 15, 14)[3] > 0)
  }

  @Test func underlayIsEmptyWithoutARegion() throws {
    let (editor, _) = makeEditor()
    let tool = PixelateToolController(editor: editor, zoom: { 1 })
    let context = try makeBitmap(width: 40, height: 20)
    tool.underlay(in: context, zoom: 1)
    let image = try #require(context.makeImage())
    #expect(pixel(image, 10, 10)[3] == 0)
  }

  @Test func previewDrawingEqualsTheAppliedResultAndKeepsAnnotationsOnTop() throws {
    let (editor, manager) = makeEditor()
    let arrow = Element(
      kind: .arrow(start: CGPoint(x: 4, y: 10), end: CGPoint(x: 36, y: 10), doubleHeaded: false),
      style: Style(color: .red, sizeStep: .default, strokeWidth: 4, fontSize: 24))
    manager.beginUndoGrouping()
    editor.add(arrow)
    manager.endUndoGrouping()
    let tool = PixelateToolController(editor: editor, zoom: { 1 }, seedSource: seeds([5]))
    drag(tool, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 20))
    let tiles = tool.previewTiles
    #expect(tiles.count > 4)

    let preview = try makeBitmap(width: 40, height: 20)
    DocumentRenderer.draw(editor.document, in: preview, scale: 1, shadows: true) {
      tool.underlay(in: $0, zoom: 1)
    }
    let previewImage = try #require(preview.makeImage())
    let plain = try DocumentRenderer.flatten(editor.document)

    manager.beginUndoGrouping()
    #expect(tool.apply())
    manager.endUndoGrouping()
    let result = try DocumentRenderer.flatten(editor.document)
    for tile in tiles {
      let x = Int(tile.rect.midX)
      let y = Int(tile.rect.midY)
      #expect(pixel(previewImage, x, y) == pixel(result, x, y), "tile \(tile.rect)")
    }
    // The arrow's shaft stays on top of the preview, in its own colour.
    #expect(pixel(previewImage, 15, 10) == pixel(plain, 15, 10))
    let red = pixel(previewImage, 15, 10)
    #expect(red[0] > 200 && red[1] < 140 && red[2] < 140 && red[3] == 255)  // annotation red, not a grey tile
  }

  // MARK: Output paths

  /// A mosaic tile, not the gradient (whose blue is 7).
  private func isGrey(_ pixel: [UInt8]) -> Bool {
    pixel[0] == pixel[1] && pixel[1] == pixel[2] && pixel[2] >= MosaicPattern.grayRange.lowerBound
  }

  private func decoded(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  }

  /// The menu commands of a canvas on the pixelate tool, writing to a private pasteboard.
  private func makeCommands() throws -> (
    editor: EditorModel, model: EditorCommandModel, tool: PixelateToolController, pasteboard: NSPasteboard
  ) {
    let (editor, _) = makeEditor()
    let handle = CanvasHandle()
    let (_, canvas) = CanvasView.makeScrollView(editor: editor)
    handle.attach(canvas)
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("skitcho-test-\(UUID().uuidString)"))
    let model = EditorCommandModel(editor: editor, handle: handle, bridge: PasteboardBridge(pasteboard: pasteboard))
    let tool = try #require(canvas.activeController as? PixelateToolController)
    return (editor, model, tool, pasteboard)
  }

  private func grouped<T>(_ editor: EditorModel, _ body: () throws -> T) rethrows -> T {
    editor.undoManager?.beginUndoGrouping()
    defer { editor.undoManager?.endUndoGrouping() }
    return try body()
  }

  @Test func copyImageAppliesAPendingRegionFirst() throws {
    let (editor, model, tool, pasteboard) = try makeCommands()
    defer { pasteboard.releaseGlobally() }
    let original = editor.document.baseImage
    drag(tool, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 20))
    #expect(tool.hasPendingRegion)

    #expect(grouped(editor) { model.perform(.copyImage) })

    let png = try #require(pasteboard.data(forType: .png))
    #expect(isGrey(pixel(try decoded(png), 20, 10)))
    #expect(!tool.hasPendingRegion)
    #expect(editor.undoManager?.undoActionName == "Pixelate")
    editor.undoManager?.undo()
    #expect(editor.undoManager?.canUndo == false)
    #expect(pixel(editor.document.baseImage, 20, 10) == pixel(original, 20, 10))
  }

  @Test func exportDocumentHasAPendingRegionApplied() throws {
    let (editor, model, tool, pasteboard) = try makeCommands()
    defer { pasteboard.releaseGlobally() }
    drag(tool, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 20))

    // `outputDocument` is what the Export As panel reads when it writes the file.
    let document = try grouped(editor) { try model.outputDocument() }

    let png = try Exporter.data(document, format: .png, scale: 1)
    #expect(isGrey(pixel(try decoded(png), 20, 10)))
    #expect(!tool.hasPendingRegion)
    #expect(editor.undoManager?.undoActionName == "Pixelate")
    editor.undoManager?.undo()
    #expect(editor.undoManager?.canUndo == false)
  }

  @Test func dragOutPromiseCarriesAPendingRegionApplied() throws {
    let (editor, model, tool, pasteboard) = try makeCommands()
    defer { pasteboard.releaseGlobally() }
    drag(tool, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 20))
    // Wired like the window's drag handle.
    let source = DragOutSource(document: { try model.outputDocument() }, documentName: { nil })

    let provider = try grouped(editor) { try source.makeProvider() }

    let promise = try #require(provider.userInfo as? DragOutSource.Promise)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("skitcho-drag-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try DragOutSource.write(promise.document, to: url)
    #expect(isGrey(pixel(try decoded(try Data(contentsOf: url)), 20, 10)))
    #expect(!tool.hasPendingRegion)
    #expect(editor.undoManager?.undoActionName == "Pixelate")
  }

  // MARK: Failed apply stops the output

  private struct ApplyFailure: LocalizedError {
    var errorDescription: String? { "no memory" }
  }

  /// `makeCommands` with a finished region over the whole image whose Apply fails.
  private func makeCommandsWithFailingRegion() throws -> (
    editor: EditorModel, model: EditorCommandModel, tool: PixelateToolController, pasteboard: NSPasteboard
  ) {
    let commands = try makeCommands()
    commands.tool.pixelateOperation = { _, _, _ in throw ApplyFailure() }
    drag(commands.tool, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 20))
    #expect(commands.tool.hasPendingRegion)
    return commands
  }

  @Test func copyImageCopiesNothingWhenThePendingRegionCannotBeApplied() throws {
    let (editor, model, tool, pasteboard) = try makeCommandsWithFailingRegion()
    defer { pasteboard.releaseGlobally() }
    let original = editor.document.baseImage

    #expect(!model.perform(.copyImage))

    #expect(pasteboard.data(forType: .png) == nil)
    #expect(pasteboard.pasteboardItems?.isEmpty ?? true)
    #expect(model.errorMessage == "Could not pixelate: no memory")
    #expect(tool.hasPendingRegion)
    #expect(editor.document.baseImage === original)
    #expect(editor.undoManager?.canUndo == false)
  }

  @Test func exportDocumentThrowsWhenThePendingRegionCannotBeApplied() throws {
    let (editor, model, tool, pasteboard) = try makeCommandsWithFailingRegion()
    defer { pasteboard.releaseGlobally() }
    let original = editor.document.baseImage

    #expect(throws: PendingRegionError(message: "Could not pixelate: no memory")) {
      _ = try model.outputDocument()
    }

    #expect(tool.hasPendingRegion)
    #expect(editor.document.baseImage === original)
    #expect(editor.undoManager?.canUndo == false)
  }

  @Test func dragOutProvidesNothingWhenThePendingRegionCannotBeApplied() throws {
    let (editor, model, tool, pasteboard) = try makeCommandsWithFailingRegion()
    defer { pasteboard.releaseGlobally() }
    let original = editor.document.baseImage
    // Wired like the window's drag handle.
    let source = DragOutSource(document: { try model.outputDocument() }, documentName: { nil })

    #expect(throws: PendingRegionError(message: "Could not pixelate: no memory")) {
      _ = try source.makeProvider()
    }

    #expect(tool.hasPendingRegion)
    #expect(editor.document.baseImage === original)
    #expect(editor.undoManager?.canUndo == false)
  }

  @Test func copyImageDuringADragOrWithoutARegionAppliesNothing() throws {
    let (editor, model, tool, pasteboard) = try makeCommands()
    defer { pasteboard.releaseGlobally() }
    let original = editor.document.baseImage

    #expect(model.perform(.copyImage))  // no region
    tool.mouseDown(at: CGPoint(x: 0, y: 0), modifiers: [])
    tool.mouseDragged(to: CGPoint(x: 40, y: 20), modifiers: [])
    #expect(model.perform(.copyImage))  // mid-drag

    #expect(tool.isDragging)
    #expect(editor.document.baseImage === original)
    #expect(editor.undoManager?.canUndo == false)
    let png = try #require(pasteboard.data(forType: .png))
    #expect(!isGrey(pixel(try decoded(png), 20, 10)))
  }

  // MARK: Canvas integration

  @Test func canvasRegistersTheToolAndShowsTheBarForAPendingRegion() throws {
    let (editor, _) = makeEditor()
    let canvas = CanvasView(editor: editor)
    canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
    let tool = try #require(canvas.activeController as? PixelateToolController)
    #expect(canvas.pixelateBar == nil)
    drag(tool, from: CGPoint(x: 5, y: 5), to: CGPoint(x: 30, y: 15))
    let bar = try #require(canvas.pixelateBar)
    #expect(bar.superview === canvas)
    #expect(bar.frame.width > 0 && bar.frame.height > 0)
    tool.cancel()
    #expect(canvas.pixelateBar == nil)
  }

  @Test func pixelateBarShowsTheApplyError() {
    let plain = PixelateBar(rows: 8, canApply: true, onRows: { _ in }, onApply: {}, onCancel: {})
    let failed = PixelateBar(
      rows: 8, canApply: true, errorMessage: "Could not pixelate", onRows: { _ in }, onApply: {},
      onCancel: {})
    #expect(plain.rows == 8)
    #expect(NSHostingView(rootView: failed).fittingSize.height > NSHostingView(rootView: plain).fittingSize.height)
  }

  @Test func pixelateBarForwardsRowChanges() {
    var received: [Int] = []
    let bar = PixelateBar(rows: 9, canApply: true, onRows: { received.append($0) }, onApply: {}, onCancel: {})
    bar.onRows(15)
    #expect(received == [15])
    #expect(NSHostingView(rootView: bar).fittingSize.width > 0)
  }

  @Test func movingTheSliderThroughTheCanvasUpdatesRowsAndRedraws() throws {
    let (editor, _) = makeEditor()
    let canvas = CanvasView(editor: editor)
    canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
    let tool = try #require(canvas.activeController as? PixelateToolController)
    drag(tool, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 20))  // 20 px short side: 3 px tiles, then 2 px
    let hosting = try #require(canvas.pixelateBar)
    #expect(hosting.rootView.rows == MosaicPattern.defaultRows)
    let tilesBefore = tool.previewTiles.count
    // Count redraw requests on top of the canvas's own hook (a window-less view keeps no needsDisplay flag).
    var redraws = 0
    let canvasRedraw = tool.needsDisplay
    tool.needsDisplay = {
      redraws += 1
      canvasRedraw?()
    }
    hosting.rootView.onRows(MosaicPattern.rowsRange.upperBound)
    #expect(tool.rows == MosaicPattern.rowsRange.upperBound)
    #expect(canvas.pixelateBar?.rootView.rows == MosaicPattern.rowsRange.upperBound)
    #expect(redraws == 1)
    #expect(tool.previewTiles.count > tilesBefore)
  }

  @Test func leavingTheToolDiscardsThePendingRegion() throws {
    let (editor, _) = makeEditor()
    let canvas = CanvasView(editor: editor)
    let tool = try #require(canvas.activeController as? PixelateToolController)
    drag(tool, from: CGPoint(x: 5, y: 5), to: CGPoint(x: 30, y: 15))
    editor.currentTool = .select
    canvas.editorDidChange()
    #expect(tool.region == nil)
    #expect(canvas.pixelateBar == nil)
  }

  @Test func applyCancelBarIsGenericAndRenders() throws {
    var applied = 0
    var cancelled = 0
    let bar = ApplyCancelBar(
      applyTitle: "Crop", cancelTitle: "Back", onApply: { applied += 1 }, onCancel: { cancelled += 1 },
      content: { Text("Options") })
    bar.onApply()
    bar.onCancel()
    #expect(applied == 1 && cancelled == 1)
    #expect(bar.applyTitle == "Crop" && bar.cancelTitle == "Back")
    let hosting = NSHostingView(rootView: bar)
    #expect(hosting.fittingSize.width > 0)
    let plain = ApplyCancelBar(onApply: {}, onCancel: {})
    #expect(plain.applyTitle == "Apply" && plain.canApply)
  }
}
