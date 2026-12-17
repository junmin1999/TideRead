import Foundation

// Metadata is separate from the plain strings used for search and translation.
// All offsets belong to the original paragraph, never to the translated text.
enum BlockKind: String, Codable, Sendable {
    case text, title, subhead, minor, quote, code, caption
}

struct InlineRun: Codable, Equatable, Sendable {
    var start: Int
    var length: Int
    var url: URL?
    var strong: Bool
    var monospace: Bool

    func range(in line: String) -> Range<String.Index>? {
        let n = line.utf16.count
        guard start >= 0, length > 0, start <= n, length <= n - start else { return nil }
        return Range(NSRange(location: start, length: length), in: line)
    }
}

struct ArticleBlock: Codable, Equatable, Sendable {
    var kind: BlockKind = .text
    var runs: [InlineRun] = []
}

struct InlineStyle {
    var url: URL?
    var strong = false
    var monospace = false
}

struct ParagraphBuilder {
    var text = ""
    var units = 0
    var needsSpace = false
    var block = ArticleBlock()

    mutating func add(_ raw: String, kind: BlockKind, style: InlineStyle) {
        guard !raw.isEmpty, units < 245_760 else { return }
        block.kind = kind
        if kind == .code {
            text += raw
            units += raw.utf16.count
            return
        }
        let span = raw.compactSpaces
        guard !span.isEmpty else { needsSpace = true; return }
        if !text.isEmpty && (needsSpace || raw.first?.isWhitespace == true) {
            text += " "
            units += 1
        }
        needsSpace = raw.last?.isWhitespace == true
        let length = span.utf16.count
        if (style.url != nil || style.strong || style.monospace) && block.runs.count < 384 {
            block.runs.append(InlineRun(start: units, length: length, url: style.url,
                                        strong: style.strong, monospace: style.monospace))
        }
        text += span
        units += length
    }
}
