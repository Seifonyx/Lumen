import SwiftUI
import UIKit
import WebKit
import LumenCore

/// A diagram drawn in the reply. Tapping it opens it full screen, to zoom into. One that can't be drawn stays code.
struct DiagramBlock: View {
    let code: String
    let complete: Bool
    @State private var picture: WebPictures.Picture?
    @State private var failed = false
    @State private var available: CGFloat = 0
    @State private var open = false
    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }
    private var key: String { WebPictures.key(diagram: code, dark: dark) }

    var body: some View {
        if !complete {
            Label("Drawing a diagram…", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.subheadline)
                .foregroundStyle(LumenPalette.muted)
                .task { WebPictures.shared.prepareForDiagrams() }
        } else if failed || WebPictures.shared.hasFailed(key) {
            CodeBlock(language: "mermaid", code: code)
        } else {
            let shown = WebPictures.shared.cached(key) ?? picture
            Group {
                if let shown { drawing(shown) } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 180)
                }
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
            .lumenSurface(radius: LumenRadius.card)
            .task(id: key) {
                let made = await WebPictures.shared.diagram(code, dark: dark)
                guard !Task.isCancelled else { return }
                picture = made
                failed = made == nil
            }
            .fullScreenCover(isPresented: $open) {
                if let shown { PreviewScreen(content: .diagram(code: code, picture: shown, dark: dark)) }
            }
        }
    }

    private func drawing(_ shown: WebPictures.Picture) -> some View {
        // Shrunk to the reply's width, but never so far that its words can't be read; past that it scrolls.
        let room = max(available - 28, 1)
        let scale = max(0.72, min(1, room / shown.size.width))
        let size = CGSize(width: shown.size.width * scale, height: shown.size.height * scale)
        let image = Button { open = true } label: {
            Image(uiImage: shown.image)
                .resizable()
                .frame(width: size.width, height: size.height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Diagram: " + DiagramSource.words(code))
        .accessibilityHint("Opens it full screen")
        .accessibilityIdentifier("replyDiagram")
        return Group {
            if size.width <= room || available == 0 {
                image.padding(14)
            } else {
                ScrollView(.horizontal) { image.padding(14) }
                    .scrollIndicators(.hidden)
                    .keepsSidebarSwipe()
            }
        }
    }
}

/// A page or drawing a reply made: a picture of it and its name. Tapping it opens the live page.
struct PageCard: View {
    let draft: WebDraft
    let complete: Bool
    @State private var picture: WebPictures.Picture?
    @State private var open = false

    private var kind: String { draft.kind == .page ? "Web page" : "Drawing" }

    var body: some View {
        let shown = complete ? WebPictures.shared.cached(WebPictures.key(page: draft)) ?? picture : nil
        Button { open = true } label: {
            VStack(spacing: 0) {
                if let shown {
                    Image(uiImage: shown.image)
                        .resizable()
                        .scaledToFit()
                    Rectangle().fill(LumenPalette.stroke).frame(height: 0.5)
                }
                HStack(spacing: 12) {
                    if shown == nil {
                        Image(systemName: draft.kind == .page ? "safari" : "scribble.variable")
                            .font(.title3)
                            .foregroundStyle(LumenPalette.ink)
                            .frame(width: 44, height: 44)
                            .background(LumenPalette.elevated, in: .rect(cornerRadius: 12, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(LumenPalette.ink)
                            .lineLimit(1)
                        Text(complete ? kind : "Writing…")
                            .font(.footnote)
                            .foregroundStyle(LumenPalette.muted)
                    }
                    Spacer(minLength: 6)
                    if complete {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(LumenPalette.muted)
                    }
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(.rect(cornerRadius: LumenRadius.card, style: .continuous))
            .lumenSurface(radius: LumenRadius.card)
            .contentShape(.rect(cornerRadius: LumenRadius.card))
        }
        .buttonStyle(CardPressStyle())
        .disabled(!complete)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(draft.title), \(complete ? kind : "being written")")
        .accessibilityHint("Opens it")
        .accessibilityIdentifier("replyPage")
        .task(id: complete ? draft.id : "") {
            guard complete, !draft.needsNetwork else { return }
            picture = await WebPictures.shared.page(draft)
        }
        .fullScreenCover(isPresented: $open) { PreviewScreen(content: .page(draft)) }
    }
}

/// A large card gives a little under the finger.
private struct CardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.22), value: configuration.isPressed)
    }
}

/// A page or diagram on the whole screen: live, with its code a tap away.
struct PreviewScreen: View {
    enum Content {
        case page(WebDraft), diagram(code: String, picture: WebPictures.Picture, dark: Bool)
    }
    private enum Side: Hashable { case preview, code }

    let content: Content
    @State private var side = Side.preview
    @State private var shared: URL?
    @Environment(\.dismiss) private var dismiss

    private var code: (language: String, text: String) {
        switch content {
        case .page(let draft): (draft.kind == .page ? "html" : "svg", draft.source)
        case .diagram(let code, _, _): ("mermaid", code)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LumenPalette.canvas.ignoresSafeArea()
                // Kept under the code, so a page's state (a game, a filled form) is still there on the way back.
                live
                    .opacity(side == .preview ? 1 : 0)
                    .accessibilityHidden(side != .preview)
                if side == .code {
                    ScrollView {
                        CodeBlock(language: code.language, code: code.text)
                            .padding(LumenSpacing.screen)
                    }
                    .background(LumenPalette.canvas)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("closePreview")
                }
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $side) {
                        Text("Preview").tag(Side.preview)
                        Text("Code").tag(Side.code)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                    .accessibilityIdentifier("previewSide")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let shared { ShareLink(item: shared) { Label("Share", systemImage: "square.and.arrow.up") } }
                }
            }
            .toolbarTitleDisplayMode(.inline)
        }
        .tint(LumenPalette.ink)
        .task { shared = file() }
    }

    @ViewBuilder private var live: some View {
        switch content {
        case .page(let draft):
            WebCanvas(html: draft.document, scripts: true).ignoresSafeArea(edges: .bottom)
        case .diagram(_, let picture, let dark):
            WebCanvas(html: WebPictures.shell(body: "<div style=\"min-height:92vh;display:grid;place-items:center;padding:16px;box-sizing:border-box\">" + fitted(picture) + "</div>",
                                              background: dark ? "#0b0c0f" : "#f8f9fa"), scripts: false)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// The drawing at the screen's width, zoomed by pinching.
    private func fitted(_ picture: WebPictures.Picture) -> String {
        "<style>svg{width:100%!important;height:auto!important;max-width:\(Int(picture.size.width * 1.4))px!important}</style>" + (picture.svg ?? "")
    }

    private func file() -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Made/\(UUID().uuidString)", isDirectory: true)
        let name: String, data: Data?
        switch content {
        case .page(let draft): name = draft.fileName; data = Data(draft.source.utf8)
        case .diagram(_, let picture, let dark):
            name = "Diagram.png"
            // On a background, so it can be read wherever it is sent.
            let size = CGSize(width: picture.size.width + 48, height: picture.size.height + 48)
            data = UIGraphicsImageRenderer(size: size).pngData { context in
                (dark ? UIColor(red: 0.09, green: 0.1, blue: 0.11, alpha: 1) : .white).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                picture.image.draw(in: CGRect(x: 24, y: 24, width: picture.size.width, height: picture.size.height))
            }
        }
        guard let data, (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let url = folder.appendingPathComponent(name)
        return (try? data.write(to: url, options: .atomic)) == nil ? nil : url
    }
}

/// The live page. It keeps nothing after it closes and can't leave itself; links open in the browser.
private struct WebCanvas: UIViewRepresentable {
    let html: String
    let scripts: Bool

    func makeCoordinator() -> Guide { Guide() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = scripts
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.accessibilityIdentifier = "livePreview"
        if !scripts {
            web.isOpaque = false
            web.backgroundColor = .clear
            web.scrollView.backgroundColor = .clear
        }
        web.loadHTMLString(html, baseURL: nil)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Guide) {
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }

    @MainActor final class Guide: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
            if ["about", "data", "blob"].contains(scheme) { return .allow }
            if action.navigationType == .linkActivated, ["http", "https", "mailto", "tel"].contains(scheme) {
                await UIApplication.shared.open(url)
                return .cancel
            }
            // A page inside the page (a map, a video) may load; the page itself never becomes another site.
            return action.targetFrame?.isMainFrame == false && scheme == "https" ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
            _ = await ask(message, over: webView, choices: false)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await ask(message, over: webView, choices: true)
        }

        private func ask(_ message: String, over web: WKWebView, choices: Bool) async -> Bool {
            var top = web.window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            guard let top, !(top is UIAlertController) else { return false }
            return await withCheckedContinuation { continuation in
                let alert = UIAlertController(title: nil, message: String(message.prefix(600)), preferredStyle: .alert)
                if choices { alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: false) }) }
                alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in continuation.resume(returning: true) })
                top.present(alert, animated: true)
            }
        }
    }
}
