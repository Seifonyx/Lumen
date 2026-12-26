import UIKit
import WebKit
import LumenCore

/// Pictures of the pages, drawings and diagrams in replies, made out of sight and shown in the chat instead of live
/// web views, which would cost a process each. Everything here is made with no connection at all: a reply can't
/// reach a site just by being on screen.
@MainActor final class WebPictures {
    static let shared = WebPictures()

    @MainActor final class Picture {
        let image: UIImage
        let size: CGSize
        /// A diagram's drawing itself, for the full-screen view.
        let svg: String?
        init(image: UIImage, size: CGSize, svg: String? = nil) { self.image = image; self.size = size; self.svg = svg }
    }

    /// A phone's width, and as much of the page's top as the card shows.
    static let pageSize = CGSize(width: 390, height: 264)

    private let cache = NSCache<NSString, Picture>()
    /// What can't be drawn at all, so it isn't tried again.
    private var failed = Set<String>()
    /// How often a picture ran out of time. The first web page an app opens can take many seconds to start, so
    /// once is no reason to give up on it.
    private var late: [String: Int] = [:]
    private var ranOut = false
    private var last: Task<Void, Never>?
    private var offline: WKContentRuleList?
    private var artist: WKWebView?
    private var artistUses = 0

    private init() { cache.totalCostLimit = 60_000_000 }

    func cached(_ key: String) -> Picture? { cache.object(forKey: key as NSString) }
    func hasFailed(_ key: String) -> Bool { failed.contains(key) }

    static func key(page: WebDraft) -> String { "page|" + page.id }
    static func key(diagram code: String, dark: Bool) -> String { "diagram|\(dark)|" + code }

    func page(_ draft: WebDraft) async -> Picture? {
        await inTurn(Self.key(page: draft)) { [self] in
            guard let web = await stage(size: Self.pageSize, script: nil) else { return nil }
            defer { leave(web) }
            web.loadHTMLString(draft.document, baseURL: nil)
            guard await loaded(web) else { return nil }
            // A moment for the page's own script to set itself up.
            try? await Task.sleep(for: .milliseconds(350))
            guard let image = await snapshot(web, size: Self.pageSize) else { return nil }
            return Picture(image: image, size: Self.pageSize)
        }
    }

    func diagram(_ code: String, dark: Bool) async -> Picture? {
        await inTurn(Self.key(diagram: code, dark: dark)) { [self] in
            guard let web = await diagramStage() else { return nil }
            artistUses += 1
            let use = artistUses
            for source in [DiagramSource.clean(code), DiagramSource.repaired(code)] {
                guard let drawn = await draw(source, dark: dark, in: web) else {
                    guard ranOut else { continue }
                    // It may still be busy with this one: the next diagram gets a new page.
                    leave(web)
                    artist = nil
                    return nil
                }
                web.frame = CGRect(origin: .zero, size: drawn.size)
                guard let image = await snapshot(web, size: drawn.size) else { break }
                putAwayLater(after: use)
                return Picture(image: image, size: drawn.size, svg: drawn.svg)
            }
            putAwayLater(after: use)
            return nil
        }
    }

    /// Starts the drawing page while a diagram is still being written, so it is ready when the last line arrives.
    func prepareForDiagrams() {
        guard artist == nil else { return }
        let before = last
        last = Task { @MainActor in
            await before?.value
            guard await self.diagramStage() != nil else { return }
            self.putAwayLater(after: self.artistUses)
        }
    }

    /// One at a time, so a chat full of pages never opens several web views at once.
    private func inTurn(_ key: String, _ make: @escaping @MainActor () async -> Picture?) async -> Picture? {
        if let hit = cached(key) { return hit }
        if failed.contains(key) { return nil }
        let before = last
        let task = Task { @MainActor () -> Picture? in
            await before?.value
            if let hit = self.cached(key) { return hit }
            if self.failed.contains(key) { return nil }
            let start = ContinuousClock.now
            self.ranOut = false
            let made = await make()
            if let made {
                self.cache.setObject(made, forKey: key as NSString, cost: Int(made.image.size.width * made.image.size.height * made.image.scale * made.image.scale * 4))
            } else if self.ranOut, self.late[key, default: 0] == 0 {
                self.late[key] = 1
            } else { self.failed.insert(key) }
            Diagnostics.log(.ui, "picture", ["kind": String(key.prefix { $0 != "|" }), "made": made != nil, "late": self.ranOut, "ms": ContinuousClock.now - start])
            return made
        }
        last = Task { _ = await task.value }
        return await task.value
    }

    // MARK: The stage

    /// A web view behind the app's own screen, where it draws but can't be seen, touched or read out.
    private func stage(size: CGSize, script: String?) async -> WKWebView? {
        guard let rules = await offlineRules(),
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow) else {
            ranOut = true
            return nil
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(rules)
        if let script { configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true)) }
        let web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        web.navigationDelegate = StageGuard.shared
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        window.insertSubview(web, at: 0)
        return web
    }

    private func leave(_ web: WKWebView) {
        web.stopLoading()
        web.navigationDelegate = nil
        web.removeFromSuperview()
    }

    private func offlineRules() async -> WKContentRuleList? {
        if let offline { return offline }
        let rules = ##"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]"##
        offline = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "lumen-offline-1", encodedContentRuleList: rules)
        return offline
    }

    private func loaded(_ web: WKWebView) async -> Bool {
        let end = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(50))
            if !web.isLoading { return true }
        }
        ranOut = true
        return false
    }

    /// The first answer wins: a page stuck in a loop never answers, so waiting ends after a few seconds.
    @MainActor private final class Answer<Value: Sendable> {
        private var continuation: CheckedContinuation<Value?, Never>?
        init(_ continuation: CheckedContinuation<Value?, Never>) { self.continuation = continuation }
        /// Whether this was the first answer.
        @discardableResult func give(_ value: Value?) -> Bool {
            guard let continuation else { return false }
            self.continuation = nil
            continuation.resume(returning: value)
            return true
        }
    }

    private func snapshot(_ web: WKWebView, size: CGSize) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let answer = Answer<UIImage>(continuation)
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(origin: .zero, size: size)
            web.takeSnapshot(with: configuration) { image, _ in MainActor.assumeIsolated { _ = answer.give(image) } }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                if answer.give(nil) { self.ranOut = true }
            }
        }
    }

    // MARK: Diagrams

    private func diagramStage() async -> WKWebView? {
        if let artist, artist.window != nil { return artist }
        if let artist { leave(artist) }
        artist = nil
        guard let file = Bundle.main.url(forResource: "mermaid.min", withExtension: "js"),
              let script = try? String(contentsOf: file, encoding: .utf8),
              let web = await stage(size: CGSize(width: 390, height: 600), script: script) else { return nil }
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.loadHTMLString(Self.shell(body: "", script: false), baseURL: nil)
        guard await loaded(web) else { leave(web); return nil }
        artist = web
        return web
    }

    /// A page that can show a drawing and nothing else.
    static func shell(body: String, script: Bool = false, background: String = "transparent") -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=10">\
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">\
        <style>html,body{margin:0;background:\(background);-webkit-text-size-adjust:none}svg{display:block}</style></head><body>\(body)</body></html>
        """
    }

    private struct Drawn: Sendable { let size: CGSize; let svg: String }

    private func draw(_ source: String, dark: Bool, in web: WKWebView) async -> Drawn? {
        let draw = """
        mermaid.initialize({startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true, theme: 'base', fontFamily: '-apple-system, sans-serif',
          flowchart: {nodeSpacing: 26, rankSpacing: 34, padding: 12, wrappingWidth: 150, useMaxWidth: false}, sequence: {useMaxWidth: false, actorMargin: 28, width: 120},
          themeVariables: Object.assign({fontSize: '16px'}, colours)});
        document.body.innerHTML = '';
        const made = await mermaid.render('d' + id, source);
        document.body.innerHTML = made.svg;
        const svg = document.querySelector('svg');
        const box = svg.viewBox.baseVal;
        if (!box || !box.width) return null;
        svg.style.maxWidth = 'none';
        svg.setAttribute('width', Math.ceil(box.width));
        svg.setAttribute('height', Math.ceil(box.height));
        return {width: Math.ceil(box.width), height: Math.ceil(box.height), svg: document.body.innerHTML};
        """
        let id = artistUses
        return await withCheckedContinuation { continuation in
            let answer = Answer<Drawn>(continuation)
            Task { @MainActor in
                let arguments: [String: Any] = ["source": source, "id": id, "colours": Self.colours(dark: dark)]
                let result = (try? await web.callAsyncJavaScript(draw, arguments: arguments, in: nil, contentWorld: .page)) as? [String: Any]
                guard let width = (result?["width"] as? NSNumber)?.doubleValue, let height = (result?["height"] as? NSNumber)?.doubleValue,
                      let svg = result?["svg"] as? String, width > 0, height > 0, width <= 3_000, height <= 5_000 else {
                    answer.give(nil)
                    return
                }
                answer.give(Drawn(size: CGSize(width: width, height: height), svg: svg))
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))
                if answer.give(nil) { self.ranOut = true }
            }
        }
    }

    /// Lumen's own colours, so a diagram belongs to the chat in Light and Dark.
    private static func colours(dark: Bool) -> [String: String] {
        let ink = dark ? "#f5f8fd" : "#1b202a", line = dark ? "#8d99a9" : "#6b7785", node = dark ? "#25282e" : "#eef0f3"
        let edge = dark ? "#5d6673" : "#a9b3bf", surface = dark ? "#17191d" : "#ffffff"
        // Slices and branches, each its own quiet tint with the same readable text on all of them.
        let tints = dark ? ["#34496b", "#6a4526", "#2c5a41", "#633554", "#4b3f74", "#5e5020", "#25555d", "#434a54"]
            : ["#cfdcf0", "#f6d9c2", "#cfe8d8", "#ecd0e2", "#dcd3f1", "#f3e6b8", "#cbe6ea", "#dde1e7"]
        var colours = base(dark: dark, ink: ink, line: line, node: node, edge: edge, surface: surface)
        for (index, tint) in tints.enumerated() {
            colours["pie\(index + 1)"] = tint
            colours["cScale\(index)"] = tint
            colours["cScaleLabel\(index)"] = ink
            colours["cScaleInv\(index)"] = edge
            // A mind map's centre and a git graph's branches.
            colours["git\(index)"] = tint
            colours["gitBranchLabel\(index)"] = ink
        }
        return colours
    }

    private static func base(dark: Bool, ink: String, line: String, node: String, edge: String, surface: String) -> [String: String] {
        return ["darkMode": dark ? "true" : "", "background": surface, "primaryColor": node, "mainBkg": node, "secondaryColor": surface, "tertiaryColor": surface,
                "primaryTextColor": ink, "secondaryTextColor": ink, "tertiaryTextColor": ink, "textColor": ink, "titleColor": ink, "nodeTextColor": ink,
                "primaryBorderColor": edge, "secondaryBorderColor": edge, "tertiaryBorderColor": edge, "nodeBorder": edge, "clusterBkg": surface, "clusterBorder": edge,
                "lineColor": line, "edgeLabelBackground": surface, "actorBkg": node, "actorBorder": edge, "actorTextColor": ink, "signalColor": line,
                "signalTextColor": ink, "labelBoxBkgColor": node, "labelBoxBorderColor": edge, "labelTextColor": ink, "loopTextColor": ink,
                "noteBkgColor": node, "noteBorderColor": edge, "noteTextColor": ink, "activationBkgColor": node, "activationBorderColor": line,
                "pieStrokeColor": surface, "pieOuterStrokeColor": edge, "pieOuterStrokeWidth": "1px", "pieOpacity": "1", "pieSectionTextColor": ink,
                "pieTitleTextColor": ink, "pieLegendTextColor": ink, "sectionBkgColor": node, "altSectionBkgColor": surface, "gridColor": edge,
                "taskBkgColor": tintedTask(dark), "taskBorderColor": edge, "taskTextColor": ink, "taskTextOutsideColor": ink, "taskTextDarkColor": ink]
    }

    private static func tintedTask(_ dark: Bool) -> String {
        dark ? "#34496b" : "#cfdcf0"
    }

    /// The drawing page stays ready while diagrams keep coming, and is let go a minute after the last one.
    private func putAwayLater(after use: Int) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            guard artistUses == use, let artist else { return }
            leave(artist)
            self.artist = nil
        }
    }
}

/// Out-of-sight pages may load themselves and nothing else.
@MainActor private final class StageGuard: NSObject, WKNavigationDelegate {
    static let shared = StageGuard()
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        ["about", "data", "blob"].contains(navigationAction.request.url?.scheme ?? "") ? .allow : .cancel
    }
}
