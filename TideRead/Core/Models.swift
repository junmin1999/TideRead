import Foundation

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var compactSpaces: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    var nonempty: String? { isEmpty ? nil : self }
    func limited(_ count: Int) -> String { String(prefix(count)) }
}

enum ReaderError: LocalizedError {
    case badAddress, noFeed, invalidOPML, noContent, tooLarge, http(Int), incomplete, duplicate, insecure
    var errorDescription: String? {
        switch self {
        case .badAddress: return "请填写有效的网页或订阅源网址。"
        case .noFeed: return "没有找到可用的 RSS、Atom 或 JSON Feed。请粘贴订阅源的直接链接。"
        case .invalidOPML: return "这份 OPML 中没有可用的订阅地址。"
        case .noContent: return "未找到更完整的公开正文。你仍可用浏览器打开原文。"
        case .tooLarge: return "文件超过 8 MB，已停止读取。"
        case .http(let code): return "网站返回 HTTP \(code)，请稍后再试。"
        case .incomplete: return "译文不完整，请重试。"
        case .duplicate: return "这个订阅源已经在列表里。"
        case .insecure: return "需要安全的 HTTPS 地址，或系统允许的本地网络地址。"
        }
    }
}

enum Address {
    static func web(_ text: String?, base: URL? = nil) -> URL? {
        guard let raw = text?.trimmed, !raw.isEmpty, raw.utf8.count < 8192,
              !raw.hasPrefix("#"), let u = URL(string: raw, relativeTo: base)?.absoluteURL,
              let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              u.host?.isEmpty == false, u.user == nil, u.password == nil else { return nil }
        return u
    }

    static func fromInput(_ input: String) throws -> URL {
        var text = input.trimmed
        if text.lowercased().hasPrefix("feed://") { text = "https://" + String(text.dropFirst(7)) }
        if !text.contains("://") { text = "https://" + text }
        guard let u = web(text), let h = u.host,
              h.contains(".") || h.contains(":") || h.lowercased() == "localhost" else { throw ReaderError.badAddress }
        return u
    }

    static func key(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.fragment = nil
        c.host = c.host?.lowercased()
        if c.path.isEmpty { c.path = "/" }
        if c.scheme == "https", c.port == 443 { c.port = nil }
        if c.scheme == "http", c.port == 80 { c.port = nil }
        return c.string ?? url.absoluteString
    }
}

struct Feed: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var url: URL?
    var site: URL?
    var etag: String?
    var lastModified: String?
    var checked: Date?
    var issue: String?
    var renamed = false
    var folder: String?
    var isLocal: Bool { url == nil }
}

struct Story: Identifiable, Codable, Sendable {
    var id = UUID()
    var feedID: UUID
    var key: String
    var title: String
    var link: URL?
    var author: String = ""
    var date: Date
    var paragraphs: [String]
    var image: URL?
    var artwork: String?
    var full: [String]?
    var read = false
    var starred = false
    var translations: [String: [String]] = [:]
    var feedBlocks: [Int: ArticleBlock]?
    var webBlocks: [Int: ArticleBlock]?
    var archivedSource: String?

    func block(at index: Int, fullText: Bool) -> ArticleBlock {
        (fullText && full != nil ? webBlocks : feedBlocks)?[index] ?? ArticleBlock()
    }

    var isSample: Bool { artwork != nil }
    var teaser: String { paragraphs.first?.limited(155) ?? link?.host ?? "" }
    func units(fullText: Bool) -> [String] { [title] + ((fullText ? full : nil) ?? paragraphs) }
    static func slot(_ language: String, fullText: Bool, provider: TranslationProvider = .apple) -> String {
        // Preserve the 1.0 keys for Apple and the pre-translated starter issue.
        let prefix = provider == .apple ? "" : provider.rawValue + "."
        return prefix + language + (fullText ? ".web" : ".feed")
    }
    func cached(_ language: String, fullText: Bool, provider: TranslationProvider = .apple) -> [String]? {
        guard let lines = translations[Self.slot(language, fullText: fullText, provider: provider)],
              lines.count == units(fullText: fullText).count else { return nil }
        return lines
    }
}

struct ParsedFeed: Sendable {
    var title: String
    var site: URL?
    var items: [Story]
}

enum Scope: Hashable {
    case all, today, unread, starred, feed(UUID), folder(String), topic(String)
}

struct LibraryData: Codable, Sendable {
    var feeds: [Feed] = []
    var stories: [Story] = []
    var topics: [String]?
    var cloud: CloudBook?
    var cloudLink: CloudLink?

    var addresses: Set<String> { Set(feeds.compactMap { $0.url.map(Address.key) }) }

    mutating func merge(_ parsed: ParsedFeed, into id: UUID, perFeed: Int = 250) {
        guard let i = feeds.firstIndex(where: { $0.id == id }) else { return }
        if !feeds[i].renamed, !parsed.title.isEmpty { feeds[i].title = parsed.title }
        if let site = parsed.site { feeds[i].site = site }
        let remote = feeds[i].url.flatMap { cloud?.feeds[Address.key($0)] }
        var known: [String: Story] = [:]
        for item in stories where item.feedID == id { known[item.key] = item }
        var seen = Set<String>()
        for var new in parsed.items where seen.insert(new.key).inserted {
            new.feedID = id
            if var old = known[new.key] {
                let changedTitle = new.title != old.title
                if changedTitle || new.paragraphs != old.paragraphs {
                    if changedTitle { old.translations.removeAll() }
                    else { old.translations = old.translations.filter { $0.key.hasSuffix(".web") } }
                }
                if old.link != new.link {
                    old.full = nil
                    old.webBlocks = nil
                    old.translations = old.translations.filter { !$0.key.hasSuffix(".web") }
                }
                old.link = new.link
                old.title = new.title
                old.paragraphs = new.paragraphs
                old.feedBlocks = new.feedBlocks
                old.author = new.author
                old.image = new.image ?? old.image
                known[new.key] = old
            } else {
                if let marks = remote?.flags[new.key] {
                    new.read = marks.read?.value ?? new.read
                    if let star = marks.star { new.starred = star.value != nil }
                }
                known[new.key] = new
            }
        }
        stories.removeAll { $0.feedID == id }
        for (n, item) in known.values.sorted(by: { $0.date > $1.date }).enumerated() where n < perFeed || item.starred {
            stories.append(item)
        }
        stories.sort { $0.date > $1.date }
    }

    mutating func remove(_ id: UUID, keepStars: Bool = true) {
        feeds.removeAll { $0.id == id }
        stories.removeAll { $0.feedID == id && (!keepStars || !$0.starred) }
    }

    func matching(_ scope: Scope, query: String, selected: UUID? = nil, now: Date = Date()) -> [Story] {
        let query = query.trimmed
        let names: Set<UUID> = query.isEmpty ? [] : Set(feeds.filter { $0.title.localizedCaseInsensitiveContains(query) }.map(\.id))
        var folderIDs: Set<UUID> = []
        if case .folder(let name) = scope { folderIDs = Set(feeds.filter { $0.folder == name }.map(\.id)) }
        return stories.filter { story in
            switch scope {
            case .all: break
            case .folder: guard folderIDs.contains(story.feedID) else { return false }
            case .topic(let term): guard story.containsText(term) else { return false }
            case .today: guard Calendar.current.isDate(story.date, inSameDayAs: now) else { return false }
            case .unread: guard !story.read || story.id == selected else { return false }
            case .starred: guard story.starred else { return false }
            case .feed(let id): guard story.feedID == id else { return false }
            }
            if query.isEmpty || names.contains(story.feedID) { return true }
            return story.containsText(query)
        }
    }
}

struct EditionItem: Decodable {
    let title: String
    let text: [String]
    let zh: [String]
    let photo: String
    let credit: String
    let minutes: Int
}

extension LibraryData {
    static func starter(_ data: Data, now: Date = Date()) throws -> Self {
        let issue = try JSONDecoder().decode([EditionItem].self, from: data)
        let feed = Feed(title: "汐读选刊", url: nil)
        var items: [Story] = []
        for (index, row) in issue.enumerated() {
            var item = Story(feedID: feed.id, key: row.photo, title: row.title, link: nil,
                             author: row.credit, date: now.addingTimeInterval(-Double(row.minutes) * 60),
                             paragraphs: row.text, artwork: row.photo, read: index == 0)
            guard row.zh.count == row.text.count + 1 else { throw ReaderError.incomplete }
            item.translations[Story.slot("zh-Hans", fullText: false)] = row.zh
            items.append(item)
        }
        return Self(feeds: [feed], stories: items)
    }
}

// Split for translation at sentence boundaries, then reassemble by paragraph index.
struct TranslationPlan {
    struct Fragment {
        let line: Int
        let text: String
    }
    let lines: [String]
    let fragments: [Fragment]
    init(_ lines: [String], limit: Int = 850) {
        self.lines = lines
        var parts: [Fragment] = []
        for (i, line) in lines.enumerated() {
            var tail = line[...]
            while !tail.isEmpty {
                let head = tail.prefix(max(1, limit))
                var end = head.endIndex
                if end < tail.endIndex {
                    let region = head.dropFirst(head.count / 2)
                    if let split = region.lastIndex(where: { ".!?。！？\n".contains($0) }) ??
                        region.lastIndex(where: \.isWhitespace) {
                        end = head.index(after: split)
                    }
                }
                let part = String(tail[..<end]).trimmed
                if !part.isEmpty { parts.append(Fragment(line: i, text: part)) }
                tail = tail[end...]
            }
        }
        fragments = parts
    }

    func render(_ results: [String], language: String) throws -> [String] {
        guard results.count == fragments.count else { throw ReaderError.incomplete }
        var output = [String](repeating: "", count: lines.count)
        let separator = ["zh", "ja"].contains(String(language.prefix(2))) ? "" : " "
        for (fragment, value) in zip(fragments, results) {
            guard !value.trimmed.isEmpty else { throw ReaderError.incomplete }
            if !output[fragment.line].isEmpty { output[fragment.line] += separator }
            output[fragment.line] += value.trimmed
        }
        return output
    }
}
