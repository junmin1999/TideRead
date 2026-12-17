import Foundation

// One value per window. A row belongs to the list that created it. Late events
// (including A → B → A) cannot reopen an article from a discarded list.
struct ReaderNavigation {
    private(set) var scope: Scope = .all
    private(set) var query = ""
    private(set) var selected: UUID?
    private(set) var onlyUnread = false
    private(set) var generation = UUID()
    private var remembered: [UUID: UUID] = [:]

    var highlight: String {
        if !query.trimmed.isEmpty { return query.trimmed }
        if case .topic(let term) = scope { return term }
        return ""
    }

    func rows(in data: LibraryData, newestFirst: Bool = true) -> [Story] {
        let matches = data.matching(scope, query: query, selected: selected)
        let items = onlyUnread ? matches.filter { !$0.read || $0.id == selected } : matches
        return newestFirst ? items : Array(items.reversed())
    }

    func detail(in rows: [Story], wide: Bool) -> Story? {
        if let selected, let article = rows.first(where: { $0.id == selected }) { return article }
        guard wide, query.trimmed.isEmpty else { return nil }
        guard let id = scope.feedID else { return rows.first }
        if let last = remembered[id], let article = rows.first(where: { $0.id == last }) { return article }
        return rows.first
    }

    @discardableResult
    mutating func switchTo(_ destination: Scope, in data: LibraryData, force: Bool = false) -> Bool {
        guard data.contains(destination) else { return false }
        guard destination != scope || force || !query.isEmpty else { return false }
        onlyUnread = false
        scope = destination
        query = ""
        selected = nil
        generation = UUID()
        return true
    }

    mutating func search(_ value: String, from token: UUID, in data: LibraryData) {
        guard generation == token, query != value else { return }
        query = value
        if let selected, !data.matching(scope, query: value, selected: selected).contains(where: { $0.id == selected }) {
            self.selected = nil
        }
    }

    @discardableResult
    mutating func open(_ id: UUID, from token: UUID, in data: LibraryData) -> Bool {
        guard generation == token,
              rows(in: data).contains(where: { $0.id == id }) else {
            return false
        }
        selected = id
        if case .feed(let feed) = scope { remembered[feed] = id }
        return true
    }

    mutating func toggleUnread(in data: LibraryData) {
        guard scope != .unread else { return }
        onlyUnread.toggle()
        if onlyUnread, let selected, data.stories.first(where: { $0.id == selected })?.read == true {
            self.selected = nil
        }
        generation = UUID()
    }

    func nextUnread(in items: [Story]) -> UUID? {
        if let selected, let index = items.firstIndex(where: { $0.id == selected }),
           let next = items.dropFirst(index + 1).first(where: { !$0.read }) { return next.id }
        return items.first(where: { !$0.read && $0.id != selected })?.id
    }

    mutating func closeArticle() { selected = nil }

    mutating func reconcile(_ data: LibraryData) {
        let ids = Set(data.feeds.map(\.id))
        remembered = remembered.filter { ids.contains($0.key) }
        if !data.contains(scope) {
            switchTo(.all, in: data)
            return
        }
        if let selected, !rows(in: data).contains(where: { $0.id == selected }) {
            self.selected = nil
        }
    }
}

extension Scope {
    var feedID: UUID? {
        if case .feed(let id) = self { return id }
        return nil
    }
    func isRefreshing(_ busy: Set<UUID>) -> Bool {
        if let feedID { return busy.contains(feedID) }
        return !busy.isEmpty
    }
}
