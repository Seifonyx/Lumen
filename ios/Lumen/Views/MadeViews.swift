import SwiftUI
import Charts
import QuickLook
import UIKit
import LumenCore

/// A chart a reply drew, from its ```chart block.
struct ChartBlockView: View {
    let spec: ChartSpec

    private struct Mark: Identifiable {
        let id: Int
        let label: String
        let series: String
        let value: Double
    }

    private var marks: [Mark] {
        var out: [Mark] = []
        for series in spec.series {
            for (index, value) in series.values.enumerated() {
                out.append(Mark(id: out.count, label: index < spec.labels.count ? spec.labels[index] : "\(index + 1)", series: series.name, value: value))
            }
        }
        return out
    }
    private var several: Bool { spec.series.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = spec.title {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(LumenPalette.ink)
            }
            chart
                .frame(height: spec.kind == .horizontalBar ? CGFloat(max(160, min(420, spec.labels.count * 34))) : 220)
        }
        .padding(14)
        .lumenSurface(radius: LumenRadius.card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spec.title ?? "Chart")
        .accessibilityValue(marks.prefix(12).map { "\($0.label)\(several ? " \($0.series)" : ""): \($0.value.formatted())" }.joined(separator: ", "))
        .accessibilityIdentifier("replyChart")
    }

    @ViewBuilder private var chart: some View {
        let marks = self.marks
        switch spec.kind {
        case .pie, .doughnut:
            Chart(marks) { mark in
                SectorMark(angle: .value(mark.label, max(mark.value, 0)), innerRadius: .ratio(spec.kind == .doughnut ? 0.55 : 0), angularInset: 1.5)
                    .foregroundStyle(by: .value("Label", mark.label))
                    .cornerRadius(3)
            }
        case .line, .area:
            Chart(marks) { mark in
                if spec.kind == .area {
                    AreaMark(x: .value("Label", mark.label), y: .value("Value", mark.value))
                        .foregroundStyle(by: .value("Series", mark.series))
                        .opacity(0.35)
                }
                LineMark(x: .value("Label", mark.label), y: .value("Value", mark.value))
                    .foregroundStyle(by: .value("Series", mark.series))
                    .symbol(by: .value("Series", mark.series))
            }
            .chartLegend(several ? .visible : .hidden)
        case .scatter:
            Chart {
                ForEach(spec.series, id: \.name) { series in
                    ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
                        PointMark(x: .value("X", point.x), y: .value("Y", point.y))
                            .foregroundStyle(by: .value("Series", series.name))
                    }
                }
            }
            .chartLegend(several ? .visible : .hidden)
        case .horizontalBar:
            Chart(marks) { mark in
                BarMark(x: .value("Value", mark.value), y: .value("Label", mark.label))
                    .foregroundStyle(by: .value("Series", mark.series))
                    .position(by: .value("Series", mark.series))
                    .cornerRadius(3)
            }
            .chartLegend(several ? .visible : .hidden)
        case .bar, .column:
            Chart(marks) { mark in
                BarMark(x: .value("Label", mark.label), y: .value("Value", mark.value))
                    .foregroundStyle(by: .value("Series", mark.series))
                    .position(by: .value("Series", mark.series))
                    .cornerRadius(3)
            }
            .chartLegend(several ? .visible : .hidden)
        }
    }
}

/// A file a reply made, as a card: tap to see it, with sharing in the preview.
struct FileCard: View {
    let file: GeneratedFile
    let complete: Bool
    @State private var url: URL?
    @State private var making = false
    @State private var failure: String?

    private var kind: (label: String, symbol: String) {
        switch file.kind {
        case .word: ("Word document", "doc.text")
        case .excel: ("Excel workbook", "tablecells")
        case .powerpoint: ("PowerPoint", "rectangle.on.rectangle")
        case .pdf: ("PDF", "doc.richtext")
        case .text: (file.ext.isEmpty ? "File" : file.ext.uppercased() + " file", "doc.plaintext")
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: kind.symbol)
                    .font(.title3)
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 44, height: 44)
                    .background(LumenPalette.surface, in: .rect(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(LumenPalette.ink)
                        .lineLimit(1)
                    Text(failure ?? (complete ? kind.label : "Writing…"))
                        .font(.footnote)
                        .foregroundStyle(failure == nil ? LumenPalette.muted : .red)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if making { ProgressView() } else if complete {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityHidden(true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumenSurface(radius: LumenRadius.card)
            .contentShape(.rect(cornerRadius: LumenRadius.card))
        }
        .buttonStyle(LumenPressStyle())
        .disabled(!complete || making)
        .quickLookPreview($url)
        .accessibilityLabel("\(file.name), \(kind.label)")
        .accessibilityHint("Opens a preview you can share or save")
        .accessibilityIdentifier("replyFile")
    }

    private func open() {
        making = true
        failure = nil
        let file = self.file
        Task {
            defer { making = false }
            do {
                let data: Data
                if file.kind == .pdf { data = PDFMaker.pdf(markdown: file.content) }
                else { data = try await Task.detached { try file.data() ?? Data() }.value }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Made", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appendingPathComponent(file.name)
                try data.write(to: target, options: .atomic)
                url = target
            } catch { failure = error.localizedDescription }
        }
    }
}

/// A PDF from Markdown, laid out by the system's print renderer on A4.
enum PDFMaker {
    @MainActor static func pdf(markdown: String) -> Data {
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(UIMarkupTextPrintFormatter(markupText: html(markdown)), startingAtPageAt: 0)
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
        renderer.setValue(page, forKey: "paperRect")
        renderer.setValue(page.insetBy(dx: 48, dy: 54), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for index in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: index, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }

    static func html(_ markdown: String) -> String {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        func inline(_ s: String) -> String {
            esc(InlineMath.plain(s)).replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<b>$1</b>", options: .regularExpression)
                .replacingOccurrences(of: #"(?<![\w*])\*(?!\s)(.+?)\*"#, with: "<i>$1</i>", options: .regularExpression)
                .replacingOccurrences(of: #"`([^`]+)`"#, with: "<code>$1</code>", options: .regularExpression)
        }
        var body = ""
        let source = markdown.replacingOccurrences(of: #"^\s*<!--[\s\S]*?-->\s*"#, with: "", options: .regularExpression)
        for block in MarkdownBlocks.parse(source) {
            switch block {
            case .heading(let level, let text): body += "<h\(min(level, 3))>\(inline(text))</h\(min(level, 3))>"
            case .paragraph(let text): body += "<p>\(inline(text))</p>"
            case .list(let ordered, let items): body += (ordered ? "<ol>" : "<ul>") + items.map { "<li>\(inline($0.text))</li>" }.joined() + (ordered ? "</ol>" : "</ul>")
            case .quote(let text): body += "<blockquote>\(inline(text))</blockquote>"
            case .code(_, let code, _): body += "<pre>\(esc(code))</pre>"
            case .table(let header, let rows):
                body += "<table><tr>" + header.map { "<th>\(inline($0))</th>" }.joined() + "</tr>" + rows.map { "<tr>" + $0.map { "<td>\(inline($0))</td>" }.joined() + "</tr>" }.joined() + "</table>"
            case .math(let latex, _): body += "<p style=\"text-align:center\"><i>\(esc(MathPlain.text(latex)).replacingOccurrences(of: "\n", with: "<br>"))</i></p>"
            case .rule: body += "<hr>"
            }
        }
        return """
        <html><head><meta charset="utf-8"><style>body{font-family:-apple-system,Helvetica;font-size:11pt;line-height:1.45;color:#1b1b1b}h1{font-size:20pt;color:#1F4E79}h2{font-size:15pt;color:#1F4E79}h3{font-size:12.5pt}table{border-collapse:collapse;width:100%}th,td{border:1px solid #bbb;padding:4px 6px;text-align:start}th{background:#eef2f7}blockquote{border-left:3px solid #1F4E79;margin-left:0;padding-left:10px;color:#444}pre{background:#f4f4f4;padding:8px;font-size:9pt;white-space:pre-wrap}</style></head><body dir="auto">\(body)</body></html>
        """
    }
}

/// A picture a reply made, shown whole, with Save and Share.
struct MadeImage: View {
    let image: UIImage
    let name: String
    @State private var saved = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 420)
                .clipShape(.rect(cornerRadius: LumenRadius.card, style: .continuous))
                .accessibilityLabel(name)
            HStack(spacing: 2) {
                Button("Save to Photos", systemImage: saved > 0 ? "checkmark" : "square.and.arrow.down") {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    saved += 1
                }
                .accessibilityIdentifier("saveImage")
                ShareLink(item: Image(uiImage: image), preview: SharePreview(name, image: Image(uiImage: image))) {
                    Label("Share image", systemImage: "square.and.arrow.up")
                }
            }
            .labelStyle(.iconOnly)
            .font(.subheadline)
            .foregroundStyle(LumenPalette.muted)
            .buttonStyle(MessageActionButtonStyle())
            .padding(.leading, -12)
            .sensoryFeedback(.success, trigger: saved)
        }
    }
}
