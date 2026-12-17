import Foundation

// A preview is never a complete article translation, even for a two-line feed.
struct ListLanguage: Equatable, Sendable {
    let target: String
    let engine: TranslationProvider
    let reader: TranslationProvider
    var key: String { engine.rawValue + "." + target + ".list" }
}

extension Story {
    var listSource: [String] {
        var result = [title.limited(600).compactSpaces]
        if let teaser = paragraphs.first?.limited(155).compactSpaces.nonempty {
            result.append(teaser)
        }
        return result
    }

    func listCopy(_ choice: ListLanguage) -> [String]? {
        // Existing full translations take priority. Avoid reading a different
        // target language or treating a preview as translated article text.
        for provider in (choice.reader == choice.engine ? [choice.reader] : [choice.reader, choice.engine]) {
            for web in [false, true] {
                let key = Self.slot(choice.target, fullText: web, provider: provider)
                if let copy = translations[key], copy.count == 1 + ((web ? full : nil) ?? paragraphs).count {
                    return copy
                }
            }
        }
        guard let copy = translations[choice.key], copy.count == listSource.count,
              copy.allSatisfy({ !$0.trimmed.isEmpty }) else { return nil }
        return copy
    }
}

struct ListResult: Sendable {
    let id: UUID
    let source: [String]
    let output: [String]
}

struct ListBatch: Sendable {
    struct Item: Sendable {
        let id: UUID
        let source: [String]
        let indices: [Int?]
    }
    private(set) var items = [Item]()
    private(set) var lines = [String]()

    mutating func append(_ story: Story, source: [String], mask: [Bool]) {
        var refs: [Int?] = []
        for (i, line) in source.enumerated() {
            guard mask[i] else { refs.append(nil); continue }
            if let existing = lines.firstIndex(of: line) { refs.append(existing) }
            else { refs.append(lines.count); lines.append(line) }
        }
        items.append(Item(id: story.id, source: source, indices: refs))
    }

    func resolve(_ translated: [String]) throws -> [ListResult] {
        guard translated.count == lines.count, translated.allSatisfy({ !$0.trimmed.isEmpty }) else {
            throw ReaderError.incomplete
        }
        return items.map { row in
            var output = row.source
            for (i, ref) in row.indices.enumerated() {
                if let ref { output[i] = translated[ref].trimmed }
            }
            return ListResult(id: row.id, source: row.source, output: output)
        }
    }

    // Apple's response order may differ from request order.
    func ordered(_ pairs: [(String?, String)]) throws -> [String] {
        var output = Array(repeating: "", count: lines.count)
        for (identifier, text) in pairs {
            guard let raw = identifier, let index = Int(raw), output.indices.contains(index),
                  output[index].isEmpty, !text.trimmed.isEmpty else { throw ReaderError.incomplete }
            output[index] = text
        }
        guard !output.contains("") else { throw ReaderError.incomplete }
        return output
    }
}

struct ListGroup: Sendable {
    let language: String
    var batches = [ListBatch]()
    var count: Int { batches.reduce(0) { $0 + $1.items.count } }
}

enum ListPlanner {
    typealias Detector = @Sendable (String) -> String?
    static func source(_ raw: String, target: String, detect: Detector) -> String? {
        guard raw.contains(where: \.isLetter) else { return nil }
        var han = 0, kana = 0, hangul = 0, latin = 0
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x9FFF, 0x20000...0x3134F: han += 1
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            case 65...90, 97...122: latin += 1
            default: break
            }
        }
        let code: String
        if kana > 0 { code = "ja" }
        else if hangul > 0 { code = "ko" }
        else if han > 0 && (latin == 0 || han * 5 >= latin) { code = "zh-Hans" }
        else {
            if let guess = detect(raw), guess != "und" { code = guess }
            else { code = latin > 0 ? "en" : "und" }
        }
        if code == target || (target.hasPrefix("zh") && code.hasPrefix("zh")) { return nil }
        return code
    }

    // Batches are grouped by source language for Apple. Build the active view's
    // batches first, then the rest of the subscribed library in recency order.
    static func plan(_ stories: [Story], priority: [UUID], choice: ListLanguage,
                     detect: Detector) async throws -> [ListGroup] {
        var byID = Dictionary(uniqueKeysWithValues: stories.map { ($0.id, $0) })
        var groups: [ListGroup] = []
        var keys: [String: Int] = [:]
        let limit = choice.engine == .googleFree ? 4 : 6
        func schedule(_ story: Story) {
            guard !story.isSample, story.listCopy(choice) == nil else { return }
            let input = story.listSource
            let langs = input.map { source($0, target: choice.target, detect: detect) }
            guard let language = langs.compactMap({ $0 }).last else { return }
            let key = choice.engine == .apple ? language : "auto"
            let pos = keys[key] ?? groups.count
            if pos == groups.count {
                groups.append(ListGroup(language: key))
                keys[key] = pos
            }
            var batch = groups[pos].batches.popLast() ?? ListBatch()
            if batch.items.count >= limit {
                groups[pos].batches.append(batch)
                batch = ListBatch()
            }
            batch.append(story, source: input, mask: langs.map { $0 != nil })
            groups[pos].batches.append(batch)
        }
        for id in priority {
            try Task.checkCancellation()
            if let story = byID.removeValue(forKey: id) { schedule(story) }
        }
        // Do not let an off-screen English backlog delay a visible Japanese
        // story, for example. The next phase gets its own language groups.
        keys.removeAll(keepingCapacity: true)
        for story in stories where byID[story.id] != nil {
            try Task.checkCancellation()
            schedule(story)
        }
        return groups
    }
}

extension LibraryData {
    @discardableResult
    mutating func applyList(_ results: [ListResult], choice: ListLanguage) -> Int {
        var written = 0
        for result in results {
            guard let i = stories.firstIndex(where: { $0.id == result.id }),
                  stories[i].listSource == result.source, stories[i].listCopy(choice) == nil,
                  result.source.count == result.output.count,
                  result.output.allSatisfy({ !$0.trimmed.isEmpty }) else { continue }
            stories[i].translations[choice.key] = result.output
            written += 1
        }
        return written
    }
}
