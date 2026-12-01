import AppKit
import ScreenshotProCore
import UniformTypeIdentifiers

/// One capture shown on a floating result card: the original pixels, the recipe the card's
/// controls build, and the latest rendered version (on disk for drag-out, on the clipboard and
/// in the saved file when the capture went there).
@MainActor
public final class ResultItem: ObservableObject, Identifiable {
    public let id = UUID()
    public let capture: Capture
    /// What the capture first became (clipboard or save optimization), for "Restore" to toggle back to.
    let initialRecipe: ResultRecipe

    @Published private(set) var recipe: ResultRecipe
    /// Plain PNG size of the original, the "before" figure.
    @Published private(set) var originalBytes: Int?
    /// Size of the current version.
    @Published private(set) var bytes: Int?
    @Published private(set) var pixelSize: CGSize
    @Published private(set) var isBusy = false
    @Published private(set) var flash: String?
    @Published private(set) var name: String
    @Published private(set) var savedURL: URL?
    /// The card's image is (or was put) on the clipboard.
    @Published private(set) var copied: Bool
    let thumbnail: NSImage

    /// The latest render, written for drag-out, sharing and "Copy".
    private(set) var workURL: URL?
    private(set) var rendered: RenderedResult?
    /// Set when this card's image is what the clipboard holds; later renders replace it there
    /// only while nothing else was copied since.
    private var clipboardChangeCount: Int?
    private var generation = 0
    private var flashGeneration = 0
    private var renderTask: Task<Void, Never>?

    init(capture: Capture, savedURL: URL?, onClipboard: Bool, settings: ScreenshotProSettings) {
        self.capture = capture
        self.savedURL = savedURL
        let format = savedURL.flatMap { ImageFormat(fileExtension: $0.pathExtension) }
            .flatMap { ResultRenderer.formats.contains($0) ? $0 : nil } ?? .png
        var recipe = ResultRecipe(level: savedURL == nil ? settings.clipboardOptimization : settings.saveOptimization,
                                  format: format)
        if savedURL != nil, settings.saveAtStandardResolution, capture.details.scale > 1 {
            recipe.downscale = 1 / Double(capture.details.scale)
        }
        initialRecipe = recipe
        self.recipe = recipe
        pixelSize = ResultRenderer.pixelSize(of: capture.image, recipe: recipe)
        name = savedURL?.deletingPathExtension().lastPathComponent ?? Self.defaultName(for: capture)
        thumbnail = Self.makeThumbnail(capture.image)
        copied = onClipboard
        if onClipboard { clipboardChangeCount = NSPasteboard.general.changeCount }
        measureOriginal()
        render(publish: false)
    }

    // MARK: State the card shows

    var format: ImageFormat { recipe.format }
    var fileName: String { "\(name).\(recipe.format.fileExtension)" }
    var isOriginal: Bool { recipe == .original(format: initialRecipe.format) }
    /// The restore button's job: back to the original, or (on the original) optimize again.
    var restoreLabel: String { isOriginal ? "Optimize" : "Restore original" }
    var restoreSymbol: String { isOriginal ? "wand.and.stars" : "arrow.uturn.backward" }

    // MARK: Changes

    func setDownscale(_ factor: Double) {
        change { $0.downscale = min(max(factor, 0.05), 1) }
    }

    func setLevel(_ level: OptimizationLevel) {
        change { $0.level = level; $0.quality = nil }
    }

    func setFormat(_ format: ImageFormat) {
        guard format != recipe.format else { return }
        change { $0.format = format; $0.quality = nil }
    }

    func setCrop(_ crop: CGRect?, outputSize: CGSize?) {
        change {
            $0.crop = crop
            $0.outputSize = outputSize
            $0.downscale = 1
        }
    }

    func restoreOrOptimize() {
        if isOriginal {
            var r = initialRecipe
            r.format = recipe.format
            change { $0 = r }
            showFlash("Optimized")
        } else {
            change { $0 = .original(format: initialRecipe.format) }
            showFlash("Restored original")
        }
    }

    /// Searches for a version under `target` bytes.
    func fit(under target: Int) {
        let original = UncheckedImage(capture.image)
        let scale = capture.details.scale
        let recipe = recipe
        let base = SettingsStore.shared.settings.jpegQuality
        generation += 1
        let mine = generation
        renderTask?.cancel()
        isBusy = true
        renderTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                try? ResultRenderer.fit(original.image, scale: scale, recipe: recipe, under: target,
                                        baseQuality: base, isCancelled: { Task.isCancelled })
            }.value
            guard let self, mine == self.generation, let result else { return }
            self.recipe = result.recipe
            self.finish(result, publish: true)
            self.showFlash(result.data.count <= target ? "Under \(ByteText.string(target))"
                                                        : "Smallest: \(ByteText.string(result.data.count))")
        }
    }

    func rename(to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty, clean != name else { return }
        if let saved = savedURL {
            let target = saved.deletingLastPathComponent().appendingPathComponent("\(clean).\(saved.pathExtension)")
            guard !FileManager.default.fileExists(atPath: target.path) else {
                showFlash("Name already used")
                return
            }
            do {
                try FileManager.default.moveItem(at: saved, to: target)
                savedURL = target
            } catch {
                showFlash("Could not rename")
                return
            }
        }
        name = clean
        if let rendered { writeWorkFile(rendered) }
    }

    // MARK: Output

    /// Puts the current version on the clipboard.
    func copy() {
        guard let rendered else { return }
        writeClipboard(rendered)
        copied = true
        showFlash("Copied")
    }

    /// Saves the current version to the output folder with the filename pattern, no dialog.
    func save() {
        guard let rendered else { return }
        let store = SettingsStore.shared
        let settings = store.settings
        let url = FilenamePattern.uniqueURL(folder: settings.outputFolderURL, pattern: settings.filenamePattern,
                                            details: capture.details, format: rendered.recipe.format,
                                            avoidOverwrite: settings.avoidOverwrite, counter: settings.outputFileCounter)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try rendered.data.write(to: url, options: .atomic)
        } catch {
            showFlash("Could not save")
            return
        }
        if FilenamePattern.usesCounter(settings.filenamePattern) {
            store.update { $0.outputFileCounter += 1 }
        }
        savedURL = url
        name = url.deletingPathExtension().lastPathComponent
        writeWorkFile(rendered)
        showFlash("Saved")
    }

    /// A destination saved the capture on its own (the default destinations): later changes
    /// rewrite that file. The card keeps showing its own version until something changes.
    public func adoptSavedFile(_ url: URL) {
        savedURL = url
        name = url.deletingPathExtension().lastPathComponent
        if let format = ImageFormat(fileExtension: url.pathExtension), ResultRenderer.formats.contains(format),
           format != recipe.format {
            recipe.format = format
            render(publish: false)
        }
    }

    /// Something else put this capture on the clipboard.
    public func markCopied() {
        copied = true
        clipboardChangeCount = NSPasteboard.general.changeCount
    }

    /// A file for drag-out and sharing: the current version, or a plain PNG while it renders.
    func fileForDrag() -> URL? {
        if let workURL, FileManager.default.fileExists(atPath: workURL.path) { return workURL }
        guard let data = try? ImageEncoder.data(for: capture.image, format: .png, scale: capture.details.scale),
              let url = try? workFileURL(ext: "png") else { return nil }
        try? data.write(to: url, options: .atomic)
        return url
    }

    /// The current version as a capture, for the editor.
    func currentCapture() -> Capture {
        guard let rendered else { return capture }
        var details = capture.details
        details.scale = rendered.scale
        return Capture(image: rendered.image, details: details)
    }

    // MARK: Rendering

    private func change(_ edit: (inout ResultRecipe) -> Void) {
        var r = recipe
        edit(&r)
        guard r != recipe else { return }
        recipe = r
        pixelSize = ResultRenderer.pixelSize(of: capture.image, recipe: r)
        render(publish: true)
    }

    /// Renders the current recipe. `publish` also updates the saved file and the clipboard;
    /// the first render only measures, since the capture already went to both.
    private func render(publish: Bool) {
        let original = UncheckedImage(capture.image)
        let scale = capture.details.scale
        let recipe = recipe
        let base = SettingsStore.shared.settings.jpegQuality
        generation += 1
        let mine = generation
        renderTask?.cancel()
        isBusy = true
        renderTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                try? ResultRenderer.render(original.image, scale: scale, recipe: recipe, baseQuality: base)
            }.value
            guard let self, mine == self.generation else { return }
            guard let result else {
                self.isBusy = false
                self.showFlash("Could not encode \(recipe.format.displayName)")
                return
            }
            self.finish(result, publish: publish)
        }
    }

    private func finish(_ result: RenderedResult, publish: Bool) {
        rendered = result
        bytes = result.data.count
        pixelSize = result.pixelSize
        isBusy = false
        writeWorkFile(result)
        guard publish else { return }
        updateSavedFile(result)
        if let count = clipboardChangeCount, count == NSPasteboard.general.changeCount {
            writeClipboard(result)
        }
    }

    private func measureOriginal() {
        let original = UncheckedImage(capture.image)
        let scale = capture.details.scale
        Task { [weak self] in
            let count = await Task.detached(priority: .utility) {
                (try? ImageEncoder.data(for: original.image, format: .png, scale: scale))?.count
            }.value
            self?.originalBytes = count
        }
    }

    private func writeWorkFile(_ result: RenderedResult) {
        guard let url = try? workFileURL(ext: result.recipe.format.fileExtension) else { return }
        if let old = workURL, old != url { try? FileManager.default.removeItem(at: old) }
        try? result.data.write(to: url, options: .atomic)
        workURL = url
    }

    private func workFileURL(ext: String) throws -> URL {
        let folder = ResultCards.workDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(name).\(ext)")
    }

    /// Rewrites the saved file. A new format gets a new extension; the old file goes to the Trash.
    private func updateSavedFile(_ result: RenderedResult) {
        guard let saved = savedURL else { return }
        let ext = result.recipe.format.fileExtension
        var target = saved
        if saved.pathExtension.lowercased() != ext {
            target = saved.deletingPathExtension().appendingPathExtension(ext)
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = saved.deletingLastPathComponent().appendingPathComponent("\(name) (\(n)).\(ext)")
                n += 1
            }
        }
        do {
            try result.data.write(to: target, options: .atomic)
            if target != saved { try? FileManager.default.trashItem(at: saved, resultingItemURL: nil) }
            savedURL = target
        } catch {
            showFlash("Could not update the saved file")
        }
    }

    private func writeClipboard(_ result: RenderedResult) {
        let pasteboard = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setData(result.data, forType: NSPasteboard.PasteboardType(result.recipe.format.utType.identifier))
        if result.recipe.format != .png, let workURL {
            // Apps that only read PNG or TIFF take the file instead.
            item.setString(workURL.absoluteString, forType: .fileURL)
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        clipboardChangeCount = pasteboard.changeCount
    }

    func showFlash(_ text: String) {
        flashGeneration += 1
        let mine = flashGeneration
        flash = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self, self.flashGeneration == mine else { return }
            self.flash = nil
        }
    }

    // MARK: Helpers

    private static func defaultName(for capture: Capture) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: capture.details.date))"
    }

    private static func makeThumbnail(_ image: CGImage) -> NSImage {
        let size = ImageFileDrag.fitted(CGSize(width: image.width, height: image.height), maxSide: 560)
        let thumb = ResultRenderer.resampled(image, to: size) ?? image
        return NSImage(cgImage: thumb, size: size)
    }
}
