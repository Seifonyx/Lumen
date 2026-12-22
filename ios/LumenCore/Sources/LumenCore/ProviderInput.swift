import Foundation

/// Provider wire formats are kept separate from transport so attachments can be verified without network calls.
public enum ProviderInput {
    public static func body(messages: [ChatMessage], model: AIModel, tools: ReplyTools = .none) throws -> [String: Any] {
        guard let provider = model.provider else { throw ProviderRequestError.unsupportedProvider(model.providerId) }
        for message in messages {
            for file in message.attachments ?? [] {
                try file.validate()
                if file.kind == .image && !model.supportsImages { throw AttachmentError.modelCannotReadImages }
            }
        }
        let system = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n")
        let conversation = messages.filter { $0.role != .system }
        func text(_ message: ChatMessage) -> String {
            ([message.content] + (message.attachments ?? []).filter { $0.kind == .text }.map {
                "\n\nAttached file: \($0.name)\n\($0.text ?? "")\nEnd of attached file."
            }).joined()
        }
        func images(_ message: ChatMessage) -> [ChatAttachment] { (message.attachments ?? []).filter { $0.kind == .image } }
        switch provider.wire {
        case .gemini:
            let lastUser = conversation.lastIndex { $0.role == .user }
            let gemini = model.isGemini
            var body: [String: Any] = ["contents": conversation.enumerated().map { index, message -> [String: Any] in
                var parts: [[String: Any]] = []
                // A linked YouTube video, watched with the message it came in.
                if gemini, index == lastUser, let video = tools.video { parts.append(["fileData": ["fileUri": video.absoluteString]]) }
                parts.append(["text": text(message)])
                parts += images(message).map { ["inlineData": ["mimeType": $0.mime, "data": $0.data!.base64EncodedString()]] }
                return ["role": message.role == .assistant ? "model" : "user", "parts": parts]
            }]
            if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }
            if gemini && tools.search { body["tools"] = [["google_search": [String: Any]()]] }
            // Thinking models send a summary of their reasoning, shown while they think.
            if model.thinks { body["generationConfig"] = ["thinkingConfig": ["includeThoughts": true]] }
            return body
        case .anthropic:
            let older = model.id.range(of: #"claude-3-(?!7)"#, options: .regularExpression) != nil
            var body: [String: Any] = ["model": model.id, "stream": true, "max_tokens": older ? 4096 : 16000,
                                      "messages": conversation.map { message -> [String: Any] in
                let photos = images(message)
                if photos.isEmpty { return ["role": message.role.rawValue, "content": text(message)] }
                var content: [[String: Any]] = [["type": "text", "text": text(message).isEmpty ? "Review the attached image." : text(message)]]
                content += photos.map { ["type": "image", "source": ["type": "base64", "media_type": $0.mime, "data": $0.data!.base64EncodedString()]] }
                return ["role": message.role.rawValue, "content": content]
            }]
            if !system.isEmpty { body["system"] = system }
            return body
        case .openAI:
            return ["model": model.requestID, "stream": model.streaming != false, "messages": messages.map { message -> [String: Any] in
                let photos = images(message)
                if photos.isEmpty { return ["role": message.role.rawValue, "content": text(message)] }
                var content: [[String: Any]] = [["type": "text", "text": text(message).isEmpty ? "Review the attached image." : text(message)]]
                content += photos.map { ["type": "image_url", "image_url": ["url": "data:\($0.mime);base64,\($0.data!.base64EncodedString())"]] }
                return ["role": message.role.rawValue, "content": content]
            }]
        }
    }
}
