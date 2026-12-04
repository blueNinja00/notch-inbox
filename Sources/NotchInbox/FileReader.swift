import AppKit
import PDFKit

/// Reads a file you give the assistant: a text file as it is, a PDF's or a document's text
/// (as macOS reads them), a picture made small enough to send. It all happens on this Mac:
/// what's read only goes anywhere when you send your question.
enum FileReader {
    static func read(_ url: URL) -> Result<ChatFile, ChatFileProblem> {
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey])
        let reading = ChatFiles.reading(forName: name)
        if case .refused(let why) = reading {
            return .failure(ChatFileProblem(message: why))
        }
        if values?.isDirectory == true && values?.isPackage != true {
            return .failure(ChatFileProblem(message: "\(name) is a folder. Attach the files in it instead."))
        }
        if let size = values?.fileSize, size > ChatFiles.mostBytes {
            return .failure(ChatFileProblem(message: "\(name) is too big to read."))
        }
        switch reading {
        case .refused(let why):
            return .failure(ChatFileProblem(message: why))
        case .pdf:
            guard let document = PDFDocument(url: url) else { return .failure(ChatFileProblem(message: "\(name) couldn't be opened.")) }
            if document.isLocked {
                return .failure(ChatFileProblem(message: "\(name) is locked with a password."))
            }
            return ChatFiles.textFile(named: name, text: document.string ?? "", pdf: true)
        case .document:
            guard let text = documentText(url) else { return .failure(ChatFileProblem(message: "\(name) couldn't be read.")) }
            return ChatFiles.textFile(named: name, text: text)
        case .picture:
            return picture(NSImage(contentsOf: url), named: name)
        case .text, .unknown:
            guard let data = try? Data(contentsOf: url) else { return .failure(ChatFileProblem(message: "\(name) couldn't be opened.")) }
            guard let text = ChatFiles.text(from: data) else {
                return .failure(ChatFileProblem(message: "\(name) isn't a kind of file the assistant can read. It reads text, PDFs, Word documents and pictures."))
            }
            return ChatFiles.textFile(named: name, text: text)
        }
    }

    /// The text of a Word, RTF or OpenDocument file, as macOS reads it.
    private static func documentText(_ url: URL) -> String? {
        let type: NSAttributedString.DocumentType
        switch url.pathExtension.lowercased() {
        case "docx": type = .officeOpenXML
        case "doc": type = .docFormat
        case "odt": type = .openDocument
        case "rtfd": type = .rtfd
        default: type = .rtf
        }
        return try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil).string
    }

    /// A picture made ready to send: no bigger across than Claude looks at, as PNG (sharp
    /// text in screenshots) or, if that's too big, as JPEG.
    static func picture(_ image: NSImage?, named name: String) -> Result<ChatFile, ChatFileProblem> {
        guard let image = image, let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              pixels.width > 0, pixels.height > 0 else {
            return .failure(ChatFileProblem(message: "\(name) couldn't be opened as a picture."))
        }
        let scale = min(1, Double(ChatFiles.pictureSide) / Double(max(pixels.width, pixels.height)))
        let width = max(1, Int((Double(pixels.width) * scale).rounded()))
        let height = max(1, Int((Double(pixels.height) * scale).rounded()))
        if let png = drawn(pixels, width: width, height: height, white: false)?.representation(using: .png, properties: [:]),
           png.count <= 1_500_000 {
            return ChatFiles.picture(named: name, mediaType: "image/png", data: png)
        }
        // A photo: JPEG is far smaller. (It has no see-through parts, so they go white.)
        if let jpeg = drawn(pixels, width: width, height: height, white: true)?
            .representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            return ChatFiles.picture(named: name, mediaType: "image/jpeg", data: jpeg)
        }
        return .failure(ChatFileProblem(message: "\(name) couldn't be made ready to send."))
    }

    private static func drawn(_ pixels: CGImage, width: Int, height: Int, white: Bool) -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        if white {
            NSColor.white.setFill()
            frame.fill()
        }
        NSImage(cgImage: pixels, size: frame.size).draw(in: frame)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    /// A picture that was copied (a screenshot taken to the clipboard, say).
    static func copiedPicture(from pasteboard: NSPasteboard) -> Result<ChatFile, ChatFileProblem>? {
        guard let image = NSImage(pasteboard: pasteboard) else { return nil }
        return picture(image, named: "Copied picture.png")
    }
}
