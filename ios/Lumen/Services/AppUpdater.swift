import Foundation
import Observation
import UIKit
import CryptoKit
import ObjectiveC
import ZIPFoundation
import LumenCore

extension UpdateInstaller {
    /// This copy of Lumen: inside LiveContainer, or signed by AltStore or SideStore (each leaves a URL scheme of
    /// its own in Lumen's Info.plist).
    static var current: UpdateInstaller {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        return detect(insideLiveContainer: LiveContainer.available, urlSchemes: schemes)
    }
}

/// LiveContainer's helper class, present in every app it runs (LiveContainer/LCSharedUtils.m).
enum LiveContainer {
    private static var launchSelector: Selector { NSSelectorFromString("launchToGuestAppWithURL:") }

    private static func launchMethod() -> (utils: AnyClass, method: Method)? {
        guard let utils = NSClassFromString("LCSharedUtils"),
              let method = class_getClassMethod(utils, launchSelector) else { return nil }
        return (utils, method)
    }

    static var available: Bool { launchMethod() != nil }

    /// Ends Lumen and opens LiveContainer's app list, the way its own app switching does. Opening Lumen from the
    /// list then prepares and signs the new version. False when LiveContainer could not be asked.
    static func openAppList() -> Bool {
        guard let found = launchMethod(), let list = URL(string: "livecontainer://livecontainer-launch?bundle-name=ui") else { return false }
        typealias Launch = @convention(c) (AnyObject, Selector, NSURL) -> Bool
        let launch = unsafeBitCast(method_getImplementation(found.method), to: Launch.self)
        return launch(found.utils as AnyObject, launchSelector, list as NSURL)
    }
}

/// Looks for newer versions of Lumen in its own SideStore source, and installs them.
///
/// Inside LiveContainer the update needs no IPA and no trip to the Files app: Lumen downloads the new version,
/// checks it against the checksum the feed publishes, puts it in place of its own app folder (keeping
/// LiveContainer's record of Lumen, so its data stays), and hands over to LiveContainer's list to sign it.
@MainActor @Observable final class AppUpdater {
    enum CheckState: Equatable { case idle, checking, upToDate, available(AppUpdate), failed(String) }
    enum InstallState: Equatable { case idle, downloading(Double), installing, installed, failed(String) }

    static let lastCheckKey = "lumen.update.lastCheck"
    static let dismissedKey = "lumen.update.dismissed"
    static let feedKey = "lumen.update.feed"

    private(set) var check: CheckState = .idle
    private(set) var install: InstallState = .idle
    /// What to tell the person after the update is in place, when LiveContainer could not be opened for them.
    private(set) var note: String?
    /// A newer version shown by itself, once per version. Closing it, however it's closed, remembers that version;
    /// it then waits in Settings.
    var offer: AppUpdate? {
        didSet { if let shown = oldValue, offer == nil { defaults.set(shown.id, forKey: Self.dismissedKey) } }
    }
    /// Whether this copy of Lumen looks for updates at all. Simulator tests turn it on only where they test it.
    let enabled: Bool
    let host: UpdateInstaller
    let current: AppVersion
    private let feedURL: URL
    private let allowLocalTestServer: Bool
    private let appFolder: URL
    private let defaults: UserDefaults
    private let workFolder: URL
    /// Whether a newer version is shown by itself at all (simulator tests choose; on a phone it always is).
    @ObservationIgnored private var offersBySelf = true
    @ObservationIgnored private var afterInstall: (@MainActor (AppUpdater) -> Void)?
    @ObservationIgnored private var handOff: (@MainActor (AppUpdater) -> Void)?

    init(enabled: Bool = true, host: UpdateInstaller = .current, feedURL: URL = UpdateFeed.url, allowLocalTestServer: Bool = false,
         appFolder: URL = Bundle.main.bundleURL, defaults: UserDefaults = .standard,
         workFolder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("LumenUpdate", isDirectory: true)) {
        self.enabled = enabled
        self.host = host
        self.feedURL = feedURL
        self.allowLocalTestServer = allowLocalTestServer
        self.appFolder = appFolder
        self.defaults = defaults
        self.workFolder = workFolder
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        current = AppVersion(version) ?? AppVersion("0")!
    }

    var isBusy: Bool {
        switch install { case .downloading, .installing: true; default: false }
    }

    /// At launch: clears what an earlier update left behind (its download and the previous app folder), then looks
    /// for an update if it's time.
    func start() async {
        guard enabled else { return }
        if !isBusy { try? FileManager.default.removeItem(at: workFolder) }
        await checkIfDue(offering: true)
    }

    /// Looks for an update at most every few hours; in between, the last answer is used again.
    func checkIfDue(offering: Bool) async {
        guard enabled, check != .checking, !isBusy else { return }
        if UpdateSchedule.isDue(lastCheck: defaults.object(forKey: Self.lastCheckKey) as? Date, now: .now) {
            await checkNow(offering: offering)
        } else if check == .idle, let data = defaults.data(forKey: Self.feedKey) {
            evaluate(data, offering: offering)
        }
    }

    func checkNow(offering: Bool = false) async {
        guard enabled, check != .checking else { return }
        check = .checking
        do {
            var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            _ = try UpdateFeed.releases(from: data, allowLocalTestServer: allowLocalTestServer)
            defaults.set(Date.now, forKey: Self.lastCheckKey)
            defaults.set(data, forKey: Self.feedKey)
            evaluate(data, offering: offering)
        } catch {
            check = .failed("Lumen couldn't check for updates. Check your connection, then try again.")
        }
    }

    private func evaluate(_ data: Data, offering: Bool) {
        guard let releases = try? UpdateFeed.releases(from: data, allowLocalTestServer: allowLocalTestServer) else {
            check = .idle
            return
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let system = AppVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") ?? current
        guard let update = UpdateFeed.update(in: releases, current: current, system: system) else {
            check = .upToDate
            return
        }
        check = .available(update)
        if offering, offersBySelf, offer == nil, UpdateSchedule.shouldOffer(update, dismissed: defaults.string(forKey: Self.dismissedKey)) {
            offer = update
        }
    }

    /// Starts the update the way this copy of Lumen can take it.
    func update(to update: AppUpdate) {
        switch host {
        case .altStore, .sideStore, .unknown:
            openInStore(update.latest)
        case .liveContainer:
            guard !isBusy, install != .installed else { return }
            note = nil
            install = .downloading(0)
            Task { await installInPlace(update.latest) }
        }
    }

    /// After the new version is in place: LiveContainer's list signs it as Lumen opens from there.
    func finishInLiveContainer() {
        if let handOff {
            handOff(self)
        } else if !LiveContainer.openAppList() {
            note = "Close Lumen, open LiveContainer, then open Lumen from its list to finish."
        }
    }

    /// AltStore and SideStore download the IPA and install it over Lumen themselves; anywhere else the IPA opens
    /// in Safari to be installed the way Lumen was.
    private func openInStore(_ release: UpdateRelease) {
        let link = host.installLink(for: release.downloadURL) ?? release.downloadURL
        let store = host.storeName
        Task {
            if await UIApplication.shared.open(link) { return }
            install = .failed(store.map { "\($0) didn't open. Update Lumen from \($0)'s My Apps tab." }
                              ?? "The download didn't open. Try again.")
        }
    }

    private func installInPlace(_ release: UpdateRelease) async {
        let work = workFolder, folder = appFolder
        do {
            guard release.sha256 != nil else { throw AppUpdateError.noChecksum }
            try? FileManager.default.removeItem(at: work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let file = try await UpdateDownload.fetch(release.downloadURL, to: work.appendingPathComponent("Lumen.ipa")) { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.install else { return }
                    self.install = .downloading(fraction)
                }
            }
            install = .installing
            try await Task.detached(priority: .userInitiated) {
                try AppUpdater.replace(folder, with: file, release: release, work: work)
            }.value
            install = .installed
            afterInstall?(self)
        } catch {
            install = .failed(Self.message(for: error))
        }
    }

    /// Checks the download, unpacks it and puts its app in place of `folder`. Off the main thread: an IPA is megabytes.
    nonisolated private static func replace(_ folder: URL, with file: URL, release: UpdateRelease, work: URL) throws {
        let (size, digest) = try measure(file)
        try UpdateDownloadCheck.verify(size: size, sha256: digest, for: release)
        let files = FileManager.default
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try? files.removeItem(at: unpacked)
        try files.createDirectory(at: unpacked, withIntermediateDirectories: true)
        do { try files.unzipItem(at: file, to: unpacked) } catch { throw AppUpdateError.notAnApp }
        try? files.removeItem(at: file)
        let newApp = try BundleReplacement.appBundle(inUnpackedIPA: unpacked)
        try BundleReplacement.prepare(newBundle: newApp, current: folder, expectedVersion: release.version)
        let backup = work.appendingPathComponent("previous", isDirectory: true).appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        try BundleReplacement.swap(current: folder, new: newApp, backup: backup)
    }

    nonisolated private static func measure(_ file: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    nonisolated private static func message(for error: any Error) -> String {
        if let error = error as? AppUpdateError, let description = error.errorDescription { return description }
        return "The download didn't finish. Check your connection, then try again."
    }
}

/// One download with progress, delivered through URLSession's delegate.
private final class UpdateDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    // Touched only on the session's serial delegate queue.
    private var continuation: CheckedContinuation<URL, any Error>?
    private let destination: URL
    private let progress: @Sendable (Double) -> Void

    private init(destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func fetch(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let delegate = UpdateDownload(destination: destination, progress: progress)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        return try await withCheckedThrowingContinuation { continuation in
            queue.addOperation {
                delegate.continuation = continuation
                session.downloadTask(with: request).resume()
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        // After a finished download this comes too, with no error; the answer was already given.
        finish(.failure(error ?? URLError(.unknown)))
    }

    private func finish(_ result: Result<URL, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

#if DEBUG && targetEnvironment(simulator)
extension AppUpdater {
    /// Simulator tests: the local fixture's feed and IPA, installed in place over a stand-in LiveContainer app
    /// folder, so the whole path (download, checksum, unpacking, LiveContainer's record, the swap) runs for real.
    /// Off unless a test asks for it, so no other test meets an update.
    static func integration() -> AppUpdater {
        guard ProcessInfo.processInfo.arguments.contains("--lumen-update-test") else { return AppUpdater(enabled: false) }
        let root = DebugIntegration.directory().appendingPathComponent("UpdateQA", isDirectory: true)
        let folder = root.appendingPathComponent("Applications/io.github.seifonyx.lumen.app", isDirectory: true)
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let files = FileManager.default
        try? files.removeItem(at: root)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ plist: [String: Any], _ name: String) {
            try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
                .write(to: folder.appendingPathComponent(name))
        }
        write(["CFBundleIdentifier": UpdateFeed.bundleIdentifier, "CFBundleShortVersionString": current, "CFBundleExecutable": "Lumen"], "Info.plist")
        write(["LCPatchRevision": 7, "LCDataUUID": "QA-CONTAINER"], BundleReplacement.liveContainerRecord)
        try? Data("previous executable".utf8).write(to: folder.appendingPathComponent("Lumen"))

        let updater = AppUpdater(host: .liveContainer, feedURL: DebugIntegration.updateFeedURL, allowLocalTestServer: true,
                                 appFolder: folder, defaults: UserDefaults(suiteName: "lumen.integration")!,
                                 workFolder: root.appendingPathComponent("Work", isDirectory: true))
        updater.offersBySelf = ProcessInfo.processInfo.arguments.contains("--lumen-update-offer")
        updater.afterInstall = { updater in
            // The stand-in folder now holds the fixture's version, with LiveContainer's record carried over and its
            // prepared marker gone; anything else fails the install the test is waiting for.
            func read(_ name: String) -> [String: Any]? {
                (try? Data(contentsOf: folder.appendingPathComponent(name)))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            }
            let record = read(BundleReplacement.liveContainerRecord)
            let version = read("Info.plist")?["CFBundleShortVersionString"] as? String
            let ok = record?["LCDataUUID"] as? String == "QA-CONTAINER" && record?[BundleReplacement.patchMarker] == nil && version == "99.0.0"
            DebugIntegration.record("update-installed", fields: ["ok": String(ok), "version": version ?? "none"])
            if !ok { updater.install = .failed("QA: the new app folder is not what was expected.") }
        }
        updater.handOff = { updater in
            DebugIntegration.record("update-handoff", fields: [:])
            updater.note = "Handed to LiveContainer."
        }
        return updater
    }
}
#endif
