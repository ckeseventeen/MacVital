import AppKit
import XCTest

final class WhiteboardTests: XCTestCase {
    @MainActor
    func testDrawingSurvivesCanvasRecreation() async {
        let model = WhiteboardViewModel()
        var canvas: AnnotationCanvasView? = AnnotationCanvasView()
        model.attach(canvas!)
        let mark = AnnotationObject(
            shape: .rectangle(CGRect(x: 10, y: 20, width: 30, height: 40)),
            style: model.style
        )
        canvas!.document.checkpoint()
        canvas!.document.append(mark)
        canvas!.onChange?()
        XCTAssertTrue(model.canUndo)
        canvas = nil
        let replacement = AnnotationCanvasView()
        model.attach(replacement)
        XCTAssertEqual(replacement.document.objects, [mark])
        XCTAssertFalse(model.canUndo, "A recreated canvas has no undo history")
    }

    @MainActor
    func testBoardSwitchAndUndoDoNotChangeOtherBoard() async {
        let model = WhiteboardViewModel()
        let canvas = AnnotationCanvasView()
        model.attach(canvas)
        let mark = AnnotationObject(
            shape: .ellipse(CGRect(x: 0, y: 0, width: 20, height: 20)), style: model.style
        )
        canvas.document.checkpoint()
        canvas.document.append(mark)
        canvas.onChange?()
        model.addBoard()
        XCTAssertTrue(canvas.document.isEmpty)
        model.undo()
        XCTAssertTrue(canvas.document.isEmpty)
        model.select(0)
        XCTAssertEqual(canvas.document.objects, [mark])
        model.clear()
        XCTAssertTrue(model.current.objects.isEmpty)
        model.undo()
        XCTAssertEqual(model.current.objects, [mark])
    }

    @MainActor
    func testDeletingLastBoardLeavesUsableCanvas() async {
        let model = WhiteboardViewModel()
        let canvas = AnnotationCanvasView()
        model.attach(canvas)
        model.deleteCurrentBoard()
        XCTAssertEqual(model.boards.count, 1)
        XCTAssertEqual(model.currentIndex, 0)
        XCTAssertTrue(canvas.document.isEmpty)
        model.addBoard()
        model.deleteCurrentBoard()
        XCTAssertEqual(model.currentIndex, 0)
    }

    @MainActor
    func testExportLayoutKeepsBackdropAndMarksAligned() {
        let canvasSize = CGSize(width: 800, height: 800)
        let imageSize = CGSize(width: 800, height: 400)
        let pageRect = CGRect(x: 0, y: 0, width: 1600, height: 1000)

        let layout = WhiteboardViewModel.exportLayout(
            sourceCanvasSize: canvasSize,
            imageSize: imageSize,
            pageRect: pageRect
        )
        XCTAssertEqual(layout.scale, 1.25, accuracy: 0.0001)
        XCTAssertEqual(layout.offset.x, 300, accuracy: 0.0001)
        XCTAssertEqual(layout.offset.y, 0, accuracy: 0.0001)

        let imageRect = layout.imageRect!
        XCTAssertEqual(imageRect.origin.x, 300, accuracy: 0.0001)
        XCTAssertEqual(imageRect.origin.y, 250, accuracy: 0.0001)
        XCTAssertEqual(imageRect.size.width, 1000, accuracy: 0.0001)
        XCTAssertEqual(imageRect.size.height, 500, accuracy: 0.0001)

        // A mark drawn at the image's bottom-left corner on canvas maps onto
        // the exact exported image corner.
        let onCanvas = AnnotationCanvasView.aspectFitRect(for: imageSize, in: CGRect(origin: .zero, size: canvasSize))
        let mappedX = layout.offset.x + onCanvas.minX * layout.scale
        let mappedY = layout.offset.y + onCanvas.minY * layout.scale
        XCTAssertEqual(mappedX, imageRect.minX, accuracy: 0.0001)
        XCTAssertEqual(mappedY, imageRect.minY, accuracy: 0.0001)
    }

    @MainActor
    func testWhiteboardPersistenceRoundTripAndCorruptBackup() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacVitalWhiteboard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = WhiteboardViewModel(storageDirectory: dir)
        let canvas = AnnotationCanvasView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        model.attach(canvas)
        let mark = AnnotationObject(
            shape: .rectangle(CGRect(x: 10, y: 20, width: 30, height: 40)),
            style: model.style
        )
        canvas.document.checkpoint()
        canvas.document.append(mark)
        canvas.onChange?()
        model.addBoard()

        let reloaded = WhiteboardViewModel(storageDirectory: dir)
        XCTAssertEqual(reloaded.boards.count, 2)
        XCTAssertEqual(reloaded.boards[0].objects.count, 1)
        XCTAssertEqual(reloaded.boards[0].objects.first?.id, mark.id)
        XCTAssertEqual(reloaded.boards[0].canvasSize, CGSize(width: 800, height: 600))
        XCTAssertNil(reloaded.errorMessage)

        let manifest = dir.appendingPathComponent("boards.json")
        try Data("{corrupt".utf8).write(to: manifest, options: .atomic)
        let recovered = WhiteboardViewModel(storageDirectory: dir)
        XCTAssertNotNil(recovered.errorMessage)
        XCTAssertEqual(recovered.boards.count, 1)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(files.contains { $0.hasPrefix("boards.corrupt-") && $0.hasSuffix(".json") })
    }
}
