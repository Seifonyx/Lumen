import Foundation

/// Why an attempt failed, and what that says about the model, its provider and the next attempt.
public enum ReplyFailure: Equatable, Sendable {
    case rateLimited, keyRefused, outOfCredit, retired, overloaded, network, timedOut, empty, rejected, cancelled
    /// Your own endpoint can't be reached: its server stopped, or its tunnel is down.
    case offline

    public static func classify(_ error: Error) -> ReplyFailure {
        if error is CancellationError { return .cancelled }
        if let error = error as? ProviderRequestError {
            switch error {
            case .http(let code, _):
                switch code {
                case 401, 403: return .keyRefused
                case 402: return .outOfCredit
                case 404, 410: return .retired
                case 408, 504: return .timedOut
                case 429: return .rateLimited
                case 500...599: return .overloaded
                default: return .rejected
                }
            case .emptyResponse: return .empty
            case .invalidResponse, .responseTooLarge: return .rejected
            case .unsupportedProvider, .missingSetup: return .keyRefused
            case .noAnswer, .stalled: return .timedOut
            case .offline: return .offline
            case .limited: return .rateLimited
            case .noModelList: return .rejected
            }
        }
        if let error = error as? URLError {
            if error.code == .cancelled { return .cancelled }
            if error.code == .timedOut { return .timedOut }
            return .network
        }
        if let error = error as? AttachmentError { _ = error; return .rejected }
        return .network
    }

    /// A refused key, an empty account or a stopped server fails every model of that provider the same way.
    public var affectsWholeProvider: Bool { self == .keyRefused || self == .outOfCredit || self == .offline }

    /// How long Auto keeps this model at the back of the line afterwards.
    var cooldown: TimeInterval {
        switch self {
        case .rateLimited: 45
        case .keyRefused, .outOfCredit: 600
        case .retired: 6 * 3600
        case .offline: 120
        case .overloaded, .network, .timedOut, .empty: 90
        case .rejected, .cancelled: 0
        }
    }

    /// Whether the failure says anything about how reliably the model answers. Limits and keys don't.
    var countsAgainstModel: Bool {
        switch self {
        case .overloaded, .timedOut, .empty, .retired: true
        default: false
        }
    }
}

/// What this iPhone has learned about each model: how fast it starts answering, how often it answers at all,
/// and which models or providers to avoid for now. Device-local; it holds no keys and no message text.
public struct ModelHealthSnapshot: Sendable, Equatable {
    public var firstToken: [String: Double] = [:]
    public var reliability: [String: Double] = [:]
    public var coolingModels: [String: Date] = [:]
    public var coolingProviders: [String: Date] = [:]
    /// Models the provider said no longer exist (or aren't offered to this key): hidden from the list for a week.
    public var unavailable: Set<String> = []
    /// When a used-up allowance comes back, by model key or provider.
    public var limits: [String: Date] = [:]
    public init() {}
    public static let empty = ModelHealthSnapshot()

    public func isCooling(_ model: AIModel, at now: Date = Date()) -> Bool {
        (coolingModels[model.key].map { $0 > now } ?? false) || (coolingProviders[model.source].map { $0 > now } ?? false)
    }
    /// When this model's used-up allowance comes back, if it has one that long.
    public func limitedUntil(_ model: AIModel, at now: Date = Date()) -> Date? {
        [limits[model.key], limits[model.source]].compactMap { $0 }.max().flatMap { $0 > now ? $0 : nil }
    }
    /// Seconds to the first word: measured here, else the provider's typical time.
    public func expectedFirstToken(_ model: AIModel) -> Double {
        firstToken[model.key] ?? model.provider?.typicalFirstToken ?? 1.5
    }
    public func measured(_ model: AIModel) -> Double? { firstToken[model.key] }
}

/// Saves the health record between launches.
public protocol ModelHealthStore: Sendable {
    func load() -> Data?
    func save(_ data: Data)
}

public struct FileModelHealthStore: ModelHealthStore {
    let url: URL
    public init(directory: URL? = nil) {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lumen", isDirectory: true)
        url = root.appendingPathComponent("ModelHealth.json")
    }
    public func load() -> Data? { try? Data(contentsOf: url) }
    public func save(_ data: Data) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

@MainActor public final class ModelHealth {
    private struct Timing: Codable { var seconds: Double; var count: Int; var at: Date }
    private struct Record: Codable { var ok: Double; var n: Double; var at: Date }
    private struct Saved: Codable { var timings: [String: Timing]; var records: [String: Record]; var unavailable: [String: Date]?; var limits: [String: Date]? }

    private var timings: [String: Timing] = [:]
    private var records: [String: Record] = [:]
    private var coolingModels: [String: Date] = [:]
    private var coolingProviders: [String: Date] = [:]
    private var unavailable: [String: Date] = [:]
    /// Kept between launches: a day's allowance is still used up after Lumen is reopened.
    private var limits: [String: Date] = [:]
    private let store: (any ModelHealthStore)?
    private static let timingLife: TimeInterval = 3 * 24 * 3600
    private static let halfLife: TimeInterval = 7 * 24 * 3600
    private static let unavailableLife: TimeInterval = 7 * 24 * 3600

    public init(store: (any ModelHealthStore)? = nil) {
        self.store = store
        if let data = store?.load(), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            timings = saved.timings
            records = saved.records
            unavailable = saved.unavailable ?? [:]
            limits = saved.limits ?? [:]
        }
    }

    public func snapshot(at now: Date = Date()) -> ModelHealthSnapshot {
        var value = ModelHealthSnapshot()
        for (key, timing) in timings where now.timeIntervalSince(timing.at) < Self.timingLife { value.firstToken[key] = timing.seconds }
        for (key, record) in records {
            let fade = pow(0.5, now.timeIntervalSince(record.at) / Self.halfLife)
            let n = record.n * fade
            // Gently pulled toward 50% until there's enough history to judge.
            if n >= 1.9 { value.reliability[key] = (record.ok * fade + 1) / (n + 2) }
        }
        value.coolingModels = coolingModels.filter { $0.value > now }
        value.coolingProviders = coolingProviders.filter { $0.value > now }
        value.limits = limits.filter { $0.value > now }
        for (key, until) in value.limits {
            if key.contains(":") && !key.hasPrefix("custom:") || key.contains("/") { value.coolingModels[key] = max(until, value.coolingModels[key] ?? until) }
            else { value.coolingProviders[key] = max(until, value.coolingProviders[key] ?? until) }
        }
        value.unavailable = Set(unavailable.filter { now.timeIntervalSince($0.value) < Self.unavailableLife }.keys)
        return value
    }

    /// Time to the first word of a short, ordinary request. Long chats and photos are slower for every model,
    /// so they aren't compared.
    public func noteFirstToken(_ model: AIModel, seconds: Double, at now: Date = Date()) {
        guard seconds.isFinite, seconds >= 0, seconds < 120 else { return }
        let old = timings[model.key].flatMap { now.timeIntervalSince($0.at) < Self.timingLife ? $0 : nil }
        timings[model.key] = Timing(seconds: old.map { $0.seconds * 0.6 + seconds * 0.4 } ?? seconds, count: (old?.count ?? 0) + 1, at: now)
        save()
    }

    public func noteSuccess(_ model: AIModel, at now: Date = Date()) {
        coolingModels[model.key] = nil
        coolingProviders[model.source] = nil
        let limited = limits.count
        limits[model.key] = nil
        limits[model.source] = nil
        if limits.count != limited { save() }
        if unavailable.removeValue(forKey: model.key) != nil { save() }
        noteOutcome(model, ok: true, at: now)
    }

    public func noteFailure(_ model: AIModel, _ failure: ReplyFailure, at now: Date = Date()) {
        if failure.cooldown > 0 {
            // Whatever is wrong with your own server is fixed as soon as you fix it there.
            let until = now.addingTimeInterval(model.isOnOwnEndpoint ? min(failure.cooldown, ReplyFailure.offline.cooldown) : failure.cooldown)
            if failure.affectsWholeProvider { coolingProviders[model.source] = until } else { coolingModels[model.key] = until }
        }
        if failure == .retired && !model.isOnOwnEndpoint {
            unavailable[model.key] = now
            if unavailable.count > 300 {
                for key in unavailable.sorted(by: { $0.value < $1.value }).prefix(unavailable.count - 300).map(\.key) { unavailable[key] = nil }
            }
            save()
        }
        if failure.countsAgainstModel { noteOutcome(model, ok: false, at: now) }
        if failure == .timedOut, let timing = timings[model.key] {
            // A model that didn't start in time is slower than its record says.
            timings[model.key] = Timing(seconds: timing.seconds * 1.5 + 1, count: timing.count, at: now)
            save()
        }
    }

    /// A limit the provider dated: the model, or all of a provider's free ones, waits until then.
    public func noteLimit(_ model: AIModel, _ limit: UsageLimit, at now: Date = Date()) {
        limits = limits.filter { $0.value > now }
        limits[limit.wholeProvider ? model.source : model.key] = limit.until
        save()
    }

    /// After a key is changed, its provider gets another chance at once.
    public func forgiveProvider(_ provider: String) {
        coolingProviders[provider] = nil
        limits = limits.filter { $0.key != provider && !$0.key.hasPrefix(provider + ":") && !$0.key.hasPrefix(provider + "/") }
        save()
    }

    private func noteOutcome(_ model: AIModel, ok: Bool, at now: Date) {
        let old = records[model.key]
        let fade = old.map { pow(0.5, now.timeIntervalSince($0.at) / Self.halfLife) } ?? 0
        records[model.key] = Record(ok: (old?.ok ?? 0) * fade + (ok ? 1 : 0), n: (old?.n ?? 0) * fade + 1, at: now)
        if records.count > 400 {
            for key in records.sorted(by: { $0.value.at < $1.value.at }).prefix(records.count - 400).map(\.key) { records[key] = nil }
        }
        save()
    }

    private func save() {
        guard let store, let data = try? JSONEncoder().encode(Saved(timings: timings, records: records, unavailable: unavailable, limits: limits)) else { return }
        store.save(data)
    }
}
