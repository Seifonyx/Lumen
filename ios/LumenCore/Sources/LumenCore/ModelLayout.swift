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
