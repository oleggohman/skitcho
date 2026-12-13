import AppKit
import SkitchoCore
import UniformTypeIdentifiers

import struct SkitchoCore.Document

/// What the Save panel is asked to show.
public struct SavePanelRequest: Equatable {
  public var suggestedName: String
  public var directory: URL?
  /// The format preselected in the popup (JPEG for every request this coordinator makes).
  public var defaultFormat: SaveFormat
}

/// The user's choice in the Save panel.
public struct SavePanelChoice: Equatable {
  public var url: URL
  public var format: SaveFormat
}

/// Owns the Save and Save As behaviour of one editor window.
///
/// `SkitchoDocument` can only write `.skitcho` (see `SaveFormat`), so a JPEG never goes through the document
/// system's autosave. This coordinator writes the flattened JPEG itself and talks to the window's `NSDocument`
/// directly for everything else. All of it runs on the main actor and never blocks it: the document system's own
/// save is asynchronous and calls the nonisolated `snapshot` on a worker.
@MainActor
public final class SaveCoordinator {
  /// Shows the Save panel and calls back with the choice, or nil when cancelled.
  public typealias PanelPresenter = (SavePanelRequest, @escaping (SavePanelChoice?) -> Void) -> Void
  /// Replaces `target` with `data`, atomically and through file coordination. Throws on failure.
  public typealias Writer = (Data, URL, NSDocument) throws -> Void
  /// Finds the document that belongs to a window.
  public typealias DocumentResolver = (NSWindow?) -> NSDocument?

  private let editor: EditorModel
  private let handle: CanvasHandle
  private let window: () -> NSWindow?
  private let resolveDocument: DocumentResolver
  private let writer: Writer
  private let presentPanel: PanelPresenter

  /// The JPEG file this window saves to with Save, set by saving through the panel as JPEG.
  public private(set) var jpegTarget: URL?
  /// The file URL `DocumentGroup` passed to the window view. Used only when `NSDocument.fileURL` is nil, and read
  /// at save time (the view keeps it current), never cached by the coordinator itself.
  public var fallbackURL: URL?
  /// Receives the readable message of a failed save (the window shows it as an alert).
  public var onError: ((String) -> Void)?

  public init(
    editor: EditorModel,
    handle: CanvasHandle,
    window: (() -> NSWindow?)? = nil,
    resolveDocument: DocumentResolver? = nil,
    writer: Writer? = nil,
    presentPanel: PanelPresenter? = nil
  ) {
    self.editor = editor
    self.handle = handle
    self.window = window ?? { [weak handle] in handle?.canvas?.window }
    self.resolveDocument = resolveDocument ?? Self.defaultResolver
    self.writer = writer ?? Self.coordinatedReplace
    self.presentPanel = presentPanel ?? Self.defaultPanel(window: self.window)
  }

  // MARK: Commands

  /// Save (⌘S). A `.skitcho` file with a URL saves through the document; a JPEG target or opened JPEG is
  /// overwritten with a flattened JPEG; anything else asks where to save.
  public func save() {
    guard let nsDocument = resolveDocument(window()) else { return }
    if Self.isSkitchoFile(nsDocument) {
      guard commitPendingRegion() else { return }
      nsDocument.save(nil)
    } else if let target = jpegTarget ?? openedJPEGURL(of: nsDocument) {
      writeJPEG(to: target, for: nsDocument, retarget: false, markSaved: true)
    } else {
      saveAs()
    }
  }

  /// Save As… (⇧⌘S): always the panel, JPEG preselected.
  public func saveAs() {
    guard let nsDocument = resolveDocument(window()) else { return }
    let current = nsDocument.fileURL
    let request = SavePanelRequest(
      suggestedName: Self.baseName(of: nsDocument), directory: current?.deletingLastPathComponent(),
      defaultFormat: .jpeg)
    presentPanel(request) { [weak self, weak nsDocument] choice in
      guard let self, let nsDocument, let choice else { return }
      switch choice.format {
      case .jpeg:
        // A JPEG saved from a `.skitcho` file is a copy: the document keeps saving `.skitcho`.
        let isCopy = Self.isSkitchoFile(nsDocument)
        self.writeJPEG(to: choice.url, for: nsDocument, retarget: !isCopy, markSaved: !isCopy)
      case .skitcho:
        self.saveAsSkitcho(to: choice.url, nsDocument)
      }
    }
  }

  /// Runs a File menu item on this window's document. Returns false when it is disabled or has no document.
  /// Close is not handled here: the menu sends it to the key window directly.
  @discardableResult
  public func perform(_ item: FileMenuItem) -> Bool {
    guard isEnabled(item), let nsDocument = resolveDocument(window()) else { return false }
    switch item {
    case .close: return false
    case .save: save()
    case .saveAs: saveAs()
    case .duplicate: nsDocument.duplicate(nil)
    case .revertToSaved: nsDocument.revertToSaved(nil)
    case .rename: nsDocument.rename(nil)
    case .moveTo: nsDocument.move(nil)
    }
    return true
  }

  /// Whether `item` is available for this window's document.
  public func isEnabled(_ item: FileMenuItem) -> Bool {
    item.isEnabled(document: resolveDocument(window()))
  }

  // MARK: Document access

  /// The window's document: the controller's lookup first, then the window controller's link.
  static let defaultResolver: DocumentResolver = { window in
    guard let window else { return nil }
    return NSDocumentController.shared.document(for: window) ?? window.windowController?.document as? NSDocument
  }

  /// A `.skitcho` document that already has a file: the only kind the document system saves.
  static func isSkitchoFile(_ nsDocument: NSDocument) -> Bool {
    guard nsDocument.fileURL != nil, let type = nsDocument.fileType.flatMap({ UTType($0) }) else { return false }
    return type.conforms(to: .skitchoDocument)
  }

  /// The JPEG file the document was opened from, read now (never cached): `NSDocument.fileURL`, else the URL
  /// the window view was given. Accepted only when the document type or the file's type is JPEG.
  private func openedJPEGURL(of nsDocument: NSDocument) -> URL? {
    guard let url = nsDocument.fileURL ?? fallbackURL else { return nil }
    if let type = nsDocument.fileType.flatMap({ UTType($0) }), type.conforms(to: .jpeg) { return url }
    if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .jpeg) { return url }
    return nil
  }

  private static func baseName(of nsDocument: NSDocument) -> String {
    let name = nsDocument.displayName ?? "Untitled"
    return (name as NSString).deletingPathExtension
  }

  // MARK: Skitcho handoff

  private func saveAsSkitcho(to url: URL, _ nsDocument: NSDocument) {
    // The editable format goes through the document system, which uses the nonisolated snapshot/fileWrapper.
    // The JPEG target is dropped only once the document really is a `.skitcho` file: after a failed save, ⌘S
    // must keep writing the JPEG chosen earlier, not fall back to the opened file.
    guard commitPendingRegion() else { return }
    nsDocument.save(to: url, ofType: UTType.skitchoDocument.identifier, for: .saveAsOperation) {
      [weak self] error in
      guard let error else {
        self?.jpegTarget = nil
        return
      }
      let message = error.localizedDescription
      Task { @MainActor in self?.onError?(message) }
    }
  }

  /// Applies a pending pixelate region before an explicit save of the editable file, on the main actor (the
  /// change reaches the nonisolated snapshot through the editor's usual publish). False, with the error
  /// reported, when it could not be applied: the save must not run then. The region is applied before the save
  /// on purpose (saving first could write what it covers), so a save that fails afterwards leaves it applied,
  /// as one undoable "Pixelate" step.
  private func commitPendingRegion() -> Bool {
    do {
      try handle.commitPendingRegion()
      return true
    } catch {
      onError?(error.localizedDescription)
      return false
    }
  }

  // MARK: JPEG write

  /// Flattens the document and replaces `target`. A failure is reported and leaves the document dirty.
  /// A pending pixelate region is applied before the encode and the write, never after (the file must not hold
  /// what it covers), so a failed encode or write leaves it applied, as one undoable "Pixelate" step.
  private func writeJPEG(to target: URL, for nsDocument: NSDocument, retarget: Bool, markSaved: Bool) {
    // The live text string must be part of the file.
    handle.canvas?.commitTextEdit()
    do {
      // So must the mosaic of a pending pixelate region, which the canvas already shows.
      try handle.commitPendingRegion()
      let data = try SaveFormat.jpegData(for: editor.document)
      try writer(data, Self.resolvingFinalSymlinks(target), nsDocument)
    } catch {
      onError?(error.localizedDescription)
      return
    }
    if retarget { jpegTarget = target }
    guard markSaved else { return }
    // NSDocument compares this date with its own file, so it is updated only when that file was written. After a
    // JPEG Save As the document keeps its original `fileURL` (a JPEG never becomes the document's saved type).
    // The date is read from the file that was written, not from a symlink that points to it.
    let written = Self.resolvingFinalSymlinks(target)
    if let fileURL = nsDocument.fileURL, Self.isSameFile(fileURL, written),
      let date = try? written.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    {
      nsDocument.fileModificationDate = date
    }
    nsDocument.updateChangeCount(.changeCleared)
  }

  /// Whether two URLs name the same file, however they are spelled (symlinks, firmlinks, case, file-reference
  /// URLs). Falls back to comparing the resolved paths when a file's identifier is unavailable (e.g. it is missing).
  static func isSameFile(_ first: URL, _ second: URL) -> Bool {
    // A fresh path URL: no cached resource values, and file-reference URLs become paths.
    func pathURL(_ url: URL) -> URL { URL(fileURLWithPath: url.path).standardizedFileURL }
    // Resource values describe a final symlink itself, so it is resolved first.
    func identifier(_ url: URL) -> (any NSObjectProtocol & NSCopying)? {
      try? pathURL(url).resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey])
        .fileResourceIdentifier
    }
    // A missing file's path is not resolved, so its (existing) folder is.
    func resolvedPath(_ url: URL) -> URL {
      let url = pathURL(url)
      return url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
    }
    if let firstID = identifier(first), let secondID = identifier(second) {
      return firstID.isEqual(secondID)
    }
    return resolvedPath(first) == resolvedPath(second)
  }

  /// Follows `url` while its last component is a symlink (relative destinations are taken against the link's
  /// folder), so a write lands on the real file and keeps the link. A dangling link resolves to its missing
  /// destination. A path that is not a symlink, or a chain longer than the limit (a loop), is returned unchanged.
  static func resolvingFinalSymlinks(_ url: URL) -> URL {
    let fileManager = FileManager.default
    var current = url
    for _ in 0..<32 {
      guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: current.path) else { return current }
      current = URL(fileURLWithPath: destination, relativeTo: current.deletingLastPathComponent()).standardizedFileURL
    }
    return url
  }

  /// The default writer: a temp file next to the target, swapped in under file coordination that excludes the
  /// document's own presenter (so no auto-revert can discard the vector annotations).
  static let coordinatedReplace: Writer = { data, requested, nsDocument in
    // Write through a symlink instead of replacing the link node.
    let target = resolvingFinalSymlinks(requested)
    let fileManager = FileManager.default
    let exists = fileManager.fileExists(atPath: target.path)
    let tempDirectory = try fileManager.url(
      for: .itemReplacementDirectory, in: .userDomainMask,
      appropriateFor: exists ? target : target.deletingLastPathComponent(), create: true)
    defer { try? fileManager.removeItem(at: tempDirectory) }
    let temp = tempDirectory.appendingPathComponent(target.lastPathComponent)
    try data.write(to: temp)

    var coordinationError: NSError?
    var replaceError: Error?
    NSFileCoordinator(filePresenter: nsDocument).coordinate(
      writingItemAt: target, options: .forReplacing, error: &coordinationError
    ) { coordinated in
      do {
        if fileManager.fileExists(atPath: coordinated.path) {
          _ = try fileManager.replaceItemAt(coordinated, withItemAt: temp)
        } else {
          try fileManager.moveItem(at: temp, to: coordinated)
        }
      } catch {
        replaceError = error
      }
    }
    if let error = coordinationError ?? replaceError { throw error }
  }

  // MARK: Default panel

  /// The Save panel as a window sheet, with the JPEG/Skitcho format popup as its accessory.
  static func defaultPanel(window: @escaping () -> NSWindow?) -> PanelPresenter {
    { request, completion in
      let panel = NSSavePanel()
      panel.nameFieldStringValue = request.suggestedName
      panel.directoryURL = request.directory
      panel.canCreateDirectories = true
      let accessory = SaveFormatAccessoryView(panel: panel, initial: request.defaultFormat)
      panel.accessoryView = accessory
      let finish: (NSApplication.ModalResponse) -> Void = { response in
        guard response == .OK, let url = panel.url else { return completion(nil) }
        completion(SavePanelChoice(url: url, format: accessory.selectedFormat))
      }
      if let window = window() {
        panel.beginSheetModal(for: window, completionHandler: finish)
      } else {
        panel.begin(completionHandler: finish)
      }
    }
  }
}
