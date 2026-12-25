import AppKit
import UniformTypeIdentifiers

/// Multi-board whiteboard state.
///
/// A board is annotation objects plus an optional imported image. Drawing is
/// the same `AnnotationCanvasView` used by the screen overlay and the
/// screenshot editor — the whiteboard is that canvas over a blank page.
@MainActor
@Observable
final class WhiteboardViewModel {
    struct Board: Identifiable {
        let id: UUID
        var name: String
        var objects: [AnnotationObject]
        var image: NSImage?
        var canvasSize: CGSize?

        init(
            id: UUID = UUID(),
            name: String,
            objects: [AnnotationObject] = [],
            image: NSImage? = nil,
            canvasSize: CGSize? = nil
        ) {
            self.id = id
            self.name = name
            self.objects = objects
            self.image = image
            self.canvasSize = canvasSize
        }
    }

    struct ExportLayout: Equatable {
        let scale: CGFloat
        let offset: CGPoint
        let imageRect: CGRect?
    }

    private(set) var boards: [Board] = [Board(name: "白板 1")]
    private(set) var currentIndex = 0
    var tool: AnnotationTool = .pen
    var colorIndex = 6   // near-black reads best on white
    var widthIndex = 1
    var errorMessage: String?
    private(set) var canUndo = false

    @ObservationIgnored private let store: WhiteboardStore?
    @ObservationIgnored weak var canvas: AnnotationCanvasView?

    init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            let store = WhiteboardStore(directory: storageDirectory)
            self.store = store
            let loaded = store.load()
            if !loaded.boards.isEmpty {
                self.boards = loaded.boards.map {
                    Board(
                        id: $0.id,
                        name: $0.name,
                        objects: $0.objects,
                        image: $0.image,
                        canvasSize: $0.canvasSize
                    )
                }
            }
            if let message = loaded.errorMessage {
                self.errorMessage = message
            }
        } else {
            self.store = nil
        }
    }

    static func defaultStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MacVital", isDirectory: true)
            .appendingPathComponent("Whiteboard", isDirectory: true)
    }

    var current: Board { boards[currentIndex] }

    var style: AnnotationStyle {
        AnnotationStyle(
            color: AnnotationPalette.colors[colorIndex],
            lineWidth: AnnotationPalette.widths[widthIndex]
        )
    }

    // MARK: - Boards

    func select(_ index: Int) {
        guard index != currentIndex, boards.indices.contains(index) else { return }
        commitCurrent()
        currentIndex = index
        loadCurrentIntoCanvas()
        persist()
    }

    func addBoard() {
        commitCurrent()
        boards.append(Board(name: "白板 \(boards.count + 1)"))
        currentIndex = boards.count - 1
        loadCurrentIntoCanvas()
        persist()
    }

    func deleteCurrentBoard() {
        guard boards.count > 1 else {
            // Never leave the user with no canvas; clearing is the sane
            // interpretation of "delete" when only one board is left.
            boards[0] = Board(name: boards[0].name)
            loadCurrentIntoCanvas()
            persist()
            return
        }
        boards.remove(at: currentIndex)
        currentIndex = min(currentIndex, boards.count - 1)
        loadCurrentIntoCanvas()
        persist()
    }

    /// Pull whatever is on the canvas back into the board before switching
    /// away, or the drawing is lost the moment the user clicks another tab.
    private func commitCurrent() {
        guard let canvas, boards.indices.contains(currentIndex) else { return }
        boards[currentIndex].objects = canvas.document.objects
        if canvas.bounds.width > 0, canvas.bounds.height > 0 {
            boards[currentIndex].canvasSize = canvas.bounds.size
        }
    }

    private func loadCurrentIntoCanvas() {
        guard let canvas else { return }
        canvas.document.load(current.objects)
        canvas.backdrop = current.image
        canvas.needsDisplay = true
        refreshUndoState()
    }

    private func persist() {
        guard let store else { return }
        let payload = boards.map {
            WhiteboardStore.PersistedBoard(
                id: $0.id,
                name: $0.name,
                objects: $0.objects,
                image: $0.image,
                canvasSize: $0.canvasSize
            )
        }
        do {
            try store.save(payload)
        } catch {
            errorMessage = "保存白板失败：\(error.localizedDescription)"
        }
    }

    func attach(_ canvas: AnnotationCanvasView) {
        self.canvas = canvas
        canvas.backdropContentMode = .aspectFit
        canvas.backdrop = current.image
        canvas.document.load(current.objects)
        canvas.onChange = { [weak self] in
            self?.commitCurrent()
            self?.refreshUndoState()
            self?.persist()
        }
        refreshUndoState()
    }

    /// Strictly `canUndo`, matching `ScreenPenController`.
    ///
    /// This read `canUndo || !isEmpty`, which is the exact bug the pen fixed
    /// and this copy kept: a board loaded from another tab has objects but an
    /// empty undo stack, so the button lit up and did nothing when pressed —
    /// indistinguishable from a missed click.
    private func refreshUndoState() {
        canUndo = canvas?.document.canUndo ?? false
    }

    // MARK: - Commands

    func undo() { canvas?.undo() }
    func redo() { canvas?.redo() }
    func clear() {
        canvas?.clear()
        commitCurrent()
        refreshUndoState()
        persist()
    }

    // MARK: - Import / export

    func importImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "选择要导入到当前白板的图片"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let image = NSImage(contentsOf: url) else {
            errorMessage = "无法读取这个图片文件。"
            return
        }
        boards[currentIndex].image = image
        canvas?.backdrop = image
        canvas?.needsDisplay = true
        persist()
    }

    func removeImage() {
        boards[currentIndex].image = nil
        canvas?.backdrop = nil
        canvas?.needsDisplay = true
        persist()
    }

    /// Export the *current* board. Multi-board export goes to PDF, one page
    /// each, which is why the format choice matters here.
    func export(as format: ExportFormat) {
        commitCurrent()

        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = format == .pdf ? "白板.pdf" : "\(current.name).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            switch format {
            case .png:
                guard let data = renderPNG(board: current) else {
                    errorMessage = "无法生成图片。"
                    return
                }
                try data.write(to: url, options: .atomic)
            case .pdf:
                guard let data = renderPDF(boards: boards) else {
                    errorMessage = "无法生成 PDF。"
                    return
                }
                try data.write(to: url, options: .atomic)
            }
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    enum ExportFormat: String, CaseIterable, Identifiable {
        case png
        case pdf
        var id: String { rawValue }
        var title: String { self == .png ? "PNG（当前白板）" : "PDF（全部白板）" }
        var contentType: UTType { self == .png ? .png : .pdf }
    }

    /// A fixed 1600×1000 page. Exporting at the window's current size would
    /// make the output depend on how the user happened to resize the app.
    private static let pageSize = CGSize(width: 1600, height: 1000)

    /// The largest centred rect of `size`'s aspect ratio that fits in `bounds`.
    private static func fit(_ size: CGSize, into bounds: CGRect) -> CGRect {
        AnnotationCanvasView.aspectFitRect(for: size, in: bounds)
    }

    /// Maps the canvas viewport uniformly into `pageRect` and projects the
    /// aspect-fitted backdrop through the same scale and offset so marks stay
    /// aligned with the image regardless of window aspect ratio.
    static func exportLayout(
        sourceCanvasSize: CGSize?,
        imageSize: CGSize?,
        pageRect: CGRect
    ) -> ExportLayout {
        let canvasSize: CGSize
        if let sourceCanvasSize, sourceCanvasSize.width > 0, sourceCanvasSize.height > 0 {
            canvasSize = sourceCanvasSize
        } else {
            canvasSize = pageRect.size
        }
        let canvasRect = CGRect(origin: .zero, size: canvasSize)
        let fittedCanvas = fit(canvasSize, into: pageRect)
        let scale = fittedCanvas.width / max(canvasSize.width, 1)
        let offset = fittedCanvas.origin

        let imageRect: CGRect?
        if let imageSize, imageSize.width > 0, imageSize.height > 0 {
            let onCanvas = AnnotationCanvasView.aspectFitRect(for: imageSize, in: canvasRect)
            imageRect = CGRect(
                x: offset.x + onCanvas.minX * scale,
                y: offset.y + onCanvas.minY * scale,
                width: onCanvas.width * scale,
                height: onCanvas.height * scale
            )
        } else {
            imageRect = nil
        }

        return ExportLayout(scale: scale, offset: offset, imageRect: imageRect)
    }

    private func renderPNG(board: Board) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(Self.pageSize.width), pixelsHigh: Int(Self.pageSize.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = Self.pageSize

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        drawBoard(board, in: CGRect(origin: .zero, size: Self.pageSize))
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .png, properties: [:])
    }

    private func renderPDF(boards: [Board]) -> Data? {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: Self.pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else { return nil }

        for board in boards {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            drawBoard(board, in: mediaBox)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Objects were laid out in view coordinates; project both the backdrop and
    /// the marks through the same transform so export matches what was drawn.
    private func drawBoard(_ board: Board, in rect: CGRect) {
        NSColor.white.setFill()
        rect.fill()

        let liveSize = canvas?.bounds.size
        let fallbackLiveSize = (liveSize.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil })
        let layout = Self.exportLayout(
            sourceCanvasSize: board.canvasSize ?? fallbackLiveSize,
            imageSize: board.image?.size,
            pageRect: rect
        )
        if let image = board.image, let imageRect = layout.imageRect {
            image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1)
        }

        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: layout.offset.x, yBy: layout.offset.y)
        transform.scaleX(by: layout.scale, yBy: layout.scale)
        transform.concat()
        for object in board.objects { object.draw() }
        NSGraphicsContext.restoreGraphicsState()
    }
}
