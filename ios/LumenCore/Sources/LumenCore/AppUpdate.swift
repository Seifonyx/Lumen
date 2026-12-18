import Foundation

/// A version such as "0.6.3", compared number by number; a missing number counts as zero, so "0.7" equals "0.7.0".
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let description: String
    private let parts: [Int]

    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !trimmed.isEmpty, pieces.count <= 4 else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.allSatisfy(\.isASCII), let number = Int(piece), number >= 0 else { return nil }
            parts.append(number)
        }
        self.description = trimmed
        self.parts = parts
    }

    private var normalized: [Int] {
        var trimmed = parts
        while trimmed.count > 1, trimmed.last == 0 { trimmed.removeLast() }
        return trimmed
    }
    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { lhs.normalized == rhs.normalized }
    public func hash(into hasher: inout Hasher) { hasher.combine(normalized) }
    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}

/// One published version of Lumen, as its SideStore source lists it.
public struct UpdateRelease: Equatable, Sendable {
    public let version: AppVersion
    /// The day it was published, as the feed writes it ("2026-11-14"); empty when the feed has none.
    public let date: String
    public let downloadURL: URL
    public let size: Int64
    /// The IPA's SHA-256 in lowercase hex. Releases from before 0.6.3 have none, and are never installed in place.
    public let sha256: String?
    public let minimumOS: AppVersion?
    public let summary: String

    public init(version: AppVersion, date: String, downloadURL: URL, size: Int64, sha256: String?, minimumOS: AppVersion?, summary: String) {
        self.version = version
        self.date = date
        self.downloadURL = downloadURL
        self.size = size
        self.sha256 = sha256
        self.minimumOS = minimumOS
        self.summary = summary
    }
}

/// What a newer version brings: the newest one, and every version since the one in use, newest first.
public struct AppUpdate: Equatable, Identifiable, Sendable {
    public let latest: UpdateRelease
    public let newer: [UpdateRelease]
    public var id: String { latest.version.description }
}

/// Reads Lumen's SideStore source (the same feed SideStore and LiveContainer install from) and finds what is newer.
public enum UpdateFeed {
    public static let bundleIdentifier = "io.github.seifonyx.lumen"
    public static let url = URL(string: "https://raw.githubusercontent.com/Seifonyx/Lumen/main/ios/sidestore-source.json")!

    private struct Source: Decodable { let apps: [App]? }
    private struct App: Decodable { let bundleIdentifier: String?; let versions: [Version]? }
    private struct Version: Decodable {
        let version: String?
        let date: String?
        let downloadURL: String?
        let size: Int64?
        let sha256: String?
        let minOSVersion: String?
        let localizedDescription: String?
    }

    /// Lumen's releases in the feed, newest first. An entry that can't be read, or whose download isn't https, is
    /// left out rather than failing the whole check. `allowLocalTestServer` admits the simulator's local fixture.
    public static func releases(from data: Data, allowLocalTestServer: Bool = false) throws -> [UpdateRelease] {
        let source = try JSONDecoder().decode(Source.self, from: data)
        let app = source.apps?.first { $0.bundleIdentifier == bundleIdentifier }
        let releases: [UpdateRelease] = (app?.versions ?? []).compactMap { entry in
            guard let version = entry.version.flatMap(AppVersion.init),
                  let link = entry.downloadURL.flatMap(URL.init(string:)),
                  isAllowedDownload(link, allowLocalTestServer: allowLocalTestServer) else { return nil }
            let digest = entry.sha256?.lowercased()
            return UpdateRelease(
                version: version, date: entry.date ?? "", downloadURL: link, size: max(entry.size ?? 0, 0),
                sha256: digest.flatMap { isSHA256($0) ? $0 : nil },
                minimumOS: entry.minOSVersion.flatMap(AppVersion.init),
                summary: entry.localizedDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
        return releases.sorted { $0.version > $1.version }
    }

    /// The update for a phone running `system` with `current` installed, or nil when nothing newer runs on it.
    public static func update(in releases: [UpdateRelease], current: AppVersion, system: AppVersion) -> AppUpdate? {
        let newer = releases
            .filter { $0.version > current && ($0.minimumOS.map { $0 <= system } ?? true) }
            .sorted { $0.version > $1.version }
        guard let latest = newer.first else { return nil }
        return AppUpdate(latest: latest, newer: newer)
    }

    static func isAllowedDownload(_ url: URL, allowLocalTestServer: Bool) -> Bool {
        if url.scheme?.lowercased() == "https", url.host?.isEmpty == false { return true }
        return allowLocalTestServer && url.scheme?.lowercased() == "http" && url.host == "127.0.0.1"
    }

    static func isSHA256(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) }
    }
}

/// Who installed this copy of Lumen, which decides how an update is installed.
public enum UpdateInstaller: Equatable, Sendable {
    /// Inside LiveContainer, which lets an app replace its own files.
    case liveContainer
    case altStore
    case sideStore
    /// Anything else (a computer, another installer): the IPA is downloaded and installed by hand.
    case unknown

    /// AltStore and SideStore each add a URL scheme of their own to every app they sign, "altstore-<bundle ID>" and
    /// "sidestore-<bundle ID>" (ResignAppOperation in each), appended after the app's own. The last one is the
    /// store that signed it most recently, in case the app moved from one store to the other.
    public static func detect(insideLiveContainer: Bool, urlSchemes: [String]) -> UpdateInstaller {
        if insideLiveContainer { return .liveContainer }
        for scheme in urlSchemes.reversed().map({ $0.lowercased() }) {
            if scheme.hasPrefix("altstore-") { return .altStore }
            if scheme.hasPrefix("sidestore-") { return .sideStore }
        }
        return .unknown
    }

    public var storeName: String? {
        switch self {
        case .altStore: "AltStore"
        case .sideStore: "SideStore"
        case .liveContainer, .unknown: nil
        }
    }

    /// The store's own link that downloads an IPA and installs it over the app ("install" in AltStore's
    /// SceneDelegate and SideStore's URLHandler); nil where there is no store to hand it to.
    public func installLink(for download: URL) -> URL? {
        let scheme: String
        switch self {
        case .altStore: scheme = "altstore"
        case .sideStore: scheme = "sidestore"
        case .liveContainer, .unknown: return nil
        }
        var link = URLComponents()
        link.scheme = scheme
        link.host = "install"
        link.queryItems = [URLQueryItem(name: "url", value: download.absoluteString)]
        return link.url
    }
}

/// When Lumen looks for an update by itself, and when it offers one without being asked.
public enum UpdateSchedule {
    /// At most this often, so opening Lumen many times a day doesn't ask GitHub every time.
    public static let interval: TimeInterval = 6 * 60 * 60

    public static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        // A clock moved backwards counts as due, so a wrong date can't stop checks for good.
        return now.timeIntervalSince(lastCheck) >= interval || now < lastCheck
    }

    /// Each version is offered once on its own; after "Not Now" it waits in Settings until a newer one comes.
    public static func shouldOffer(_ update: AppUpdate, dismissed: String?) -> Bool {
        guard let dismissed, let skipped = AppVersion(dismissed) else { return true }
        return update.latest.version > skipped
    }
}

public enum AppUpdateError: Error, Equatable, LocalizedError, Sendable {
    case noChecksum
    case downloadMismatch
    case notAnApp
    case notLumen
    case wrongVersion(found: String, expected: String)
    case missingExecutable
    case fileOperation(String)

    public var errorDescription: String? {
        switch self {
        case .noChecksum: "This version can't be installed from inside Lumen. Update it from LiveContainer's Sources tab instead."
        case .downloadMismatch: "The download didn't match the published version, so nothing was changed. Try again."
        case .notAnApp: "The download isn't a Lumen app, so nothing was changed."
        case .notLumen: "The download is a different app, so nothing was changed."
        case .wrongVersion(let found, let expected): "The download is version \(found), not \(expected), so nothing was changed."
        case .missingExecutable: "The download is incomplete, so nothing was changed."
        case .fileOperation(let reason): "Lumen couldn't put the new version in place, and kept the one you have. (\(reason))"
        }
    }
}

/// Checks a finished download against the version the feed published, before anything is replaced.
public enum UpdateDownloadCheck {
    public static func verify(size: Int64, sha256: String, for release: UpdateRelease) throws {
        guard let expected = release.sha256 else { throw AppUpdateError.noChecksum }
        guard sha256.lowercased() == expected, release.size <= 0 || size == release.size else {
            throw AppUpdateError.downloadMismatch
        }
    }
}

/// Puts a new Lumen.app in place of the one running inside LiveContainer.
///
/// LiveContainer keeps its record of each app (its data container, its settings) in `LCAppInfo.plist` inside the
/// app's folder, with `LCPatchRevision` noting that it has already prepared and signed the executable. The new app
/// gets that record without the marker: opening Lumen from LiveContainer's list then prepares and signs the new
/// version (LCAppInfo.m, patchExecAndSignIfNeed), and Lumen opens with the same data as before.
public enum BundleReplacement {
    public static let liveContainerRecord = "LCAppInfo.plist"
    public static let patchMarker = "LCPatchRevision"
    public static let useHostBundleID = "doUseLCBundleId"

    /// The app inside an unpacked IPA: its one `Payload/*.app` folder.
    public static func appBundle(inUnpackedIPA root: URL, fileManager: FileManager = .default) throws -> URL {
        let payload = root.appendingPathComponent("Payload", isDirectory: true)
        let apps = ((try? fileManager.contentsOfDirectory(atPath: payload.path)) ?? []).filter { $0.hasSuffix(".app") }
        guard apps.count == 1 else { throw AppUpdateError.notAnApp }
        return payload.appendingPathComponent(apps[0], isDirectory: true)
    }

    /// Checks the new app is Lumen at the expected version with its executable, then gives it LiveContainer's
    /// record from the running app, minus the marker that says it was already prepared.
    public static func prepare(newBundle: URL, current: URL, expectedVersion: AppVersion, fileManager: FileManager = .default) throws {
        let info = try plist(at: newBundle.appendingPathComponent("Info.plist"))
        guard let info else { throw AppUpdateError.notAnApp }
        guard info["CFBundleIdentifier"] as? String == UpdateFeed.bundleIdentifier else { throw AppUpdateError.notLumen }
        let found = info["CFBundleShortVersionString"] as? String ?? "?"
        guard AppVersion(found) == expectedVersion else {
            throw AppUpdateError.wrongVersion(found: found, expected: expectedVersion.description)
        }
        guard let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty, !executable.contains("/"),
              fileManager.fileExists(atPath: newBundle.appendingPathComponent(executable).path) else {
            throw AppUpdateError.missingExecutable
        }
        let record = current.appendingPathComponent(liveContainerRecord)
        let target = newBundle.appendingPathComponent(liveContainerRecord)
        try? fileManager.removeItem(at: target)
        do {
            guard var carried = try plist(at: record) else { return }
            carried.removeValue(forKey: patchMarker)
            let data = try PropertyListSerialization.data(fromPropertyList: carried, format: .binary, options: 0)
            try data.write(to: target, options: .atomic)
            // LiveContainer's "use LiveContainer's bundle ID" option rewrites the app's Info.plist when it is turned
            // on (LCAppInfo.m, setDoUseLCBundleId), keeping the original ID in the record; the new app gets the same.
            if carried[useHostBundleID] as? Bool == true,
               let hostID = try plist(at: current.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String {
                var newInfo = info
                newInfo["CFBundleIdentifier"] = hostID
                try PropertyListSerialization.data(fromPropertyList: newInfo, format: .binary, options: 0)
                    .write(to: newBundle.appendingPathComponent("Info.plist"), options: .atomic)
            }
        } catch {
            throw AppUpdateError.fileOperation("LiveContainer's settings for Lumen could not be copied")
        }
    }

    /// Moves `current` to `backup` and `new` to where `current` was. If the second move fails, the first is undone,
    /// so Lumen is never left without an app folder.
    public static func swap(current: URL, new: URL, backup: URL, fileManager: FileManager = .default) throws {
        try? fileManager.removeItem(at: backup)
        try? fileManager.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try fileManager.moveItem(at: current, to: backup) } catch {
            throw AppUpdateError.fileOperation("the app folder could not be moved")
        }
        do { try fileManager.moveItem(at: new, to: current) } catch {
            try? fileManager.removeItem(at: current)
            try? fileManager.moveItem(at: backup, to: current)
            throw AppUpdateError.fileOperation("the new app folder could not be moved in")
        }
    }

    private static func plist(at url: URL) throws -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppUpdateError.notAnApp
        }
        return value
    }
}
