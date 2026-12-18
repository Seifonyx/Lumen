import Foundation
import Testing
@testable import LumenCore

@Suite struct AppUpdateTests {
    private func version(_ text: String) -> AppVersion { AppVersion(text)! }

    private func feed(_ versions: [[String: Any]], bundle: String = "io.github.seifonyx.lumen") -> Data {
        try! JSONSerialization.data(withJSONObject: ["name": "Lumen Native", "apps": [
            ["name": "Other", "bundleIdentifier": "com.example.other", "versions": [["version": "99.0", "downloadURL": "https://example.com/o.ipa"]]],
            ["name": "Lumen", "bundleIdentifier": bundle, "versions": versions]
        ]])
    }

    private let digest = String(repeating: "ab", count: 32)

    @Test func versionsCompareNumberByNumber() {
        #expect(version("0.6.10") > version("0.6.9"))
        #expect(version("0.7") == version("0.7.0"))
        #expect(version("1.0") > version("0.99.99"))
        #expect(Set([version("0.7"), version("0.7.0")]).count == 1)
        #expect(version("0.6.3").description == "0.6.3")
        for invalid in ["", "v1.0", "1..2", "1.2.x", "-1.0", "1.2.3.4.5", "١.٢"] { #expect(AppVersion(invalid) == nil) }
    }

    @Test func readsLumensReleasesNewestFirstAndSkipsUnusableEntries() throws {
        let releases = try UpdateFeed.releases(from: feed([
            ["version": "0.6.2", "date": "2026-11-14", "downloadURL": "https://github.com/x/0.6.2/Lumen.ipa", "size": 7416918,
             "minOSVersion": "26.0", "localizedDescription": "Widgets."],
            ["version": "0.6.3", "date": "2026-12-18", "downloadURL": "https://github.com/x/0.6.3/Lumen.ipa", "size": 7500000,
             "sha256": digest.uppercased(), "minOSVersion": "26.0", "localizedDescription": "  Updates inside Lumen.  "],
            ["version": "0.6.4", "downloadURL": "http://github.com/insecure.ipa"],
            ["version": "not a version", "downloadURL": "https://github.com/x/bad.ipa"],
            ["version": "0.6.5"],
            ["version": "0.6.6", "downloadURL": "https://github.com/x/0.6.6/Lumen.ipa", "sha256": "short"]
        ]))
        #expect(releases.map(\.version.description) == ["0.6.6", "0.6.3", "0.6.2"])
        #expect(releases[1].sha256 == digest, "Checksums are kept in lowercase")
        #expect(releases[1].summary == "Updates inside Lumen.")
        #expect(releases[1].size == 7500000)
        #expect(releases[0].sha256 == nil, "A malformed checksum is dropped, not trusted")
        #expect(releases[2].sha256 == nil, "Older releases have no checksum")
        #expect(try UpdateFeed.releases(from: feed([], bundle: "com.example.other")).isEmpty)
        #expect(throws: (any Error).self) { try UpdateFeed.releases(from: Data("<html>".utf8)) }
    }

    @Test func onlyTheSimulatorFixtureMayUsePlainHTTP() throws {
        let local = feed([["version": "99.0", "downloadURL": "http://127.0.0.1:18081/v1/lumen-update/Lumen.ipa"]])
        #expect(try UpdateFeed.releases(from: local).isEmpty)
        #expect(try UpdateFeed.releases(from: local, allowLocalTestServer: true).count == 1)
        let elsewhere = feed([["version": "99.0", "downloadURL": "http://example.com/Lumen.ipa"]])
        #expect(try UpdateFeed.releases(from: elsewhere, allowLocalTestServer: true).isEmpty)
    }

    @Test func offersTheNewestVersionThatRunsOnThisPhoneWithEverythingSince() throws {
        let releases = try UpdateFeed.releases(from: feed([
            ["version": "0.6.1", "downloadURL": "https://h/1.ipa", "minOSVersion": "26.0"],
            ["version": "0.6.2", "downloadURL": "https://h/2.ipa", "minOSVersion": "26.0"],
            ["version": "0.6.3", "downloadURL": "https://h/3.ipa", "minOSVersion": "26.0"],
            ["version": "0.7.0", "downloadURL": "https://h/4.ipa", "minOSVersion": "27.0"]
        ]))
        let update = try #require(UpdateFeed.update(in: releases, current: version("0.6.1"), system: version("26.2")))
        #expect(update.latest.version == version("0.6.3"))
        #expect(update.newer.map(\.version.description) == ["0.6.3", "0.6.2"])
        #expect(UpdateFeed.update(in: releases, current: version("0.6.3"), system: version("26.2")) == nil)
        #expect(UpdateFeed.update(in: releases, current: version("0.6.3"), system: version("27.0"))?.latest.version == version("0.7.0"))
        #expect(UpdateFeed.update(in: releases, current: version("0.8"), system: version("27.0")) == nil, "Never offers a downgrade")
    }

    @Test func checksAtMostEverySixHoursAndOffersEachVersionOnce() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UpdateSchedule.isDue(lastCheck: nil, now: now))
        #expect(!UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-6 * 3600), now: now))
        #expect(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(3600), now: now), "A clock set back still checks")

        let releases = try UpdateFeed.releases(from: feed([["version": "0.6.3", "downloadURL": "https://h/3.ipa"]]))
        let update = try #require(UpdateFeed.update(in: releases, current: version("0.6.2"), system: version("26.0")))
        #expect(UpdateSchedule.shouldOffer(update, dismissed: nil))
        #expect(!UpdateSchedule.shouldOffer(update, dismissed: "0.6.3"))
        #expect(UpdateSchedule.shouldOffer(update, dismissed: "0.6.2"))
        #expect(UpdateSchedule.shouldOffer(update, dismissed: "garbage"))
    }

    @Test func aDownloadMustMatchThePublishedChecksumAndSize() throws {
        let release = UpdateRelease(version: version("0.6.3"), date: "", downloadURL: URL(string: "https://h/3.ipa")!,
                                    size: 100, sha256: digest, minimumOS: nil, summary: "")
        try UpdateDownloadCheck.verify(size: 100, sha256: digest.uppercased(), for: release)
        #expect(throws: AppUpdateError.downloadMismatch) { try UpdateDownloadCheck.verify(size: 99, sha256: digest, for: release) }
        #expect(throws: AppUpdateError.downloadMismatch) {
            try UpdateDownloadCheck.verify(size: 100, sha256: String(repeating: "0", count: 64), for: release)
        }
        let old = UpdateRelease(version: version("0.6.2"), date: "", downloadURL: URL(string: "https://h/2.ipa")!,
                                size: 100, sha256: nil, minimumOS: nil, summary: "")
        #expect(throws: AppUpdateError.noChecksum) { try UpdateDownloadCheck.verify(size: 100, sha256: digest, for: old) }
    }
}

@Suite struct UpdateInstallerTests {
    @Test func tellsWhichStoreSignedLumenFromTheSchemeItAdded() {
        let own = ["com.googleusercontent.apps.318861546094-abc", "lumen"]
        #expect(UpdateInstaller.detect(insideLiveContainer: false, urlSchemes: own + ["altstore-io.github.seifonyx.lumen"]) == .altStore)
        #expect(UpdateInstaller.detect(insideLiveContainer: false, urlSchemes: own + ["sidestore-io.github.seifonyx.lumen.M2WDSAZ2A5"]) == .sideStore)
        #expect(UpdateInstaller.detect(insideLiveContainer: false, urlSchemes: own) == .unknown)
        // Moved from SideStore to AltStore: AltStore's scheme comes last.
        #expect(UpdateInstaller.detect(insideLiveContainer: false,
                                       urlSchemes: own + ["sidestore-io.github.seifonyx.lumen", "altstore-io.github.seifonyx.lumen"]) == .altStore)
        #expect(UpdateInstaller.detect(insideLiveContainer: true, urlSchemes: own + ["altstore-io.github.seifonyx.lumen"]) == .liveContainer)
    }

    @Test func handsTheIPAToTheStoresOwnInstallLink() throws {
        let ipa = URL(string: "https://github.com/Seifonyx/Lumen/releases/download/native-ios-v0.6.3/Lumen.ipa")!
        let alt = try #require(UpdateInstaller.altStore.installLink(for: ipa))
        #expect(alt.scheme == "altstore" && alt.host == "install")
        #expect(URLComponents(url: alt, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?.value == ipa.absoluteString)
        #expect(UpdateInstaller.sideStore.installLink(for: ipa)?.scheme == "sidestore")
        #expect(UpdateInstaller.liveContainer.installLink(for: ipa) == nil)
        #expect(UpdateInstaller.unknown.installLink(for: ipa) == nil)
        #expect(UpdateInstaller.altStore.storeName == "AltStore")
    }
}

@Suite struct BundleReplacementTests {
    private let fm = FileManager.default

    private func makeApp(at url: URL, identifier: String = "io.github.seifonyx.lumen", version: String,
                         executable: String? = "Lumen", record: [String: Any]? = nil, marker: String) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleExecutable": "Lumen"]
        if executable == nil { info.removeValue(forKey: "CFBundleExecutable") }
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: url.appendingPathComponent("Info.plist"))
        if let executable { try Data(marker.utf8).write(to: url.appendingPathComponent(executable)) }
        if let record {
            try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
                .write(to: url.appendingPathComponent("LCAppInfo.plist"))
        }
    }

    private func read(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }

    private func workspace() -> URL {
        fm.temporaryDirectory.appendingPathComponent("bundle-replacement-" + UUID().uuidString, isDirectory: true)
    }

    @Test func findsTheOneAppInAnUnpackedIPA() throws {
        let root = workspace()
        defer { try? fm.removeItem(at: root) }
        #expect(throws: AppUpdateError.notAnApp) { try BundleReplacement.appBundle(inUnpackedIPA: root) }
        try makeApp(at: root.appendingPathComponent("Payload/Lumen.app"), version: "0.6.3", marker: "new")
        #expect(try BundleReplacement.appBundle(inUnpackedIPA: root).lastPathComponent == "Lumen.app")
        try makeApp(at: root.appendingPathComponent("Payload/Other.app"), version: "0.6.3", marker: "other")
        #expect(throws: AppUpdateError.notAnApp) { try BundleReplacement.appBundle(inUnpackedIPA: root) }
    }

    @Test func carriesLiveContainersRecordWithoutThePreparedMarkerAndSwaps() throws {
        let root = workspace()
        defer { try? fm.removeItem(at: root) }
        let current = root.appendingPathComponent("Applications/io.github.seifonyx.lumen.app")
        let new = root.appendingPathComponent("tmp/unpacked/Payload/Lumen.app")
        let backup = root.appendingPathComponent("tmp/previous/Lumen.app")
        try makeApp(at: current, version: "0.6.2", record: [
            "LCPatchRevision": 7, "LCDataUUID": "CONTAINER-1", "spoofSDKVersion": true, "LCContainers": [["folderName": "CONTAINER-1"]]
        ], marker: "old")
        try makeApp(at: new, version: "0.6.3", marker: "new")

        try BundleReplacement.prepare(newBundle: new, current: current, expectedVersion: AppVersion("0.6.3")!)
        let carried = try #require(read(new.appendingPathComponent("LCAppInfo.plist")))
        #expect(carried["LCPatchRevision"] == nil, "LiveContainer must prepare and sign the new executable")
        #expect(carried["LCDataUUID"] as? String == "CONTAINER-1", "Lumen keeps the same data")
        #expect(carried["spoofSDKVersion"] as? Bool == true)
        #expect((carried["LCContainers"] as? [[String: Any]])?.first?["folderName"] as? String == "CONTAINER-1")

        try BundleReplacement.swap(current: current, new: new, backup: backup)
        #expect(String(data: try Data(contentsOf: current.appendingPathComponent("Lumen")), encoding: .utf8) == "new")
        #expect(String(data: try Data(contentsOf: backup.appendingPathComponent("Lumen")), encoding: .utf8) == "old")
        #expect(read(backup.appendingPathComponent("LCAppInfo.plist"))?["LCPatchRevision"] as? Int == 7)
        #expect(!fm.fileExists(atPath: new.path))
    }

    @Test func keepsLiveContainersOwnBundleIDWhenThatOptionIsOn() throws {
        let root = workspace()
        defer { try? fm.removeItem(at: root) }
        let current = root.appendingPathComponent("current.app")
        let new = root.appendingPathComponent("new.app")
        try makeApp(at: current, identifier: "com.kdt.livecontainer.ABCDE12345", version: "0.6.2", record: [
            "LCPatchRevision": 7, "doUseLCBundleId": true, "LCOrignalBundleIdentifier": "io.github.seifonyx.lumen"
        ], marker: "old")
        try makeApp(at: new, version: "0.6.3", marker: "new")
        try BundleReplacement.prepare(newBundle: new, current: current, expectedVersion: AppVersion("0.6.3")!)
        #expect(read(new.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String == "com.kdt.livecontainer.ABCDE12345")
        #expect(read(new.appendingPathComponent("Info.plist"))?["CFBundleShortVersionString"] as? String == "0.6.3")
        #expect(read(new.appendingPathComponent("LCAppInfo.plist"))?["LCOrignalBundleIdentifier"] as? String == "io.github.seifonyx.lumen")
    }

    @Test func refusesAnythingButTheExpectedLumen() throws {
        let root = workspace()
        defer { try? fm.removeItem(at: root) }
        let current = root.appendingPathComponent("current.app")
        try makeApp(at: current, version: "0.6.2", marker: "old")
        let expected = AppVersion("0.6.3")!

        let other = root.appendingPathComponent("other.app")
        try makeApp(at: other, identifier: "com.example.other", version: "0.6.3", marker: "x")
        #expect(throws: AppUpdateError.notLumen) { try BundleReplacement.prepare(newBundle: other, current: current, expectedVersion: expected) }

        let older = root.appendingPathComponent("older.app")
        try makeApp(at: older, version: "0.6.1", marker: "x")
        #expect(throws: AppUpdateError.wrongVersion(found: "0.6.1", expected: "0.6.3")) {
            try BundleReplacement.prepare(newBundle: older, current: current, expectedVersion: expected)
        }

        let empty = root.appendingPathComponent("empty.app")
        try makeApp(at: empty, version: "0.6.3", executable: nil, marker: "x")
        #expect(throws: AppUpdateError.missingExecutable) { try BundleReplacement.prepare(newBundle: empty, current: current, expectedVersion: expected) }

        let noInfo = root.appendingPathComponent("noinfo.app")
        try fm.createDirectory(at: noInfo, withIntermediateDirectories: true)
        #expect(throws: AppUpdateError.notAnApp) { try BundleReplacement.prepare(newBundle: noInfo, current: current, expectedVersion: expected) }

        // Outside LiveContainer there is no record to carry, and none is invented.
        let plain = root.appendingPathComponent("plain.app")
        try makeApp(at: plain, version: "0.6.3", marker: "new")
        try BundleReplacement.prepare(newBundle: plain, current: current, expectedVersion: expected)
        #expect(!fm.fileExists(atPath: plain.appendingPathComponent("LCAppInfo.plist").path))
    }

    @Test func aFailedSwapLeavesTheCurrentAppInPlace() throws {
        let root = workspace()
        defer { try? fm.removeItem(at: root) }
        let current = root.appendingPathComponent("Applications/Lumen.app")
        try makeApp(at: current, version: "0.6.2", marker: "old")
        let missing = root.appendingPathComponent("tmp/never-unpacked.app")
        #expect(throws: AppUpdateError.self) {
            try BundleReplacement.swap(current: current, new: missing, backup: root.appendingPathComponent("tmp/previous/Lumen.app"))
        }
        #expect(String(data: try Data(contentsOf: current.appendingPathComponent("Lumen")), encoding: .utf8) == "old")
    }
}
