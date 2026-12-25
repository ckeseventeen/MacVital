import AppKit
import Foundation

/// Versioned disk persistence for whiteboard boards and imported images.
///
/// Kept independent of `MacVitalKit` so `MacVitalAppLogicTests` can compile and
/// test whiteboard persistence directly without pulling in cleanup logic.
struct WhiteboardStore {
    static let currentVersion = 1

    struct PersistedBoard {
        var id: UUID
        var name: String
        var objects: [AnnotationObject]
        var image: NSImage?
        var canvasSize: CGSize?
    }

    struct LoadResult {
        var boards: [PersistedBoard]
        var errorMessage: String?
        var backupPath: String?
    }

    enum StoreError: LocalizedError {
        case imageEncodingFailed(boardName: String)

        var errorDescription: String? {
            switch self {
            case .imageEncodingFailed(let boardName):
                return "无法编码白板「\(boardName)」的底图。"
            }
        }
    }

    let directory: URL
    private var manifestURL: URL { directory.appendingPathComponent("boards.json") }
    private var imagesDirectory: URL { directory.appendingPathComponent("images", isDirectory: true) }

    init(directory: URL) {
        self.directory = directory
    }

    func load() -> LoadResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: manifestURL.path) else {
            return LoadResult(boards: [], errorMessage: nil, backupPath: nil)
        }
        do {
            let data = try Data(contentsOf: manifestURL)
            let document = try JSONDecoder().decode(DocumentDTO.self, from: data)
            guard document.version == Self.currentVersion else {
                let backup = backupCorruptManifest()
                return LoadResult(
                    boards: [],
                    errorMessage: "白板数据版本不受支持（v\(document.version)），已备份旧文件并新建空白白板。",
                    backupPath: backup
                )
            }
            let boards = document.boards.map { dto -> PersistedBoard in
                let imageURL = imagesDirectory.appendingPathComponent("\(dto.id.uuidString).png")
                let image = dto.hasImage ? NSImage(contentsOf: imageURL) : nil
                return PersistedBoard(
                    id: dto.id,
                    name: dto.name,
                    objects: dto.objects.map { $0.toModel() },
                    image: image,
                    canvasSize: dto.canvasSize.map { CGSize(width: $0.width, height: $0.height) }
                )
            }
            return LoadResult(boards: boards, errorMessage: nil, backupPath: nil)
        } catch {
            let backup = backupCorruptManifest()
            return LoadResult(
                boards: [],
                errorMessage: "白板数据已损坏，已备份旧文件并新建空白白板。",
                backupPath: backup
            )
        }
    }

    func save(_ boards: [PersistedBoard]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)

        var activeImageNames = Set<String>()
        var dtoBoards: [BoardDTO] = []

        for board in boards {
            let hasImage: Bool
            if let image = board.image {
                let filename = "\(board.id.uuidString).png"
                let imageURL = imagesDirectory.appendingPathComponent(filename)
                guard let png = Self.pngData(from: image) else {
                    throw StoreError.imageEncodingFailed(boardName: board.name)
                }
                try png.write(to: imageURL, options: .atomic)
                activeImageNames.insert(filename)
                hasImage = true
            } else {
                hasImage = false
            }

            dtoBoards.append(BoardDTO(
                id: board.id,
                name: board.name,
                objects: board.objects.map(ObjectDTO.init(from:)),
                canvasSize: board.canvasSize.map { SizeDTO(width: $0.width, height: $0.height) },
                hasImage: hasImage
            ))
        }

        let existingImages = (try? fm.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in existingImages where url.pathExtension.lowercased() == "png" {
            if !activeImageNames.contains(url.lastPathComponent) {
                try? fm.removeItem(at: url)
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(DocumentDTO(version: Self.currentVersion, boards: dtoBoards))
        try data.write(to: manifestURL, options: .atomic)
    }

    private func backupCorruptManifest() -> String? {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupURL = directory.appendingPathComponent("boards.corrupt-\(formatter.string(from: Date())).json")
        do {
            if fm.fileExists(atPath: backupURL.path) {
                try fm.removeItem(at: backupURL)
            }
            try fm.copyItem(at: manifestURL, to: backupURL)
            return backupURL.path
        } catch {
            return nil
        }
    }

    private static func pngData(from image: NSImage) -> Data? {
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        var rect = CGRect(origin: .zero, size: image.size)
        guard rect.width > 0, rect.height > 0,
              let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - DTOs

    private struct DocumentDTO: Codable {
        var version: Int
        var boards: [BoardDTO]
    }

    private struct BoardDTO: Codable {
        var id: UUID
        var name: String
        var objects: [ObjectDTO]
        var canvasSize: SizeDTO?
        var hasImage: Bool
    }

    private struct SizeDTO: Codable {
        var width: CGFloat
        var height: CGFloat
    }

    private struct PointDTO: Codable {
        var x: CGFloat
        var y: CGFloat

        init(_ point: CGPoint) {
            self.x = point.x
            self.y = point.y
        }

        var cgPoint: CGPoint { CGPoint(x: x, y: y) }
    }

    private struct RectDTO: Codable {
        var x: CGFloat
        var y: CGFloat
        var width: CGFloat
        var height: CGFloat

        init(_ rect: CGRect) {
            self.x = rect.origin.x
            self.y = rect.origin.y
            self.width = rect.size.width
            self.height = rect.size.height
        }

        var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    private struct ColorDTO: Codable {
        var red: CGFloat
        var green: CGFloat
        var blue: CGFloat
        var alpha: CGFloat

        init(_ color: NSColor) {
            let resolved = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) ?? .black
            self.red = resolved.redComponent
            self.green = resolved.greenComponent
            self.blue = resolved.blueComponent
            self.alpha = resolved.alphaComponent
        }

        var nsColor: NSColor {
            NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }
    }

    private struct StyleDTO: Codable {
        var color: ColorDTO
        var lineWidth: CGFloat
        var isHighlighter: Bool
        var isFilled: Bool

        init(_ style: AnnotationStyle) {
            self.color = ColorDTO(style.color)
            self.lineWidth = style.lineWidth
            self.isHighlighter = style.isHighlighter
            self.isFilled = style.isFilled
        }

        func toModel() -> AnnotationStyle {
            AnnotationStyle(
                color: color.nsColor,
                lineWidth: lineWidth,
                isHighlighter: isHighlighter,
                isFilled: isFilled
            )
        }
    }

    private enum ShapeDTO: Codable {
        case freehand([PointDTO])
        case rectangle(RectDTO)
        case ellipse(RectDTO)
        case arrow(from: PointDTO, to: PointDTO)
        case text(String, origin: PointDTO, fontSize: CGFloat)

        init(_ shape: AnnotationShape) {
            switch shape {
            case .freehand(let points):
                self = .freehand(points.map(PointDTO.init))
            case .rectangle(let rect):
                self = .rectangle(RectDTO(rect))
            case .ellipse(let rect):
                self = .ellipse(RectDTO(rect))
            case .arrow(let from, let to):
                self = .arrow(from: PointDTO(from), to: PointDTO(to))
            case .text(let string, let origin, let fontSize):
                self = .text(string, origin: PointDTO(origin), fontSize: fontSize)
            }
        }

        func toModel() -> AnnotationShape {
            switch self {
            case .freehand(let points):
                return .freehand(points.map(\.cgPoint))
            case .rectangle(let rect):
                return .rectangle(rect.cgRect)
            case .ellipse(let rect):
                return .ellipse(rect.cgRect)
            case .arrow(let from, let to):
                return .arrow(from: from.cgPoint, to: to.cgPoint)
            case .text(let string, let origin, let fontSize):
                return .text(string, origin: origin.cgPoint, fontSize: fontSize)
            }
        }
    }

    private struct ObjectDTO: Codable {
        var id: UUID
        var shape: ShapeDTO
        var style: StyleDTO

        init(from object: AnnotationObject) {
            self.id = object.id
            self.shape = ShapeDTO(object.shape)
            self.style = StyleDTO(object.style)
        }

        func toModel() -> AnnotationObject {
            AnnotationObject(id: id, shape: shape.toModel(), style: style.toModel())
        }
    }
}
