import SwiftUI
import CoreText
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum ReadingStyle: String, CaseIterable {
    case miaoyan, classic
    var label: String { self == .miaoyan ? "妙言" : "经典" }
}

enum ReaderTypeface: String, CaseIterable {
    case kai, system, serif
    var label: String {
        switch self {
        case .kai: return "楷体"
        case .system: return "系统"
        case .serif: return "衬线"
        }
    }
}

@MainActor enum KaiFont {
    private static func available(_ name: String) -> Bool {
        #if os(macOS)
        NSFont(name: name, size: 18) != nil
        #else
        UIFont(name: name, size: 18) != nil
        #endif
    }

    static let face: (name: String?, label: String) = {
        if available("TsangerJinKai02-W04") { return ("TsangerJinKai02-W04", "仓耳今楷 02") }
        let bundled = "LXGWWenKai-Regular"
        if !available(bundled), let url = Bundle.main.url(forResource: bundled, withExtension: "ttf") {
            _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        if available(bundled) { return (bundled, "霞鹜文楷") }
        return (nil, "系统字体")
    }()
}

private extension Color {
    init(_ hex: Int) {
        self.init(.sRGB, red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
}

// SwiftUI equivalents for MiaoYan's reading palette and typography.
// See MiaoYan-LICENSE.txt and OFL.txt in the bundle.
@MainActor struct PageInk {
    let style: ReadingStyle
    let type: ReaderTypeface
    let dark: Bool
    let contrast: Bool
    let size: CGFloat

    var modern: Bool { style == .miaoyan }
    var paper: Color { modern ? Color(dark ? 0x1A1A1A : 0xFDFDFD) : .clear }
    var ink: Color { !modern || contrast ? .primary : Color(dark ? 0xDCDCDC : 0x444444) }
    var title: Color { !modern || contrast ? .primary : Color(dark ? 0xE0E0E0 : 0x333333) }
    var accent: Color { modern ? Color(dark ? 0x7FA884 : 0x39583E) : .accentColor }
    var link: Color { modern ? Color(dark ? 0x6CB4EE : 0x0066CC) : .accentColor }
    var shade: Color { modern ? Color(dark ? 0x2A2A2A : 0xEBEBEA) : Color.secondary.opacity(0.10) }
    var muted: Color { !modern || contrast ? .secondary : Color(dark ? 0xABABAB : 0x707070) }
    var width: CGFloat { modern ? min(960, 48 * size) : 690 }
    var gap: CGFloat { modern ? min(34, size * 1.12) : 17 }
    var tracking: CGFloat { modern ? 0.5 : 0 }

    func font(_ pt: CGFloat, strong: Bool = false) -> Font {
        if type == .kai, let name = KaiFont.face.name {
            let base = Font.custom(name, fixedSize: pt)
            return strong ? base.bold() : base
        }
        return .system(size: pt, weight: strong ? .bold : .regular, design: type == .serif ? .serif : .default)
    }

    // SwiftUI lineSpacing adds to the font's own line metrics.
    func leading(_ pt: CGFloat, heading: Bool = false) -> CGFloat {
        if !modern { return pt * 0.35 }
        let font: CTFont
        if type == .kai, let name = KaiFont.face.name {
            font = CTFontCreateWithName(name as CFString, pt, nil)
        } else {
            font = CTFontCreateWithName((type == .serif ? "SongtiSC-Regular" : "PingFangSC-Regular") as CFString, pt, nil)
        }
        let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        return max(0, (heading ? 1.3 : 1.7) * pt - natural)
    }

    func styled(_ line: String, runs: [InlineRun] = [], term: String = "", pt: CGFloat) -> Text {
        guard !runs.isEmpty || !term.isEmpty else { return Text(line) }
        var value = AttributedString(line)
        func slice(_ range: Range<String.Index>) -> Range<AttributedString.Index>? {
            guard let a = AttributedString.Index(range.lowerBound, within: value),
                  let b = AttributedString.Index(range.upperBound, within: value), a < b else { return nil }
            return a..<b
        }
        for run in runs {
            guard let raw = run.range(in: line), let range = slice(raw) else { continue }
            if let url = run.url, Address.web(url.absoluteString) != nil {
                value[range].link = url
                value[range].foregroundColor = link
            }
            if run.strong { value[range].font = font(pt, strong: true) }
            if run.monospace {
                value[range].font = .system(size: pt * 0.92, design: .monospaced)
                value[range].backgroundColor = shade
            }
        }
        if !term.isEmpty {
            var cursor = line.startIndex
            for _ in 0..<64 {
                guard cursor < line.endIndex, let match = line.range(of: term, options: [.caseInsensitive],
                        range: cursor..<line.endIndex, locale: .current), match.upperBound > cursor else { break }
                if let range = slice(match) { value[range].backgroundColor = Color.yellow.opacity(0.38) }
                cursor = match.upperBound
            }
        }
        return Text(value)
    }
}

struct ReaderParagraph: View {
    let line: String
    let translated: String?
    let mode: ReadingMode
    let format: ArticleBlock
    let ink: PageInk
    let highlight: String

    private var heading: Bool { [.title, .subhead, .minor].contains(format.kind) }
    private var quote: Bool { format.kind == .quote }
    private var caption: Bool { format.kind == .caption }
    private var size: CGFloat {
        switch format.kind {
        case .title: return ink.size * 1.65
        case .subhead: return ink.size * 1.4
        case .minor: return ink.size * 1.2
        case .caption: return ink.size * 0.85
        default: return ink.size
        }
    }

    var body: some View {
        if format.kind == .code {
            ScrollView(.horizontal) {
                Text(line)
                    .font(.system(size: ink.size * 0.92, design: .monospaced))
                    .lineSpacing(ink.size * 0.2)
                    .foregroundStyle(ink.ink)
                    .fixedSize().textSelection(.enabled).padding(15)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .background(ink.shade, in: RoundedRectangle(cornerRadius: 6))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if mode != .translated || translated == nil {
                    paragraph(line, original: true, parallel: false)
                }
                if let translated, mode == .translated || (mode == .bilingual && translated != line) {
                    paragraph(translated, original: false, parallel: mode == .bilingual)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(quote ? ink.size * 0.9 : 0)
            .background(quote ? ink.shade : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .leading) {
                if quote { Capsule().fill(ink.accent.opacity(0.65)).frame(width: 3) }
            }
            .padding(.top, heading ? ink.size * 0.52 : 0)
            .accessibilityAddTraits(heading ? .isHeader : [])
        }
    }

    private func paragraph(_ value: String, original: Bool, parallel: Bool) -> some View {
        let pt = parallel ? size * 0.96 : size
        return ink.styled(value, runs: original ? format.runs : [], term: highlight, pt: pt)
            .font(ink.font(pt, strong: heading))
            .tracking(ink.tracking)
            .lineSpacing(ink.leading(pt, heading: heading))
            .foregroundStyle(caption ? ink.muted : (parallel ? (ink.modern ? ink.accent : ink.muted) : (heading ? ink.title : ink.ink)))
            .multilineTextAlignment(caption ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: caption ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, parallel ? 13 : 0)
            .overlay(alignment: .leading) {
                if parallel { Capsule().fill(ink.accent.opacity(0.42)).frame(width: 2.5) }
            }
            .tint(ink.link)
    }
}

struct ReadingSample: View {
    let ink: PageInk
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("湖醒之前")
                .font(ink.font(ink.size * 1.4, strong: true)).foregroundStyle(ink.title)
            HStack(spacing: 6) {
                FeedGlyph(title: "汐读选刊", size: 16).clipShape(Circle())
                Text("汐读选刊").foregroundStyle(ink.accent)
                Text("·  今天").foregroundStyle(ink.muted)
            }.font(.caption)
            Text("清晨六点，湖面上还留着山的倒影。\nBefore the lake wakes up")
                .font(ink.font(ink.size)).lineSpacing(ink.leading(ink.size))
                .tracking(ink.tracking).foregroundStyle(ink.ink)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(ink.paper, in: RoundedRectangle(cornerRadius: 9))
    }
}
