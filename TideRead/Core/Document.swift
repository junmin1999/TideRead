import Foundation

// The tiny C bridge keeps libxml2's ownership rules in one place. A node retains its owner.
private final class Owner {
    let pointer: UnsafeMutableRawPointer
    init(_ pointer: UnsafeMutableRawPointer) { self.pointer = pointer }
    deinit { td_release(pointer) }
}

struct Node {
    private let owner: Owner
    private let pointer: UnsafeMutableRawPointer

    private init(owner: Owner, pointer: UnsafeMutableRawPointer) {
        self.owner = owner
        self.pointer = pointer
    }

    static func parse(_ data: Data, html: Bool = false) -> Node? {
        guard !data.isEmpty, data.count <= 8_388_608 else { return nil }
        if !html, data.range(of: Data("<!DOCTYPE".utf8)) != nil { return nil }
        let doc = data.withUnsafeBytes { td_parse($0.baseAddress, Int32($0.count), html ? 1 : 0) }
        guard let doc else { return nil }
        let owner = Owner(doc)
        guard let pointer = td_root(doc) else { return nil }
        return Node(owner: owner, pointer: pointer)
    }

    private func taking(_ value: UnsafeMutablePointer<CChar>?) -> String {
        guard let value else { return "" }
        defer { td_free_string(value) }
        return String(cString: value)
    }
    var name: String { td_name(pointer).map { String(cString: $0).lowercased() } ?? "" }
    var prefix: String { td_prefix(pointer).map { String(cString: $0).lowercased() } ?? "" }
    var text: String { taking(td_copy_text(pointer)).trimmed }
    var chars: String? { td_chars(pointer).map { String(cString: $0) } }
    func attr(_ key: String) -> String { taking(td_copy_attr(pointer, key)).trimmed }
    var isElement: Bool { td_type(pointer) == 1 }
    var hidden: Bool { td_has_hidden(pointer) != 0 }
    var children: [Node] {
        var nodes: [Node] = []
        var p = td_child(pointer)
        while let raw = p {
            if [1, 3, 4].contains(td_type(raw)) {
                nodes.append(Node(owner: owner, pointer: raw))
            }
            p = td_next(raw)
        }
        return nodes
    }
    var elements: [Node] { children.filter(\.isElement) }
    func first(_ name: String) -> Node? { elements.first { $0.name == name } }
    func all(_ name: String) -> [Node] { elements.filter { $0.name == name } }
    func value(_ name: String) -> String { first(name)?.text ?? "" }
    func walk(_ visit: (Node) -> Bool) {
        if visit(self) { for child in elements { child.walk(visit) } }
    }
}

struct Readable {
    var lines: [String] = []
    var image: URL?
    var blocks: [Int: ArticleBlock] = [:]
    var formatting: [Int: ArticleBlock]? { blocks.isEmpty ? nil : blocks }
    var size: Int { lines.reduce(0) { $0 + $1.count } }

    static func plain(_ text: String) -> Readable {
        let values = text.limited(120_000).split(whereSeparator: \.isNewline)
            .prefix(1300).compactMap { String($0).compactSpaces.nonempty }
        return Readable(lines: values)
    }
    static func markup(_ text: String, base: URL) -> Readable {
        guard text.contains("<") || text.contains("&"),
              let root = Node.parse(Data(text.utf8), html: true) else { return plain(text) }
        return collect(root, base: base)
    }
    static func clean(_ text: String, base: URL) -> String {
        markup(text, base: base).lines.joined(separator: " ").compactSpaces
    }

    private static let ignored: Set<String> = [
        "head","script","style","noscript","nav","footer","aside","form","iframe","template",
        "svg","canvas","button","audio","video","input","select","dialog","object","embed"
    ]
    private static let blocks: Set<String> = [
        "p","section","article","main","div","li","br","hr","blockquote","pre","h1","h2","h3","h4",
        "h5","h6","ul","ol","figcaption","figure","tr","dt","dd","address","header"
    ]
    private static let noise: Set<String> = [
        "comments","comment","sidebar","advertisement","related-posts","share-buttons","social-links",
        "post-navigation","newsletter","cookie-banner","post-footer","pagination","screen-reader-text",
        "visuallyhidden","visually-hidden","sr-only","global-nav","global-navigation","docsanddownloads",
        "share-widget","newsletter-signup","author-bio","ad-container","social-share","related-articles"
    ]
    private static func skip(_ node: Node) -> Bool {
        if ignored.contains(node.name) { return true }
        if node.attr("aria-hidden") == "true" || node.hidden { return true }
        let cls = (node.attr("class") + " " + node.attr("id")).lowercased().split(separator: " ")
        return cls.contains { noise.contains(String($0)) }
    }

    static func collect(_ root: Node, base: URL, page: Bool = false) -> Readable {
        var result = Readable()
        var pending = ParagraphBuilder()
        var remaining = 120_000
        func flush() {
            let current = pending
            pending = ParagraphBuilder()
            let clean = current.block.kind == .code ? current.text.trimmingCharacters(in: .newlines) : current.text
            guard !clean.isEmpty, clean != "•", remaining > 0, result.lines.count < 1300 else { return }
            let part = clean.limited(remaining)
            if current.block.kind != .text || !current.block.runs.isEmpty {
                result.blocks[result.lines.count] = current.block
            }
            result.lines.append(part)
            remaining -= part.count
        }
        func gather(_ node: Node, kind: BlockKind = .text, style: InlineStyle = InlineStyle()) {
            if remaining <= 0 || result.lines.count >= 1300 { return }
            if let txt = node.chars { pending.add(txt, kind: kind, style: style); return }
            let tag = node.name
            if skip(node) || (page && ["header", "h1"].contains(tag)) { return }
            var next = kind
            var inline = style
            switch tag {
            case "h1", "h2": next = .title
            case "h3": next = .subhead
            case "h4", "h5", "h6": next = .minor
            case "blockquote": next = .quote
            case "pre": next = .code
            case "figcaption": next = .caption
            case "strong", "b": inline.strong = true
            case "code", "kbd": inline.monospace = true
            case "a": inline.url = Address.web(node.attr("href"), base: base)
            default: break
            }
            if kind == .code {
                if tag == "br" { pending.add("\n", kind: .code, style: inline) }
                for child in node.children { gather(child, kind: .code, style: inline) }
                return
            }
            if tag == "img", result.image == nil {
                let src = node.attr("data-src").nonempty ?? node.attr("src")
                if !["1","2","0"].contains(node.attr("width")) {
                    result.image = Address.web(src, base: base)
                }
            }
            let breaks = blocks.contains(tag)
            if breaks { flush() }
            if tag == "li" { pending.add("• ", kind: next, style: inline) }
            if tag == "td" || tag == "th" { pending.needsSpace = true }
            for child in node.children { gather(child, kind: next, style: inline) }
            if breaks { flush() }
        }
        gather(root)
        flush()
        return result
    }

    private static func cleanPage(_ page: Readable, fallback: Bool) -> Readable {
        let endMarkers: Set<String> = [
            "most popular", "advertiser content from", "share article", "share this article", "press contacts",
            "you may also like", "more from this author", "相关推荐", "推荐阅读", "热门评论", "读者评论"
        ]
        var kept: [String] = []
        var formats: [Int: ArticleBlock] = [:]
        for (index, line) in page.lines.enumerated() {
            let label = line.lowercased()
            if kept.count > 1 && (endMarkers.contains(label) || label.hasPrefix("follow topics and authors")) { break }
            if line == kept.last || (fallback && line.count < 25) { continue }
            if ["copy link","copy text","skip to content","sign in","subscribe","share","advertisement","展开全文"].contains(label) { continue }
            if let format = page.blocks[index] { formats[kept.count] = format }
            kept.append(line)
        }
        return Readable(lines: kept, image: page.image, blocks: formats)
    }

    static func page(_ data: Data, base: URL, minimum: Int) throws -> Readable {
        guard let root = Node.parse(data, html: true) else { throw ReaderError.noContent }
        var candidates: [(Int, Node)] = []
        var og: URL?
        root.walk { n in
            if n.name == "meta", n.attr("property") == "og:image" {
                og = Address.web(n.attr("content"), base: base)
            }
            let cls = (n.attr("class") + " " + n.attr("id")).lowercased().split(separator: " ")
            if n.attr("itemprop") == "articleBody" || cls.contains(where: {
                ["post-content","entry-content","article-content","article-body","post-body","richtext","prose"].contains($0)
            }) { candidates.append((4, n)) }
            else if n.name == "article" { candidates.append((3, n)) }
            else if n.name == "main" || n.attr("role") == "main" { candidates.append((2,n)) }
            else if n.name == "body" { candidates.append((1,n)) }
            return !["script","style","footer","nav","aside"].contains(n.name) && candidates.count < 60
        }
        for priority in [4,3,2,1] {
            var best = Readable()
            for (_, node) in candidates.filter({ $0.0 == priority }).prefix(10) {
                var parsed = collect(node, base: base, page: true)
                parsed = cleanPage(parsed, fallback: priority == 1)
                if parsed.size > best.size { best = parsed }
            }
            if best.size > max(100, minimum), best.lines.contains(where: { $0.count > 38 }) {
                best.image = og ?? best.image
                return best
            }
            // A complete feed can be longer than the public article. Expanding to the
            // surrounding navigation in that case would mistake menus for extra text.
            if priority >= 2, best.size > 100, best.lines.contains(where: { $0.count > 38 }) {
                throw ReaderError.noContent
            }
        }
        throw ReaderError.noContent
    }

    static func discovery(_ data: Data, base: URL) -> URL? {
        guard let root = Node.parse(data, html: true) else { return nil }
        let head = root.first("head") ?? root
        let ref = Address.web(head.first("base")?.attr("href"), base: base) ?? base
        for link in head.all("link") {
            let rel = link.attr("rel").lowercased().split(separator: " ")
            let type = link.attr("type").lowercased()
            guard rel.contains("alternate"), ["rss+xml","atom+xml","feed+json"].contains(where: { type.contains($0) }) else { continue }
            if let url = Address.web(link.attr("href"), base: ref) { return url }
        }
        return nil
    }
}
