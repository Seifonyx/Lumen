import Foundation

/// A layout: models you chose, tried in order. The first answers; if it hasn't started after `moveOnAfter`
/// seconds the next one starts alongside it (whichever speaks first answers), and if it fails or hits a limit
/// the next one takes over, when `moveOnFailure` is on.
public struct ModelLayout: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// The models, in order, as "provider:model" keys (`AIModel.key`).
    public var models: [String]
    public var moveOnAfter: Int
    public var moveOnFailure: Bool

    /// The waits offered, in seconds.
    public static let waits = [2, 3, 5, 8, 12]
    /// More than this is never needed and would only delay a final failure.
    public static let maxModels = 6

    public init(id: String = UUID().uuidString, name: String, models: [String], moveOnAfter: Int = 3, moveOnFailure: Bool = true) {
        self.id = id
        self.name = name
        self.models = models
        self.moveOnAfter = moveOnAfter
        self.moveOnFailure = moveOnFailure
    }

    /// The layout's models that can be used now, in its order, keeping only those that read images when the
    /// message has one.
    public func available(in connected: [AIModel], needsImages: Bool = false) -> [AIModel] {
        models.compactMap { key in connected.first { $0.key == key } }.filter { !needsImages || $0.supportsImages }
    }

    /// Without your endpoints that were just found offline and models whose allowance is used up, so a layout
    /// doesn't ask them again on every message. When nothing else is left they're tried after all.
    public func reachable(in connected: [AIModel], needsImages: Bool = false, health: ModelHealthSnapshot, now: Date = Date()) -> [AIModel] {
        let all = available(in: connected, needsImages: needsImages)
        let up = all.filter { health.limitedUntil($0, at: now) == nil }.filter { !$0.isOnOwnEndpoint || !(health.coolingProviders[$0.source].map { $0 > now } ?? false) }
        return up.isEmpty ? all : up
    }

    /// How the reply should move along this layout.
    public var order: ReplyOrder {
        ReplyOrder(name: name, moveOnAfter: .seconds(max(1, moveOnAfter)), moveOnFailure: moveOnFailure)
    }
}

/// Layouts as they are kept on this iPhone: one JSON array.
public enum ModelLayouts {
    public static func decode(_ text: String) -> [ModelLayout] {
        guard let data = text.data(using: .utf8), !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([ModelLayout].self, from: data)) ?? []
    }

    public static func encode(_ layouts: [ModelLayout]) -> String {
        guard let data = try? JSONEncoder().encode(layouts) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Layouts in the account's settings (`settings.layouts`), shared with the web. The web's own fields, such as a
/// layout's icon and instructions, are kept as they are.
public enum SharedLayouts {
    public static func layouts(from settings: [String: Any]?) -> [ModelLayout]? {
        guard let items = settings?["layouts"] as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            guard let id = item["id"] as? String, let name = item["name"] as? String, let models = item["models"] as? [String] else { return nil }
            return ModelLayout(id: id, name: name, models: models, moveOnAfter: (item["moveOnAfter"] as? NSNumber)?.intValue ?? 3,
                               moveOnFailure: item["fallback"] as? String != "none")
        }
    }

    public static func apply(_ layouts: [ModelLayout], to settings: [String: Any]?) -> [String: Any] {
        var settings = settings ?? [:]
        let old = settings["layouts"] as? [[String: Any]] ?? []
        settings["layouts"] = layouts.map { layout -> [String: Any] in
            var item = old.first { $0["id"] as? String == layout.id }
                ?? ["id": layout.id, "icon": "layers", "description": "", "mode": "order"]
            item["name"] = layout.name
            item["models"] = layout.models
            item["moveOnAfter"] = layout.moveOnAfter
            if !layout.moveOnFailure { item["fallback"] = "none" }
            else if item["fallback"] == nil || item["fallback"] as? String == "none" { item["fallback"] = "layout" }
            return item
        }
        return settings
    }

    /// The first time both sides have layouts: the account's, then the ones only this iPhone had.
    public static func merged(_ here: [ModelLayout], into account: [ModelLayout]) -> [ModelLayout] {
        account + here.filter { layout in !account.contains { $0.id == layout.id } }
    }
}

/// How a reply moves along a layout's models (see `ModelLayout`). Without one, Auto's own rules apply.
public struct ReplyOrder: Sendable, Equatable {
    public var name: String
    public var moveOnAfter: Duration
    public var moveOnFailure: Bool

    public init(name: String, moveOnAfter: Duration, moveOnFailure: Bool) {
        self.name = name
        self.moveOnAfter = moveOnAfter
        self.moveOnFailure = moveOnFailure
    }
}
