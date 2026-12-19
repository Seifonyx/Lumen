import Foundation
import UniformTypeIdentifiers
import LumenCore

/// Pictures from FLUX.1 schnell, with a provider you already connected, as on the web: Cloudflare Workers AI first
/// (its free daily allowance is larger), else Hugging Face. Only the description is sent.
enum ImageMaker {
    enum Failure: Error, LocalizedError {
        case refused(String), limit(String), failed(String, Int), empty(String)
        var errorDescription: String? {
            switch self {
            case .refused(let p): "\(p) didn't accept the key for making pictures. Check it in Providers."
            case .limit(let p): "\(p)'s free picture allowance is used up for now. Try again later."
            case .failed(let p, let code): "\(p) couldn't make the picture (\(code))."
            case .empty(let p): "\(p) returned no picture."
            }
        }
    }

    /// How to make a picture with what's connected, or nil when neither provider is.
    @MainActor static func maker(_ connections: ProviderConnections) -> (@Sendable (String) async throws -> ChatAttachment)? {
        let account = connections.savedAccountID(provider: .cloudflare)
        if connections.connected.contains(AIProviderID.cloudflare.rawValue), !connections.savedKey(provider: .cloudflare).isEmpty,
           account.range(of: #"^[a-f0-9]{32}$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            let key = connections.savedKey(provider: .cloudflare)
            return { prompt in try await cloudflare(prompt, account: account, key: key) }
        }
        if connections.connected.contains(AIProviderID.huggingface.rawValue), !connections.savedKey(provider: .huggingface).isEmpty {
            let key = connections.savedKey(provider: .huggingface)
            return { prompt in try await huggingFace(prompt, key: key) }
        }
        return nil
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config)
    }()

    private static func cloudflare(_ prompt: String, account: String, key: String) async throws -> ChatAttachment {
        var request = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/accounts/\(account)/ai/run/@cf/black-forest-labs/flux-1-schnell")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["prompt": String(prompt.prefix(2000)), "steps": 4])
        let (data, response) = try await session.data(for: request)
        try check(response, "Cloudflare")
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let base64 = ((json?["result"] as? [String: Any])?["image"] as? String) ?? (json?["image"] as? String),
              let bytes = Data(base64Encoded: base64) else { throw Failure.empty("Cloudflare") }
        return try attachment(bytes)
    }

    private static func huggingFace(_ prompt: String, key: String) async throws -> ChatAttachment {
        var request = URLRequest(url: URL(string: "https://router.huggingface.co/hf-inference/models/black-forest-labs/FLUX.1-schnell")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("image/jpeg", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["inputs": String(prompt.prefix(2000))])
        let (data, response) = try await session.data(for: request)
        try check(response, "Hugging Face")
        guard (response.mimeType ?? "").hasPrefix("image/") else { throw Failure.empty("Hugging Face") }
        return try attachment(data)
    }

    private static func check(_ response: URLResponse, _ provider: String) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200...299: return
        case 401, 403: throw Failure.refused(provider)
        case 429: throw Failure.limit(provider)
        default: throw Failure.failed(provider, code)
        }
    }

    private static func attachment(_ data: Data) throws -> ChatAttachment {
        try AttachmentImporter.fromData(data, name: "Lumen image", type: .jpeg)
    }
}
