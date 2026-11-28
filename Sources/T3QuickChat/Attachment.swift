import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A file or image waiting in the composer, or shown on a sent message.
struct ComposerAttachment: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let mimeType: String
    let data: Data
    /// Sent to the model as an image. Everything else is a file the agent opens by path.
    let isImage: Bool
    let thumbnail: NSImage?

    static func == (lhs: ComposerAttachment, rhs: ComposerAttachment) -> Bool { lhs.id == rhs.id }

    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file) }

    /// What crosses to the server actor.
    var outgoing: OutgoingAttachment { OutgoingAttachment(name: name, mimeType: mimeType, data: data, isImage: isImage) }

    // T3 Code's limits for one message.
    static let maxImageBytes = 10 * 1024 * 1024
    static let maxFileBytes = 50 * 1024 * 1024
    static let maxCount = 100
    /// Image types the providers take as they are; other images are converted to PNG.
    private static let nativeImageTypes: Set<String> = ["image/gif", "image/jpeg", "image/png", "image/webp"]

    enum Problem: LocalizedError {
        case folder(String)
        case unreadable(String)
        case empty(String)
        case tooLarge(String, limit: Int)

        var errorDescription: String? {
            switch self {
            case let .folder(name): return "\"\(name)\" is a folder. Attach files instead."
            case let .unreadable(name): return "Couldn't read \"\(name)\"."
            case let .empty(name): return "\"\(name)\" is empty."
            case let .tooLarge(name, limit):
                return "\"\(name)\" is over the \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)) limit."
            }
        }
    }

    init(fileURL url: URL) throws {
        let name = url.lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw Problem.unreadable(name) }
        if isDirectory.boolValue { throw Problem.folder(name) }
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > Self.maxFileBytes {
            throw Problem.tooLarge(name, limit: Self.maxFileBytes)
        }
        guard let data = try? Data(contentsOf: url) else { throw Problem.unreadable(name) }
        let type = UTType(filenameExtension: url.pathExtension)
        try self.init(name: name, data: data, type: type)
    }

    /// Image bytes with no file behind them, e.g. a screenshot on the clipboard.
    init(imageData data: Data, name: String = "image.png") throws {
        try self.init(name: name, data: data, type: .image)
    }

    private init(name: String, data: Data, type: UTType?) throws {
        guard !data.isEmpty else { throw Problem.empty(name) }
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        if type?.conforms(to: .image) == true, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
            var imageData = data
            var imageName = name
            var imageMime = mime
            let detected = (CGImageSourceGetType(source) as String?).flatMap { UTType($0)?.preferredMIMEType }
            if let detected { imageMime = detected }
            if !Self.nativeImageTypes.contains(imageMime) {
                guard let png = Self.png(from: source) else { throw Problem.unreadable(name) }
                imageData = png
                imageMime = "image/png"
                imageName = (name as NSString).deletingPathExtension + ".png"
            }
            guard imageData.count <= Self.maxImageBytes else { throw Problem.tooLarge(name, limit: Self.maxImageBytes) }
            self.name = imageName
            mimeType = imageMime
            self.data = imageData
            isImage = true
            thumbnail = Self.thumbnail(from: source)
        } else {
            guard data.count <= Self.maxFileBytes else { throw Problem.tooLarge(name, limit: Self.maxFileBytes) }
            self.name = name
            mimeType = mime
            self.data = data
            isImage = false
            thumbnail = nil
        }
    }

    private static func png(from source: CGImageSource) -> Data? {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static func thumbnail(from source: CGImageSource) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    // MARK: Pasteboard

    /// Files or an image on the pasteboard, or nil when it holds something to paste as text.
    /// Throws when it holds files that can't be attached.
    static func fromPasteboard(_ pasteboard: NSPasteboard) throws -> [ComposerAttachment]? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return try urls.map { try ComposerAttachment(fileURL: $0) } }

        // A bare image, such as a screenshot copied to the clipboard. Text that comes with
        // an image (copying from a document) is pasted as text instead.
        let types = pasteboard.types ?? []
        guard !types.contains(.string) else { return nil }
        for type in [NSPasteboard.PasteboardType.png, .tiff] where types.contains(type) {
            if let data = pasteboard.data(forType: type) { return [try ComposerAttachment(imageData: data)] }
        }
        return nil
    }
}

struct OutgoingAttachment: Sendable {
    let name: String
    let mimeType: String
    let data: Data
    let isImage: Bool
}
