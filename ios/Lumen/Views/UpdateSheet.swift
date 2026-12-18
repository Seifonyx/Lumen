import SwiftUI
import LumenCore

/// An update the way app stores show one: what it is, What's New for every version since yours, and one button that
/// does the right thing for how Lumen was installed.
struct UpdateSheet: View {
    let update: AppUpdate
    @Environment(AppUpdater.self) private var updater
    @Environment(\.dismiss) private var dismiss

    private static let shownVersions = 4

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LumenSpacing.section) {
                    header
                    Divider()
                    whatsNew
                }
                .padding(.horizontal, LumenSpacing.screen)
                .padding(.vertical, LumenSpacing.section)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .background(LumenPalette.canvas)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not Now") { dismiss() }
                        .disabled(updater.isBusy)
                        .accessibilityIdentifier("updateLater")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(updater.isBusy)
        .accessibilityIdentifier("updateSheet")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image("LumenMark")
                .resizable().scaledToFit().frame(width: 26, height: 36)
                .frame(width: 64, height: 64)
                .background(LumenPalette.elevated, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(updater.install == .installed ? "Installed" : "Update available")
                    .font(LumenType.control)
                    .foregroundStyle(LumenPalette.accent)
                Text("Lumen \(update.latest.version.description)")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .foregroundStyle(LumenPalette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(details)
                    .font(.footnote)
                    .foregroundStyle(LumenPalette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts: [String] = []
        if update.latest.size > 0 { parts.append(update.latest.size.formatted(.byteCount(style: .file))) }
        parts.append("You have \(updater.current.description)")
        return parts.joined(separator: " · ")
    }

    private var whatsNew: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("What's New")
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(LumenPalette.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(update.newer.prefix(Self.shownVersions), id: \.version) { release in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Version \(release.version.description)")
                            .font(LumenType.row)
                            .foregroundStyle(LumenPalette.ink)
                        Spacer(minLength: 8)
                        if let day = Self.day(release.date) {
                            Text(day).font(.footnote).foregroundStyle(LumenPalette.muted)
                        }
                    }
                    Text(release.summary.isEmpty ? "Improvements and fixes." : release.summary)
                        .font(.subheadline)
                        .foregroundStyle(LumenPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if update.newer.count > Self.shownVersions {
                let earlier = update.newer.count - Self.shownVersions
                Text(earlier == 1 ? "And 1 earlier update." : "And \(earlier) earlier updates.")
                    .font(.footnote)
                    .foregroundStyle(LumenPalette.muted)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if let status {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.text)
                        .font(.footnote)
                        .foregroundStyle(status.isError ? Color.red : LumenPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("updateStatus")
                    if case .downloading(let fraction) = updater.install {
                        ProgressView(value: fraction)
                            .tint(LumenPalette.accent)
                            .accessibilityLabel("Download progress")
                            .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
                    }
                }
            }
            Button(action: primary) {
                HStack(spacing: 8) {
                    if updater.isBusy { ProgressView().tint(LumenPalette.accentOnFill) }
                    Text(primaryTitle)
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(updater.isBusy)
            .accessibilityIdentifier(updater.install == .installed ? "finishUpdate" : "installUpdate")
            Text(footnote)
                .font(.caption)
                .foregroundStyle(LumenPalette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, LumenSpacing.screen)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var status: (text: String, isError: Bool)? {
        switch updater.install {
        case .idle: nil
        case .downloading(let fraction): ("Downloading… \(fraction.formatted(.percent.precision(.fractionLength(0))))", false)
        case .installing: ("Checking and installing…", false)
        case .installed: (updater.note ?? "Lumen \(update.latest.version.description) is in place. LiveContainer signs it when you open Lumen from its list.", false)
        case .failed(let message): (message, true)
        }
    }

    private var primaryTitle: String {
        switch updater.host {
        case .altStore, .sideStore: return "Update in \(updater.host.storeName ?? "")"
        case .unknown: return "Download the IPA"
        case .liveContainer: break
        }
        switch updater.install {
        case .idle: return "Update"
        case .downloading: return "Downloading"
        case .installing: return "Installing"
        case .installed: return "Open LiveContainer"
        case .failed: return "Try Again"
        }
    }

    private var footnote: String {
        switch updater.host {
        case .altStore, .sideStore: "\(updater.host.storeName ?? "") downloads and installs it. Your chats and settings stay."
        case .unknown: "Opens the new Lumen.ipa, to install the way you installed Lumen."
        case .liveContainer: "Your chats and settings stay. Lumen closes, and opening it from LiveContainer's list finishes the update."
        }
    }

    private func primary() {
        if updater.install == .installed { updater.finishInLiveContainer() } else { updater.update(to: update) }
    }

    /// "Today", "Yesterday", "14 Nov", or "14 Nov 2025" in another year; nil when the feed has no date.
    private static func day(_ text: String) -> String? {
        let parser = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        guard let date = try? parser.parse(text) else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: .now)
        return sameYear ? date.formatted(.dateTime.day().month(.abbreviated))
                        : date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

/// The About section's update row: the update when there is one, otherwise a way to look for it.
struct UpdateRow: View {
    @Environment(AppUpdater.self) private var updater
    var open: (AppUpdate) -> Void

    var body: some View {
        switch updater.check {
        case .available(let update):
            Button { open(update) } label: {
                Label("Update to Lumen \(update.latest.version.description)", systemImage: "arrow.down.circle.fill")
            }
            .accessibilityIdentifier("updateAvailable")
        case .checking:
            HStack {
                Text("Checking for updates…").foregroundStyle(LumenPalette.muted)
                Spacer()
                ProgressView()
            }
            .accessibilityElement(children: .combine)
        case .idle, .upToDate, .failed:
            Button { Task { await updater.checkNow() } } label: {
                Label("Check for updates", systemImage: "arrow.clockwise")
            }
            .accessibilityIdentifier("checkForUpdates")
            if case .upToDate = updater.check {
                Text("Lumen is up to date.").font(.footnote).foregroundStyle(LumenPalette.muted)
                    .accessibilityIdentifier("updateUpToDate")
            }
            if case .failed(let message) = updater.check {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        }
    }
}
