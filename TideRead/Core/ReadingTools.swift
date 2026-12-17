import Foundation

extension LibraryData {
    var folders: [String] {
        Array(Set(feeds.compactMap(\.folder))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func contains(_ scope: Scope) -> Bool {
        switch scope {
        case .feed(let id): return feeds.contains { $0.id == id }
        case .folder(let name): return feeds.contains { $0.folder == name }
        case .topic(let term): return topics?.contains(term) == true
        default: return true
        }
    }

    @discardableResult
    mutating func track(_ term: String) -> String? {
        guard let term = term.trimmed.limited(100).trimmed.nonempty else { return nil }
        if let existing = topics?.first(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) { return existing }
        topics = (topics ?? []) + [term]
        return term
    }

    mutating func move(_ id: UUID, to name: String?) {
        guard let i = feeds.firstIndex(where: { $0.id == id }) else { return }
        feeds[i].folder = name?.compactSpaces.limited(80).trimmed.nonempty
    }
}

extension Story {
    func containsText(_ term: String) -> Bool {
        func hit(_ value: String) -> Bool { value.localizedCaseInsensitiveContains(term) }
        return hit(title) || hit(author) || paragraphs.contains(where: hit)
            || full?.contains(where: hit) == true || translations.values.contains { $0.contains(where: hit) }
    }
}

enum Briefing {
    // Preserve timeline order within each source. The first pass gives every
    // publisher a turn before a prolific source can occupy the remaining space.
    static func picks(_ rows: [Story], limit: Int = 12) -> [Story] {
        guard limit > 0 else { return [] }
        var counts = [UUID: Int]()
        var passes = [[Story]]()
        for item in rows where !item.read {
            let rank = counts[item.feedID, default: 0]
            if rank >= limit { continue }
            if rank == passes.count { passes.append([]) }
            passes[rank].append(item)
            counts[item.feedID] = rank + 1
            if passes[0].count == limit { break }
        }
        return Array(passes.joined().prefix(limit))
    }

    // Extract source text locally. Do not request or generate additional content.
    static func excerpt(_ lines: [String], title: String, maxLength: Int = 180) -> String {
        guard maxLength > 0 else { return "" }
        let candidates = lines.prefix(12).map { $0.limited(600).compactSpaces }
            .filter { !$0.isEmpty && $0 != title && !$0.hasPrefix("https://") && !$0.hasPrefix("http://") }
        guard let line = candidates.first(where: { $0.count >= 24 }) ?? candidates.first else { return "" }
        if line.count <= maxLength { return line }
        let head = line.prefix(maxLength)
        if let index = head.lastIndex(where: { "。！？!?.".contains($0) }),
           head.distance(from: head.startIndex, to: index) >= maxLength / 3 {
            return String(head[...index])
        }
        return String(head).trimmed + "…"
    }
}
