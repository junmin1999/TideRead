import Foundation
import Observation

@MainActor @Observable
final class ReaderStore {
    private(set) var data = LibraryData()
    private(set) var busy: Set<UUID> = []
    private(set) var locked = false
    var warning: String?
    private(set) var listRevision = 0
    @ObservationIgnored var listOwner: UUID?

    func saveList(_ results: [ListResult], choice: ListLanguage) {
        if data.applyList(results, choice: choice) > 0 { save() }
    }
    private(set) var syncing = false
    private(set) var lastCheck: Date?
    private(set) var syncFiles = 0
    private(set) var verifiedCloud = false
    var syncError: String?
    @ObservationIgnored private var pendingSync: Task<Void, Never>?
    @ObservationIgnored private var again = false
    let disk: Disk

    init(folder: URL? = nil, starter: Data? = nil) {
        let directory = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TideRead", isDirectory: true)
        disk = Disk(at: directory)
        do {
            let alreadyExists = FileManager.default.fileExists(atPath: disk.file.path)
            data = try disk.read {
                if let starter { return try .starter(starter) }
                if let file = Bundle.main.url(forResource: "Edition", withExtension: "json") {
                    return try .starter(Data(contentsOf: file))
                }
                return LibraryData()
            }
            if !alreadyExists { save() }
        } catch {
            locked = true
            warning = "本地数据无法读取，已停止写入，原文件仍保留在 \(disk.file.path)。\n\(error.localizedDescription)"
        }
    }

    var subscriptions: [Feed] { data.feeds.filter { !$0.isLocal } }
    var issues: [Feed] { data.feeds.filter { $0.issue != nil } }
    func feed(_ id: UUID) -> Feed? { data.feeds.first { $0.id == id } }
    func item(_ id: UUID?) -> Story? { data.stories.first { $0.id == id } }

    private func save() {
        guard !locked else { return }
        disk.save(data) { [weak self] message in
            Task { @MainActor in self?.warning = "未能保存到本机。\n\(message)" }
        }
    }

    func update(_ id: UUID, change: (inout Story) -> Void) {
        guard let i = data.stories.firstIndex(where: { $0.id == id }) else { return }
        let previous = data.stories[i]
        change(&data.stories[i])
        if data.cloud != nil {
            let item = data.stories[i]
            let source = feed(item.feedID)?.url.map(Address.key)
            data.cloud?.record(item, source: source, previous: previous)
            if previous.starred != item.starred || previous.read != item.read { scheduleSync() }
        }
        save()
    }

    func read(_ id: UUID) {
        if item(id)?.read == false { update(id) { $0.read = true } }
    }

    func markAll(_ ids: Set<UUID>) {
        var items = data.stories
        let keys = data.sourceKeys
        for i in items.indices where ids.contains(items[i].id) && !items[i].read {
            let old = items[i]
            items[i].read = true
            data.cloud?.record(items[i], source: keys[old.feedID], previous: old)
        }
        scheduleSync()
        data.stories = items
        save()
    }

    func cache(_ values: [String], for id: UUID, language: String, fullText: Bool, source: [String], provider: TranslationProvider = .apple) {
        guard source.count == values.count, item(id)?.units(fullText: fullText) == source else { return }
        update(id) { $0.translations[Story.slot(language, fullText: fullText, provider: provider)] = values }
    }

    func loadWebText(_ id: UUID) async throws {
        guard let item = item(id), let url = item.link else { throw ReaderError.noContent }
        let result = try await Client.article(url, longerThan: item.paragraphs.joined().count)
        try Task.checkCancellation()
        guard self.item(id)?.link == url else { return }
        update(id) { story in
            if story.full != result.lines {
                story.translations = story.translations.filter { !$0.key.hasSuffix(".web") }
            }
            story.full = result.lines
            story.webBlocks = result.formatting
            story.image = story.image ?? result.image
        }
    }

    func rename(_ id: UUID, to newName: String) {
        guard let i = data.feeds.firstIndex(where: { $0.id == id }), !newName.trimmed.isEmpty else { return }
        data.feeds[i].title = newName.trimmed.limited(180)
        data.feeds[i].renamed = true
        let changed = data.feeds[i]
        data.cloud?.edit(changed)
        scheduleSync()
        save()
    }

    func move(_ id: UUID, to folder: String?) {
        data.move(id, to: folder)
        if let f = feed(id) { data.cloud?.edit(f, moving: true) }
        scheduleSync()
        save()
    }

    func track(_ term: String) -> String? {
        let saved = data.track(term)
        if let saved { data.cloud?.topic(saved) }
        scheduleSync()
        save()
        return saved
    }

    func untrack(_ term: String) {
        data.topics?.removeAll { $0 == term }
        data.cloud?.topic(term, remove: true)
        scheduleSync()
        save()
    }

    func remove(_ id: UUID) {
        data.rememberRemoval(id)
        data.remove(id)
        scheduleSync()
        listRevision &+= 1
        save()
    }

    func add(_ input: String) async throws -> UUID {
        let u = try Address.fromInput(input)
        guard !data.addresses.contains(Address.key(u)) else { throw ReaderError.duplicate }
        let result = try await Client.load(Feed(title: u.host ?? input, url: u), allowDiscovery: true)
        try Task.checkCancellation()
        guard let url = result.feed.url, !data.addresses.contains(Address.key(url)) else { throw ReaderError.duplicate }
        data.feeds.append(result.feed)
        data.cloud?.subscribe(result.feed)
        data.restoreMarks()
        scheduleSync()
        listRevision &+= 1
        if let parsed = result.content { data.merge(parsed, into: result.feed.id); data.restoreMarks() }
        save()
        return result.feed.id
    }

    func importFeeds(_ feeds: [Feed]) -> [Feed] {
        var addresses = data.addresses
        let fresh = feeds.filter { feed in
            guard let url = feed.url else { return false }
            return addresses.insert(Address.key(url)).inserted
        }
        data.feeds.append(contentsOf: fresh)
        for f in fresh { data.cloud?.subscribe(f) }
        data.restoreMarks()
        scheduleSync()
        save()
        return fresh
    }

    func loadIfEmpty(_ id: UUID) async {
        guard let source = feed(id), !source.isLocal, !busy.contains(id),
              !data.stories.contains(where: { $0.feedID == id }) else { return }
        await refresh([source])
    }

    func refreshScope(_ scope: Scope) async {
        if let id = scope.feedID {
            if let source = feed(id) { await refresh([source]) }
        } else if case .folder(let name) = scope {
            await refresh(subscriptions.filter { $0.folder == name })
        } else { await refresh() }
    }

    func refresh(_ selection: [Feed]? = nil) async {
        let populated = Set(data.stories.map(\.feedID))
        var outstanding = Set<UUID>()
        let jobs = (selection ?? subscriptions).compactMap { candidate -> Feed? in
            guard var latest = feed(candidate.id), !latest.isLocal,
                  !busy.contains(latest.id), outstanding.insert(latest.id).inserted else { return nil }
            // A 304 cannot repopulate an empty list. Request the full feed.
            if !populated.contains(latest.id) {
                latest.etag = nil
                latest.lastModified = nil
            }
            return latest
        }
        guard !jobs.isEmpty else { return }
        busy.formUnion(outstanding)
        var received = false
        defer {
            busy.subtract(outstanding)
            if received { data.restoreMarks(); listRevision &+= 1 }
            save()
        }
        var it = jobs.makeIterator()
        await withTaskGroup(of: RefreshResult.self) { group in
            // Permit up to four concurrent requests, even for large OPML imports.
            func submit(_ feed: Feed) {
                group.addTask {
                    do { return try await Client.load(feed) }
                    catch {
                        var failed = feed
                        failed.issue = error.localizedDescription
                        return RefreshResult(feed: failed, content: nil)
                    }
                }
            }
            for _ in 0..<4 { if let entry = it.next() { submit(entry) } }
            while let result = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                if let next = it.next() { submit(next) }
                let id = result.feed.id
                outstanding.remove(id)
                busy.remove(id)
                guard let i = data.feeds.firstIndex(where: { $0.id == id }) else { continue }
                var fresh = result.feed
                fresh.folder = data.feeds[i].folder
                if data.feeds[i].renamed {
                    fresh.title = data.feeds[i].title
                    fresh.renamed = true
                }
                data.feeds[i] = fresh
                if let parsed = result.content { data.merge(parsed, into: id); received = true }
            }
        }
    }
}

extension ReaderStore {
    func enableSync(_ url: URL) async {
        guard !locked, !syncing else { return }
        syncError = nil
        syncing = true
        do {
            let link = try CloudLink(url)
            let snapshot = data
            let directory = disk.file.deletingLastPathComponent()
            try await Task.detached(priority: .utility) {
                try link.withFolder { _ in () }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let copy = directory.appendingPathComponent("before-sync-" + link.writer.uuidString + ".json")
                try JSONEncoder().encode(snapshot).write(to: copy, options: .atomic)
            }.value
            if data.cloud == nil { data.cloud = CloudBook.seed(data) }
            data.cloudLink = link
            lastCheck = nil
            syncFiles = 0
            save()
        } catch {
            syncError = "未能启用同步，请检查文件夹权限和本机剩余空间。"
            syncing = false
            return
        }
        syncing = false
        await syncNow()
    }

    func disconnect() {
        guard !syncing else { return }
        pendingSync?.cancel()
        data.cloudLink = nil
        data.cloud = nil
        lastCheck = nil
        syncFiles = 0
        syncError = nil
        save()
    }

    private func scheduleSync() {
        guard data.cloudLink != nil else { return }
        pendingSync?.cancel()
        pendingSync = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            await self?.syncNow()
        }
    }

    func syncNow(fetchNew: Bool = true) async {
        guard !locked, let link = data.cloudLink, let local = data.cloud else { return }
        guard !syncing else { again = true; return }
        syncing = true
        var fresh: [Feed] = []
        do {
            let pass = try await Task.detached(priority: .utility) {
                try CloudFolder.exchange(local, link: link)
            }.value
            // Changes made during file coordination are in data.cloud now.
            if pass.book != local {
                fresh = data.integrate(pass.book)
                listRevision &+= 1
                save()
            }
            if pass.book != data.cloud { again = true }
            verifiedCloud = pass.isCloud
            syncFiles = pass.files
            lastCheck = Date()
            syncError = nil
        } catch {
            syncError = (error as? CloudFailure)?.errorDescription ?? "同步暂停，请检查文件夹访问权限、网络和云盘空间。稍后会自动重试。"
        }
        syncing = false
        if again { again = false; scheduleSync() }
        if fetchNew && !fresh.isEmpty { await refresh(fresh) }
    }
}
