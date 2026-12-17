import Foundation

// Independent registers let a rename, folder move, read change and star change
// travel in either order. Missing data never means delete. An explicit nil does.
struct CloudStamp: Codable, Comparable, Sendable {
    var tick: Int64
    var nonce = UUID()
    static func < (a: Self, b: Self) -> Bool {
        if a.tick != b.tick { return a.tick < b.tick }
        return a.nonce.uuidString < b.nonce.uuidString
    }
}
struct Change<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var stamp: CloudStamp
    var value: Value
    static func latest(_ a: Self?, _ b: Self?) -> Self? {
        guard let a else { return b }
        guard let b else { return a }
        return a.stamp < b.stamp ? b : a
    }
}

struct CloudStar: Codable, Equatable, Sendable {
    var title: String
    var link: URL?
    var date: Date
    var author: String
    var summary: String

    init(_ item: Story) {
        title = item.title.limited(600)
        link = Address.web(item.link?.absoluteString)
        date = item.date
        author = item.author.limited(180)
        summary = item.paragraphs.first?.limited(480) ?? ""
    }
}

struct CloudFlags: Codable, Equatable, Sendable {
    var read: Change<Bool>?
    var star: Change<CloudStar?>?
    func joining(_ other: Self) -> Self {
        Self(read: Change.latest(read, other.read), star: Change.latest(star, other.star))
    }
}

struct CloudFeed: Codable, Equatable, Sendable {
    var subscription: Change<String?>?
    var name: Change<String>?
    var folder: Change<String?>?
    var flags: [String: CloudFlags] = [:]
    func joining(_ other: Self) -> Self {
        Self(subscription: Change.latest(subscription, other.subscription),
             name: Change.latest(name, other.name), folder: Change.latest(folder, other.folder),
             flags: flags.merging(other.flags) { $0.joining($1) })
    }
}

struct CloudBook: Codable, Equatable, Sendable {
    var format = 1
    var clock: Int64 = 0
    var feeds: [String: CloudFeed] = [:]
    var topics: [String: Change<String?>] = [:]
    static let archive = "detached"
    mutating func join(_ other: Self) {
        clock = max(clock, other.clock)
        feeds.merge(other.feeds) { $0.joining($1) }
        topics.merge(other.topics) { Change.latest($0, $1)! }
    }

    // Existing 1.7 content is seed data. Later explicit edits always win over a
    // second device's first import, even if it comes online months later.
    mutating func next(_ seed: Bool = false) -> CloudStamp {
        if seed { return CloudStamp(tick: 0) }
        clock = max(clock + 1, Int64(Date().timeIntervalSince1970 * 1000))
        return CloudStamp(tick: clock)
    }

    mutating func subscribe(_ feed: Feed, seed: Bool = false) {
        guard let url = feed.url else { return }
        let key = Address.key(url), time = next(seed)
        feeds[key, default: CloudFeed()].subscription = Change(stamp: time, value: feed.title)
        if feed.renamed { feeds[key]?.name = Change(stamp: time, value: feed.title) }
        if !seed || feed.folder != nil { feeds[key]?.folder = Change(stamp: time, value: feed.folder) }
    }

    mutating func edit(_ feed: Feed, removing: Bool = false, moving: Bool = false) {
        guard let url = feed.url else { return }
        let key = Address.key(url), time = next()
        if removing { feeds[key, default: CloudFeed()].subscription = Change(stamp: time, value: nil) }
        else if moving { feeds[key, default: CloudFeed()].folder = Change(stamp: time, value: feed.folder) }
        else { feeds[key, default: CloudFeed()].name = Change(stamp: time, value: feed.title) }
    }

    mutating func topic(_ term: String, remove: Bool = false, seed: Bool = false) {
        let time = next(seed)
        topics[term.lowercased()] = Change(stamp: time, value: remove ? nil : term)
    }

    mutating func record(_ story: Story, source: String?, previous: Story? = nil) {
        guard !story.isSample else { return }
        let didRead = story.read != (previous?.read ?? false)
        let didStar = story.starred != (previous?.starred ?? false)
        guard didRead || didStar else { return }
        let key = source ?? story.archivedSource ?? Self.archive
        let time = next(previous == nil)
        var row = feeds[key]?.flags[story.key] ?? CloudFlags()
        if didRead { row.read = Change(stamp: time, value: story.read) }
        if didStar { row.star = Change(stamp: time, value: story.starred ? CloudStar(story) : nil) }
        feeds[key, default: CloudFeed()].flags[story.key] = row
    }

    static func seed(_ data: LibraryData) -> Self {
        var book = Self()
        let sources = data.sourceKeys
        for feed in data.feeds { book.subscribe(feed, seed: true) }
        for term in data.topics ?? [] { book.topic(term, seed: true) }
        for item in data.stories where item.read || item.starred {
            book.record(item, source: sources[item.feedID])
        }
        return book
    }

    func validate() throws {
        guard format == 1, clock >= 0, clock < 100_000_000_000_000 else { throw CloudFailure.invalid }
        for (source, feed) in feeds {
            if source == Self.archive {
                guard feed.subscription == nil else { throw CloudFailure.invalid }
            } else {
                guard let url = Address.web(source), Address.key(url) == source else { throw CloudFailure.invalid }
            }
            for entry in feed.flags.values {
                if let link = entry.star?.value?.link, Address.web(link.absoluteString) == nil {
                    throw CloudFailure.invalid
                }
            }
        }
    }
}

extension LibraryData {
    var sourceKeys: [UUID: String] {
        var result = [UUID: String]()
        for f in feeds { if let url = f.url { result[f.id] = Address.key(url) } }
        return result
    }

    mutating func rememberRemoval(_ id: UUID) {
        guard let feed = feeds.first(where: { $0.id == id }), let url = feed.url else { return }
        for i in stories.indices where stories[i].feedID == id && stories[i].starred {
            stories[i].archivedSource = Address.key(url)
        }
        cloud?.edit(feed, removing: true)
    }

    // Attach saved items to a re-added feed before merging genuine RSS content.
    mutating func restoreMarks() {
        guard let book = cloud else { return }
        let sources = sourceKeys
        var ids: [String: UUID] = [:]
        for (id, key) in sources { ids[key] = id }
        var seen = [String: Set<String>]()
        var kept: [Story] = []
        var changed = false
        for var item in stories {
            if item.isSample { kept.append(item); continue }
            let key = sources[item.feedID] ?? item.archivedSource ?? CloudBook.archive
            if let flags = book.feeds[key]?.flags[item.key] {
                if let read = flags.read?.value, read != item.read { item.read = read; changed = true }
                if let star = flags.star, (star.value != nil) != item.starred {
                    item.starred = star.value != nil
                    changed = true
                }
                if let id = ids[key], item.feedID != id {
                    item.feedID = id
                    item.archivedSource = nil
                    changed = true
                } else if ids[key] == nil && !item.starred {
                    changed = true
                    continue
                }
                if !seen[key, default: []].insert(item.key).inserted { changed = true; continue }
            }
            kept.append(item)
        }
        for (source, feed) in book.feeds {
            for (key, flags) in feed.flags where seen[source]?.contains(key) != true {
                guard let saved = flags.star?.value else { continue }
                let id = ids[source]
                kept.append(Story(feedID: id ?? UUID(), key: key, title: saved.title, link: saved.link,
                                  author: saved.author, date: saved.date,
                                  paragraphs: saved.summary.isEmpty ? [] : [saved.summary],
                                  read: flags.read?.value ?? false, starred: true,
                                  archivedSource: id == nil ? source : nil))
                changed = true
            }
        }
        if changed { stories = kept.sorted { $0.date > $1.date } }
    }

    // Only mutate what changed. UUIDs, full text, translations and network
    // validators on this device are never replaced by a peer's local cache.
    mutating func integrate(_ remote: CloudBook) -> [Feed] {
        var book = cloud ?? CloudBook.seed(self)
        book.join(remote)
        let existing = sourceKeys
        var ids: [String: UUID] = [:]
        for (id, key) in existing { ids[key] = id }
        var added = [Feed]()
        for key in book.feeds.keys.sorted() {
            guard let entry = book.feeds[key], let sub = entry.subscription, let url = Address.web(key) else { continue }
            guard let title = sub.value else {
                if let id = ids[key] {
                    for i in stories.indices where stories[i].feedID == id && stories[i].starred {
                        stories[i].archivedSource = key
                    }
                    remove(id)
                }
                continue
            }
            let index = feeds.firstIndex { $0.id == ids[key] }
            var feed = index.map { feeds[$0] } ?? Feed(title: title, url: url)
            if let name = entry.name { feed.title = name.value; feed.renamed = true }
            if let folder = entry.folder { feed.folder = folder.value }
            if let index {
                if feeds[index] != feed { feeds[index] = feed }
            } else { feeds.append(feed); added.append(feed) }
        }
        for (key, update) in book.topics {
            if let term = update.value {
                if topics?.contains(term) != true {
                    topics?.removeAll { $0.lowercased() == key }
                    track(term)
                }
            } else { topics?.removeAll { $0.lowercased() == key } }
        }
        cloud = book
        restoreMarks()
        return added
    }
}
