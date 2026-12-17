import Foundation

private final class FeedClock {
    private let iso = ISO8601DateFormatter()
    private let precise: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private lazy var others: [DateFormatter] = [
        "EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm:ss zzz", "EEE, d MMM yy HH:mm:ss Z",
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"
    ].map { pattern in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = pattern
        return f
    }

    func date(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        if let date = iso.date(from: value) ?? precise.date(from: value) { return date }
        for f in others { if let d = f.date(from: value) { return d } }
        return nil
    }
}

enum FeedParser {
    static func parse(_ data: Data, base: URL, feedID: UUID, now: Date = Date()) throws -> ParsedFeed {
        guard data.count <= 8_388_608 else { throw ReaderError.tooLarge }
        let clock = FeedClock()
        if data.first(where: { ![9,10,13,32,239,187,191].contains($0) }) == 123 {
            return try json(data, base, feedID, now, clock)
        }
        guard let root = Node.parse(data), ["feed","rdf","rss"].contains(root.name) else { throw ReaderError.noFeed }
        let atom = root.name == "feed"
        guard let channel = atom ? root : root.first("channel") else { throw ReaderError.noFeed }
        let title = Readable.clean(channel.value("title"), base: base).limited(180)
        let feedBase = Address.web(root.attr("base"), base: base) ?? base
        let homepage = alternate(channel, base: feedBase)
        let children = (root.name == "rdf" ? root : channel).all(atom ? "entry" : "item")
        var items: [Story] = []
        var seen = Set<String>()
        for (n, item) in children.prefix(250).enumerated() {
            let ref = Address.web(item.attr("base"), base: feedBase) ?? feedBase
            let guid = item.value(atom ? "id" : "guid")
            let link = alternate(item, base: ref) ?? Address.web(guid)
            let page = link ?? ref
            let title = Readable.clean(item.value("title"), base: page).limited(600)
            let contentNode = item.first("encoded") ?? item.all("content").first { $0.prefix != "media" && $0.attr("url").isEmpty }
            let summary = item.first("summary") ?? item.first("description")
            func decode(_ node: Node?) -> Readable {
                guard let node else { return Readable() }
                if !node.elements.isEmpty { return .collect(node, base: page) }
                if node.attr("type") == "text" { return .plain(node.text) }
                return .markup(node.text, base: page)
            }
            var content = decode(contentNode)
            if content.lines.isEmpty { content = decode(summary) }
            guard !title.isEmpty || !content.lines.isEmpty else { continue }
            let dateText = ["published","pubdate","date","updated"].lazy.map { item.value($0) }.first(where: { !$0.isEmpty }) ?? ""
            let key = guid.nonempty ?? link?.absoluteString ?? "\(title)|\(dateText)|\(content.lines.first?.limited(100) ?? "")"
            guard seen.insert(key).inserted else { continue }
            let author = item.first("author")?.value("name").nonempty ?? item.value("creator").nonempty ?? item.value("author")
            var image: URL?
            var media = item.elements
            if let group = item.first("group") { media += group.elements }
            for child in media where ["enclosure","thumbnail","content","link","image"].contains(child.name) {
                let type = child.attr("type").lowercased()
                if child.name == "link" && child.attr("rel") != "enclosure" { continue }
                if !type.isEmpty && !type.hasPrefix("image/") { continue }
                if ["audio","video"].contains(child.attr("medium")) { continue }
                let raw = child.attr("url").nonempty ?? child.attr("href").nonempty ?? child.value("url")
                if let pic = Address.web(raw, base: page) { image = pic; break }
            }
            items.append(Story(feedID: feedID, key: key.limited(4096),
                               title: title.nonempty ?? content.lines[0].limited(100), link: link,
                               author: author.compactSpaces.limited(120),
                               date: clock.date(dateText) ?? now.addingTimeInterval(-Double(n)),
                               paragraphs: content.lines, image: image ?? content.image, feedBlocks: content.formatting))
        }
        return ParsedFeed(title: title.nonempty ?? base.host ?? "订阅源", site: homepage, items: items)
    }

    private static func alternate(_ element: Node, base: URL) -> URL? {
        for node in element.all("link") where ["", "alternate"].contains(node.attr("rel").lowercased()) {
            if let url = Address.web(node.attr("href").nonempty ?? node.text, base: base) { return url }
        }
        return nil
    }

    private static func json(_ data: Data, _ base: URL, _ feedID: UUID, _ now: Date, _ clock: FeedClock) throws -> ParsedFeed {
        typealias Object = [String: Any]
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? Object,
              let version = obj["version"] as? String, version.contains("jsonfeed.org/version/"),
              let array = obj["items"] as? [Object] else { throw ReaderError.noFeed }
        var stories: [Story] = []
        var seen = Set<String>()
        for (n, row) in array.prefix(250).enumerated() {
            func str(_ field: String) -> String { (row[field] as? String)?.trimmed ?? "" }
            let url = Address.web(str("url").nonempty ?? str("external_url"), base: base)
            let content = str("content_html").isEmpty
                ? Readable.plain(str("content_text").nonempty ?? str("summary"))
                : Readable.markup(str("content_html"), base: url ?? base)
            guard let title = str("title").nonempty ?? content.lines.first?.limited(100) else { continue }
            let author = (row["authors"] as? [Object])?.first ?? (row["author"] as? Object)
            let key = str("id").nonempty ?? url?.absoluteString ?? title
            guard seen.insert(key).inserted else { continue }
            let date = clock.date(str("date_published").nonempty ?? str("date_modified"))
            let pic = Address.web(str("image").nonempty ?? str("banner_image"), base: url ?? base)
            stories.append(Story(feedID: feedID, key: key.limited(4096), title: title.limited(600), link: url,
                                 author: (author?["name"] as? String ?? "").limited(120),
                                 date: date ?? now.addingTimeInterval(-Double(n)), paragraphs: content.lines,
                                 image: pic ?? content.image, feedBlocks: content.formatting))
        }
        return ParsedFeed(title: (obj["title"] as? String)?.limited(180) ?? base.host ?? "订阅源",
                          site: Address.web(obj["home_page_url"] as? String, base: base), items: stories)
    }
}

enum OPML {
    static func read(_ data: Data) throws -> [Feed] {
        guard data.count <= 8_388_608 else { throw ReaderError.tooLarge }
        guard let root = Node.parse(data), root.name == "opml", let body = root.first("body") else {
            throw ReaderError.invalidOPML
        }
        var feeds: [Feed] = []
        var keys = Set<String>()
        func visit(_ parent: Node, folder: String?) {
            for node in parent.elements where node.name == "outline" {
                let raw = node.attr("xmlUrl").nonempty ?? node.attr("xmlurl")
                let label = node.attr("title").nonempty ?? node.attr("text").nonempty
                if let u = Address.web(raw), keys.insert(Address.key(u)).inserted {
                    let title = label ?? u.host ?? "订阅源"
                    feeds.append(Feed(title: title.limited(180), url: u, site: Address.web(node.attr("htmlUrl")),
                                      renamed: true, folder: folder))
                }
                var next = folder
                if raw.isEmpty, let label {
                    next = ([folder, label].compactMap { $0 }.joined(separator: " / ")).compactSpaces.limited(80).trimmed.nonempty
                }
                visit(node, folder: next)
            }
        }
        visit(body, folder: nil)
        guard !feeds.isEmpty else { throw ReaderError.invalidOPML }
        return feeds
    }

    static func export(_ feeds: [Feed]) -> Data {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\"><head><title>汐读</title></head><body>\n"
        var active: String?
        for feed in feeds.sorted(by: { ($0.folder ?? "") < ($1.folder ?? "") }) {
            guard let url = feed.url else { continue }
            if feed.folder != active {
                if active != nil { text += " </outline>\n" }
                active = feed.folder
                if let active { text += " <outline text=\"\(escape(active))\">\n" }
            }
            let title = escape(feed.title)
            text += "  <outline type=\"rss\" text=\"\(title)\" title=\"\(title)\" xmlUrl=\"\(escape(url.absoluteString))\""
            if let site = feed.site { text += " htmlUrl=\"\(escape(site.absoluteString))\"" }
            text += "/>\n"
        }
        if active != nil { text += " </outline>\n" }
        return Data((text + "</body></opml>\n").utf8)
    }
}
