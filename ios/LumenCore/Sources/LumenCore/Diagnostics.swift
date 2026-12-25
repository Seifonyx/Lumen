import Foundation

/// Lumen's own record of what happened on this iPhone: launches, screens, replies and their models, failures,
/// network status codes, sync, hangs and stutters, crashes. It exists so problems can be found after the fact.
///
/// - Stays on the device: `Application Support/Lumen/Logs`, one JSON object per line, one file per day,
///   7 days and at most 8 MB. Nothing is uploaded; it can be read over USB or shared from Settings › About.
/// - Never holds what you wrote or received, file contents, names or keys: only event names, numbers, model and
///   provider IDs, error kinds and short hashes of chat IDs. Strings are cut short and anything shaped like a
///   key, token, URL query or e-mail address is replaced before it is written.
public final class Diagnostics: @unchecked Sendable {
    public enum Area: String, Sendable {
        case app, ui, hang, frame, reply, net, catalog, sync, auth, store, update, voice, error
    }
    public enum Level: String, Sendable { case debug = "d", info = "i", warning = "w", error = "e" }

    public static let shared = Diagnostics()

    /// Short ID of this launch, to tell sessions apart in the log.
    public let session: String
    public let maxBytes: Int
    public let keepDays: Int
    private let queue = DispatchQueue(label: "lumen.diagnostics", qos: .utility)
    private let lock = NSLock()
    private var pending: [String] = []
    private var recent: [String] = []
    private var directory: URL?
    private var flushQueued = false
    private var enabled = true
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    public init(directory: URL? = nil, maxBytes: Int = 8_000_000, keepDays: Int = 7) {
        session = String(UUID().uuidString.prefix(8)).lowercased()
        self.maxBytes = maxBytes
        self.keepDays = keepDays
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Lumen/Logs", isDirectory: true)
    }

    /// Where the log goes; until this is called, events are kept in memory only.
    public func start(directory: URL = Diagnostics.defaultDirectory) {
        lock.withLock { self.directory = directory }
        queue.async { [self] in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            prune(directory)
        }
    }

    /// Turns writing off (for tests that must not touch the disk).
    public func disable() { lock.withLock { enabled = false; pending = [] } }

    public static func log(_ area: Area, _ event: String, _ fields: [String: Any] = [:], level: Level = .info) {
        shared.log(area, event, fields, level: level)
    }

    public func log(_ area: Area, _ event: String, _ fields: [String: Any] = [:], level: Level = .info) {
        var object: [String: Any] = [:]
        for (key, value) in fields where !["t", "s", "a", "e", "l"].contains(key) {
            if let clean = Self.clean(value) { object[key] = clean }
        }
        object["t"] = lock.withLock { formatter.string(from: Date()) }
        object["s"] = session
        object["a"] = area.rawValue
        object["e"] = event
        object["l"] = level.rawValue
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        let urgent = level == .error
        let schedule: Bool = lock.withLock {
            recent.append(area.rawValue + "." + event)
            if recent.count > 40 { recent.removeFirst(recent.count - 40) }
            guard enabled else { return false }
            pending.append(line)
            if pending.count > 2_000 { pending.removeFirst(pending.count - 2_000) }
            if flushQueued && !urgent { return false }
            flushQueued = true
            return true
        }
        guard schedule else { return }
        if urgent { queue.async { [self] in write() } } else { queue.asyncAfter(deadline: .now() + 2) { [self] in write() } }
    }

    /// The last events by name only (no fields), newest last: what was going on before a hang or crash.
    public var breadcrumbs: [String] { lock.withLock { recent } }

    /// Writes everything still waiting, before returning.
    public func flush() { queue.sync { write() } }

    /// The log files, oldest first.
    public func files() -> [URL] {
        guard let directory = lock.withLock({ self.directory }) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("lumen-") && $0.hasSuffix(".jsonl") }.sorted().map { directory.appendingPathComponent($0) }
    }

    public var totalBytes: Int {
        files().reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) }
    }

    /// One file with every day's log, for sharing.
    public func export() -> URL? {
        flush()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("Lumen-diagnostics-\(session).jsonl")
        var data = Data()
        for file in files() { if let part = try? Data(contentsOf: file) { data.append(part) } }
        guard (try? data.write(to: out, options: .atomic)) != nil else { return nil }
        return out
    }

    /// Deletes every log file.
    public func clear() {
        queue.sync {
            lock.withLock { pending = [] }
            for file in files() { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: - Writing (on `queue`)

    private func write() {
        let (lines, directory): ([String], URL?) = lock.withLock {
            flushQueued = false
            guard let directory = self.directory else { return ([], nil) }
            let lines = pending
            pending = []
            return (lines, directory)
        }
        guard let directory, !lines.isEmpty else { return }
        let day = lock.withLock { dayFormatter.string(from: Date()) }
        let file = directory.appendingPathComponent("lumen-\(day).jsonl")
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil)
            prune(directory)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    private func prune(_ directory: URL) {
        let manager = FileManager.default
        let names = ((try? manager.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix("lumen-") && $0.hasSuffix(".jsonl") }.sorted()
        let oldest = lock.withLock { dayFormatter.string(from: Date().addingTimeInterval(-Double(keepDays) * 86_400)) }
        var files = names.map { directory.appendingPathComponent($0) }
        for file in files where file.lastPathComponent < "lumen-\(oldest).jsonl" { try? manager.removeItem(at: file) }
        files = files.filter { manager.fileExists(atPath: $0.path) }
        var sizes = files.map { (try? manager.attributesOfItem(atPath: $0.path)[.size] as? Int) ?? 0 }
        while sizes.reduce(0, +) > maxBytes, files.count > 1 {
            try? manager.removeItem(at: files.removeFirst())
            sizes.removeFirst()
        }
    }

    // MARK: - Keeping private things out

    /// A short, stable stand-in for an ID (a chat, a message), so events about the same thing can be matched up.
    public static func hash(_ id: String) -> String {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        return String(String(value, radix: 16).suffix(8))
    }

    static let secretPattern = try! NSRegularExpression(
        pattern: #"(?i)(bearer\s+\S+|\b(?:sk|gsk|csk|xai|pplx|hf|nvapi|r8)[-_][A-Za-z0-9_\-]{8,}|AIza[A-Za-z0-9_\-]{10,}|\b[A-Za-z0-9]{28,}\b|[A-Za-z0-9_\-+=]{48,}|[^\s@"]+@[^\s@"]+\.[a-z]{2,}|\?[^\s"]*)"#)

    /// Numbers and flags as they are; text cut to 160 characters with anything secret-shaped replaced.
    static func clean(_ value: Any) -> Any? {
        switch value {
        case let value as Bool: return value
        case let value as Int: return value
        case let value as Double: return value.isFinite ? (value * 1000).rounded() / 1000 : nil
        case let value as Duration:
            let parts = value.components
            return ((Double(parts.seconds) + Double(parts.attoseconds) / 1e18) * 1000).rounded()
        case let value as String: return scrub(value)
        case let value as [String]: return value.prefix(12).map(scrub)
        case Optional<Any>.none: return nil
        default: return scrub(String(describing: value))
        }
    }

    static func scrub(_ text: String) -> String {
        let short = text.count > 400 ? String(text.prefix(400)) : text
        let range = NSRange(short.startIndex..., in: short)
        let safe = secretPattern.stringByReplacingMatches(in: short, range: range, withTemplate: "[redacted]")
        return safe.count > 160 ? String(safe.prefix(160)) + "…" : safe
    }
}

public extension Diagnostics {
    /// What kind of error this is, without its text (which may quote a server or a file).
    static func kind(_ error: Error) -> String {
        if let error = error as? ProviderRequestError {
            switch error {
            case .http(let code, _): return "http\(code)"
            case .noAnswer: return "noAnswer"
            case .stalled: return "stalled"
            case .offline: return "offline"
            case .limited(_, let limit): return limit.daily ? "dailyLimit" : "limit"
            case .noModelList: return "noModelList"
            case .missingSetup: return "missingSetup"
            case .emptyResponse: return "empty"
            case .invalidResponse: return "invalidResponse"
            case .responseTooLarge: return "tooLarge"
            case .unsupportedProvider: return "unsupported"
            }
        }
        if error is CancellationError { return "cancelled" }
        let ns = error as NSError
        return ns.domain.replacingOccurrences(of: "NSURLErrorDomain", with: "url") + String(ns.code)
    }
}
