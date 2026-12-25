import Foundation

public enum AttachmentError: Error, LocalizedError, Sendable {
    case invalid, tooLarge, unsupported, unavailable, modelCannotReadImages, tooMany
    public var errorDescription: String? {
        switch self {
        case .invalid: "This file could not be read. It may be damaged or protected with a password."
        case .tooLarge: "This is too large to attach. Files can be up to 30 MB, with up to \(ChatAttachment.maximumMessageText / 1000) KB of text in one message."
        case .unsupported: "This file type can't be read yet. Attach a photo, PDF, Word, Excel, PowerPoint or text file."
        case .unavailable: "An attachment is unavailable on this iPhone. Reconnect and reopen the chat, or attach the file again."
        case .modelCannotReadImages: "This model does not support image input. Choose a supported vision model before sending."
        case .tooMany: "Attach up to four files per message."
        }
    }
}

public struct ChatAttachment: Identifiable, Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case image, text, unsupported }
    /// A longer file keeps its beginning. A chat message is stored as one record of at most 1 MB, files included.
    public static let maximumText = 400_000
    public static let maximumMessageText = 700_000
    public let id: String
    public let name: String
    public let kind: Kind
    public let mime: String
    public let size: Int
    public var text: String?
    /// Hydrated only for a provider request or an explicit protected original file. Never encoded in chat snapshots.
    public var data: Data?
    private enum CodingKeys: String, CodingKey { case id, name, kind, mime, size, text }
    public init(id: String = UUID().uuidString, name: String, kind: Kind, mime: String, text: String? = nil, data: Data? = nil, size: Int? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.mime = mime; self.text = text; self.data = data
        self.size = size ?? data?.count ?? text?.utf8.count ?? 0
    }
    /// A file's text, cut to what a message can hold.
    public static func fitting(_ text: String) -> String {
        guard text.utf8.count > maximumText else { return text }
        return String(decoding: text.utf8.prefix(maximumText), as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFD}")) + "\n[… the rest of this file was too long to attach]"
    }
    public static func extractedTextName(_ name: String) -> String {
        let base = String(name.prefix(156))
        return base.lowercased().hasSuffix(".txt") ? base : base + ".txt"
    }
    public static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id != "." && id != ".." && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "_-.".contains(Character($0)) }
    }
    public func validate(requireContent: Bool = true) throws {
        guard Self.validID(id), !name.isEmpty, name.count <= 160, !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), size >= 0 else { throw AttachmentError.invalid }
        switch kind {
        case .text:
            if requireContent && (text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false) { throw AttachmentError.unavailable }
            if (text?.utf8.count ?? 0) > Self.maximumText + 200 { throw AttachmentError.tooLarge }
        case .image:
            guard ["image/jpeg", "image/png"].contains(mime) else { throw AttachmentError.unsupported }
            guard size <= 600_000, (data?.count ?? 0) <= 600_000 else { throw AttachmentError.tooLarge }
            if requireContent {
                guard let data else { throw AttachmentError.unavailable }
                let prefix = Array(data.prefix(8))
                guard mime == "image/jpeg" ? prefix.starts(with: [0xff,0xd8,0xff]) : prefix == [137,80,78,71,13,10,26,10] else { throw AttachmentError.invalid }
            }
        case .unsupported: if requireContent { throw AttachmentError.unsupported }
        }
    }
    public var metadata: ChatAttachment { var copy = self; copy.data = nil; return copy }
    public var webFields: [String: Any] {
        var fields: [String: Any] = ["id": id, "name": name, "kind": kind.rawValue, "mime": mime, "size": size, "stored": true]
        if let text { fields["text"] = text }
        return fields
    }
    public static func web(_ fields: [String: Any]) -> ChatAttachment? {
        guard let id = fields["id"] as? String, let name = fields["name"] as? String else { return nil }
        let mime = fields["mime"] as? String ?? "application/octet-stream"
        let text = fields["text"] as? String
        let kind: Kind = mime.hasPrefix("image/") ? .image : text != nil ? .text : .unsupported
        let attachment = ChatAttachment(id: id, name: name, kind: kind, mime: mime, text: text, size: fields["size"] as? Int ?? 0)
        return (try? attachment.validate(requireContent: false)) != nil ? attachment : nil
    }
}
