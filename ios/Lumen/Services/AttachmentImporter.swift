import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision
import LumenCore

/// Conversion runs off the UI actor; no imported URL is retained after the bounded read.
enum AttachmentImporter {
    static func fromURL(_ url: URL) throws -> ChatAttachment {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw AttachmentError.invalid }
        guard (values.fileSize ?? Int.max) <= 30_000_000 else { throw AttachmentError.tooLarge }
        return try fromData(Data(contentsOf: url), name: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension))
    }
    /// The text of a PDF, Office or text file, for a project's files (larger than a message's attachment).
    static func text(of url: URL) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw AttachmentError.invalid }
        guard (values.fileSize ?? Int.max) <= 30_000_000 else { throw AttachmentError.tooLarge }
        return try text(Data(contentsOf: url), name: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension), pages: 1_000)
    }

    /// A PDF's text. Pages that are only a picture, as in a scan, are read on the iPhone with Apple's text recognition.
    private static func read(_ pdf: PDFDocument) -> String {
        var pages: [String] = [], scanned = 0
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.count >= 20 || scanned >= 60 { pages.append(text); continue }
            scanned += 1
            pages.append(autoreleasepool { recognized(page) } ?? text)
        }
        return pages.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func recognized(_ page: PDFPage) -> String? {
        let bounds = page.bounds(for: .cropBox), longest = max(bounds.width, bounds.height)
        guard longest > 0 else { return nil }
        let scale = 2200 / longest
        guard let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .cropBox).cgImage else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["en-US", "ar-SA"]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private static func text(_ data: Data, name: String, type: UTType?, pages: Int) throws -> String {
        if type?.conforms(to: .pdf) == true {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount <= pages else { throw AttachmentError.unsupported }
            return read(pdf)
        }
        let fileExtension = (name as NSString).pathExtension.lowercased()
        if OfficeReader.extensions.contains(fileExtension) {
            guard let text = try? OfficeReader.text(data, fileExtension: fileExtension) else { throw AttachmentError.invalid }
            return text
        }
        let extensions = Set(["txt","md","markdown","csv","tsv","json","html","xml","js","jsx","ts","tsx","py","java","c","cpp","h","go","rs","rb","php","sql","css","log","yaml","yml","toml","sh"])
        guard type?.conforms(to: .text) == true || extensions.contains(fileExtension) else { throw AttachmentError.unsupported }
        guard !data.contains(0), let string = String(data: data, encoding: .utf8) else { throw AttachmentError.invalid }
        return string
    }

    static func fromData(_ data: Data, name: String, type: UTType?) throws -> ChatAttachment {
        guard data.count <= 30_000_000 else { throw AttachmentError.tooLarge }
        if type?.conforms(to: .image) == true {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 40_000, height <= 40_000,
                  Double(width) * Double(height) <= 80_000_000 else { throw AttachmentError.invalid }
            var longest = 1600
            while longest >= 400 {
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw AttachmentError.invalid }
                let bytes = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { throw AttachmentError.invalid }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw AttachmentError.invalid }
                if bytes.length <= 600_000 {
                    let file = ChatAttachment(name: String(name.prefix(150)) + (name.lowercased().hasSuffix(".jpg") ? "" : ".jpg"), kind: .image, mime: "image/jpeg", data: bytes as Data)
                    try file.validate(); return file
                }
                longest /= 2
            }
            throw AttachmentError.tooLarge
        }
        let text = ChatAttachment.fitting(try text(data, name: name, type: type, pages: 1_000))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AttachmentError.unsupported }
        let file = ChatAttachment(name: type?.conforms(to: .pdf) == true || OfficeReader.extensions.contains((name as NSString).pathExtension.lowercased()) ? ChatAttachment.extractedTextName(name) : String(name.prefix(160)), kind: .text, mime: "text/plain", text: text)
        try file.validate(); return file
    }
}
