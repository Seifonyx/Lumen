import SwiftUI

/// Credit for what Lumen is built with: the provider marks in the model list.
struct AcknowledgementsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("The provider marks in the model list come from lobe-icons (LobeHub) and simple-icons. They are trademarks of their owners and only identify each provider; no endorsement is implied.")
                    .font(.subheadline)
                    .foregroundStyle(LumenPalette.ink)
                Text("lobe-icons")
                    .font(LumenType.section)
                    .foregroundStyle(LumenPalette.muted)
                Text(Self.mit)
                    .font(.caption.monospaced())
                    .foregroundStyle(LumenPalette.muted)
                    .textSelection(.enabled)
                Text("SwiftMath and Mermaid")
                    .font(LumenType.section)
                    .foregroundStyle(LumenPalette.muted)
                Text("Formulas are drawn with SwiftMath, © 2023 Computer Inspirations, and diagrams with Mermaid, © 2014–2026 Knut Sveidqvist, both under the MIT License above. The maths typeface is Latin Modern Math, under the GUST Font License.")
                    .font(.footnote)
                    .foregroundStyle(LumenPalette.muted)
                Text("simple-icons: CC0-1.0, dedicated to the public domain.")
                    .font(.footnote)
                    .foregroundStyle(LumenPalette.muted)
            }
            .padding(LumenSpacing.screen)
        }
        .background(LumenPalette.canvas)
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static let mit = """
    MIT License

    Copyright (c) 2023 LobeHub

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}
