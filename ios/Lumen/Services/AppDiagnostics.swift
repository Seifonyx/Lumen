import Foundation
import UIKit
import MetricKit
import QuartzCore
import SwiftUI
import LumenCore

/// Starts Lumen's on-device log (see `Diagnostics`) and the watchers that feed it: launches and how the last
/// session ended, crashes, the main thread getting stuck, dropped frames, memory warnings, heat and Low Power Mode,
/// and the system's own hang and crash reports (MetricKit). Nothing leaves the iPhone; it is read over USB or
/// shared from Settings › About › Diagnostics.
@MainActor enum AppDiagnostics {
    private static var started = false
    private static var screens: [String] = []
    private static let hangs = HangWatch()
    private static let frames = FrameWatch()
    private static let metrics = MetricsReceiver()

    /// What is on screen now, for hangs and stutters to say where they happened.
    static var screen: String { screens.last ?? "chat" }

    static func start() {
        guard !started else { return }
        started = true
        let log = Diagnostics.shared
        log.start()
        CrashMarker.checkPreviousSession()
        CrashMarker.install()
        let info = Bundle.main.infoDictionary ?? [:]
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { bytes in String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) }
        Diagnostics.log(.app, "launch", [
            "version": info["CFBundleShortVersionString"] as? String ?? "",
            "build": info["CFBundleVersion"] as? String ?? "",
            "device": machine,
            "ios": UIDevice.current.systemVersion,
            "install": "\(UpdateInstaller.current)",
            "maxFPS": UIScreen.main.maximumFramesPerSecond,
            "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermal": thermalName(ProcessInfo.processInfo.thermalState),
            "memoryMB": Int(ProcessInfo.processInfo.physicalMemory / 1_048_576),
        ])
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Diagnostics.log(.app, "memory_warning", ["footprintMB": footprintMB()], level: .warning)
        }
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            Diagnostics.log(.app, "thermal", ["state": thermalName(ProcessInfo.processInfo.thermalState)],
                            level: ProcessInfo.processInfo.thermalState.rawValue >= 2 ? .warning : .info)
        }
        center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Diagnostics.log(.app, "low_power", ["on": ProcessInfo.processInfo.isLowPowerModeEnabled])
        }
        MXMetricManager.shared.add(metrics)
        #if DEBUG && targetEnvironment(simulator)
        // UI tests wait for Lumen to be idle; a display link ticking 60 times a second would keep them waiting.
        if DebugIntegration.enabled { return }
        #endif
        hangs.start()
        frames.start()
    }

    static func phase(_ active: Bool, name: String) {
        Diagnostics.log(.app, "phase", ["to": name, "footprintMB": footprintMB()])
        if active { CrashMarker.sessionActive(); hangs.resume(); frames.resume(); frames.watch() }
        else { hangs.pause(); frames.pause(); CrashMarker.sessionEndedCleanly(); Diagnostics.shared.flush() }
    }

    static func appeared(_ name: String) {
        screens.removeAll { $0 == name }
        screens.append(name)
        Diagnostics.log(.ui, "screen", ["name": name], level: .debug)
        frames.watch()
    }

    static func disappeared(_ name: String) { screens.removeAll { $0 == name }; frames.watch() }

    /// Something is moving (a scroll, a slide): watch the frames for the next few seconds.
    static func motion() { frames.watch() }

    /// A reply is being written: frames are watched for as long as it is.
    static func streaming(_ on: Bool) { frames.streaming(on) }

    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state { case .nominal: "nominal"; case .fair: "fair"; case .serious: "serious"; case .critical: "critical"; @unknown default: "unknown" }
    }
}

/// Watches the main thread from another thread: when it doesn't answer for more than a quarter of a second, the
/// screen is frozen. Each freeze is logged with how long it lasted, the screen, and the events just before it.
final class HangWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var paused = false
    private var thread: Thread?

    func start() {
        lock.withLock { running = true }
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "lumen.hang-watch"
        thread.qualityOfService = .utility
        self.thread = thread
        thread.start()
    }
    func pause() { lock.withLock { paused = true } }
    func resume() { lock.withLock { paused = false } }

    private func loop() {
        while lock.withLock({ running }) {
            Thread.sleep(forTimeInterval: 0.1)
            if lock.withLock({ paused }) { continue }
            let answered = Answered()
            let sent = DispatchTime.now()
            DispatchQueue.main.async { answered.set() }
            var reportedOngoing = false
            while !answered.value {
                Thread.sleep(forTimeInterval: 0.01)
                if lock.withLock({ paused }) { break }
                let waited = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1e6
                if waited > 3_000 && !reportedOngoing {
                    reportedOngoing = true
                    // Written now: if the system ends Lumen for being stuck, this is the record that it was.
                    Diagnostics.log(.hang, "still_stuck", ["ms": waited, "crumbs": Array(Diagnostics.shared.breadcrumbs.suffix(6))], level: .error)
                }
            }
            guard answered.value else { continue }
            let waited = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1e6
            guard waited >= 250 else { continue }
            let crumbs = Array(Diagnostics.shared.breadcrumbs.suffix(6))
            Task { @MainActor in
                Diagnostics.log(.hang, "main_thread", ["ms": waited, "screen": AppDiagnostics.screen, "crumbs": crumbs],
                                level: waited >= 1_000 ? .error : .warning)
            }
        }
    }

    private final class Answered: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var value: Bool { lock.withLock { done } }
        func set() { lock.withLock { done = true } }
    }
}

/// Counts frames that arrived late (a stutter while scrolling or while a reply is written). Every few seconds,
/// a window that had visible stutter is logged with the total time lost, the worst frame, and the screen.
/// It watches only while something moves (a screen change, a scroll, a reply being written) and a few seconds
/// after: a display link left running kept the screen at its full refresh rate, cost battery, and kept the app
/// from ever going idle (UI tests waited a minute at a time for it).
@MainActor final class FrameWatch: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var windowStart: CFTimeInterval = 0
    private var frames = 0
    private var late = 0
    private var lostMs = 0.0
    private var worstMs = 0.0

    private var active = true
    private var until: CFTimeInterval = 0
    private var replying = false

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    func pause() { active = false; stop() }
    func resume() { active = true }

    /// Watch for the next few seconds (longer if asked again meanwhile).
    func watch(_ seconds: CFTimeInterval = 4) {
        until = max(until, CACurrentMediaTime() + seconds)
        run()
    }

    func streaming(_ on: Bool) {
        replying = on
        if on { run() } else { watch() }
    }

    private func run() {
        guard active, let link, link.isPaused else { return }
        last = 0
        link.isPaused = false
    }

    private func stop() {
        link?.isPaused = true
        last = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { last = now }
        guard last > 0 else { windowStart = now; return }
        let expected = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        let delta = now - last
        frames += 1
        // Longer than a frame and a half is a frame the eye can miss. Main-thread freezes show up here too,
        // but are logged in full by HangWatch, so very long gaps are left out of the stutter count.
        if delta > expected * 1.5 && delta < 0.25 {
            late += 1
            lostMs += (delta - expected) * 1000
            worstMs = max(worstMs, delta * 1000)
        }
        let done = !replying && now > until
        guard now - windowStart >= 5 || done else { return }
        if lostMs >= 50 || worstMs >= 100 {
            Diagnostics.log(.frame, "stutter", ["late": late, "frames": frames, "lostMs": lostMs, "worstMs": worstMs,
                                                "screen": AppDiagnostics.screen, "crumbs": Array(Diagnostics.shared.breadcrumbs.suffix(4))],
                            level: lostMs >= 250 ? .warning : .info)
        }
        windowStart = now; frames = 0; late = 0; lostMs = 0; worstMs = 0
        if done { stop() }
    }
}

/// The system's own reports of hangs, crashes and heavy work, delivered up to a day later. Each is saved next to
/// the log as it came (call stacks of Lumen's own code), with a one-line summary in the log.
final class MetricsReceiver: NSObject, MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let hangs = payload.hangDiagnostics?.count ?? 0
            let crashes = payload.crashDiagnostics?.count ?? 0
            let cpu = payload.cpuExceptionDiagnostics?.count ?? 0
            let disk = payload.diskWriteExceptionDiagnostics?.count ?? 0
            let name = "metrickit-\(Int(payload.timeStampEnd.timeIntervalSince1970)).json"
            try? payload.jsonRepresentation().write(to: Diagnostics.defaultDirectory.appendingPathComponent(name), options: .atomic)
            Diagnostics.log(.app, "system_report", ["hangs": hangs, "crashes": crashes, "cpu": cpu, "diskWrites": disk, "file": name],
                            level: crashes + hangs > 0 ? .warning : .info)
        }
    }
}

extension View {
    /// Notes this screen in the diagnostics log while it is shown, so hangs and stutters say where they happened.
    func diagnosticsScreen(_ name: String) -> some View {
        onAppear { AppDiagnostics.appeared(name) }.onDisappear { AppDiagnostics.disappeared(name) }
    }
}

/// How the previous session ended. A file says Lumen is open in front; leaving cleanly removes it. A crash writes
/// its signal into a second file from the crash handler itself (with only async-signal-safe calls).
enum CrashMarker {
    private static var directory: URL { Diagnostics.defaultDirectory }
    private static var openFile: URL { directory.appendingPathComponent("session-open") }
    private static var crashFile: URL { directory.appendingPathComponent("crash-signal") }
    nonisolated(unsafe) private static var crashDescriptor: Int32 = -1

    static func checkPreviousSession() {
        let manager = FileManager.default
        if let crash = try? String(contentsOf: crashFile, encoding: .utf8), !crash.isEmpty {
            Diagnostics.log(.app, "previous_session_crashed", ["detail": crash.trimmingCharacters(in: .whitespacesAndNewlines)], level: .error)
        } else if let open = try? String(contentsOf: openFile, encoding: .utf8) {
            // Open in front and never left: the system ended it (a freeze, memory) or it crashed without a signal.
            Diagnostics.log(.app, "previous_session_ended_unexpectedly", ["previous": open], level: .error)
        }
        try? manager.removeItem(at: crashFile)
        sessionActive()
    }

    static func sessionActive() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(Diagnostics.shared.session.utf8).write(to: openFile)
    }

    static func sessionEndedCleanly() { try? FileManager.default.removeItem(at: openFile) }

    static func install() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        crashDescriptor = open(crashFile.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        NSSetUncaughtExceptionHandler { exception in
            Diagnostics.log(.app, "exception", ["name": exception.name.rawValue, "crumbs": Array(Diagnostics.shared.breadcrumbs.suffix(10))], level: .error)
            Diagnostics.shared.flush()
        }
        for signal in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = { number in
                CrashMarker.recordSignal(number)
                Darwin.signal(number, SIG_DFL)
                raise(number)
            }
            sigemptyset(&action.sa_mask)
            sigaction(signal, &action, nil)
        }
    }

    /// Inside a crash: no allocation, no locks, just bytes to a file opened at launch.
    private static func recordSignal(_ number: Int32) {
        guard crashDescriptor >= 0 else { return }
        var text: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (115, 105, 103, 110, 97, 108, 32, 0, 0) // "signal "
        let tens = UInt8(48 + (number / 10) % 10), ones = UInt8(48 + number % 10)
        text.7 = tens; text.8 = ones
        withUnsafeBytes(of: &text) { _ = write(crashDescriptor, $0.baseAddress, 9) }
    }
}
