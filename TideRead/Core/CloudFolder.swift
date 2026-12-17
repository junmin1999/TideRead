import Foundation

enum CloudFailure: LocalizedError {
    case invalid, unavailable, waiting, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalid: return "同步文件损坏或版本不兼容，已暂停本轮合并。请检查专用文件夹。"
        case .unavailable: return "无法访问同步文件夹，请检查云盘或重新选择文件夹。"
        case .waiting: return "正在等待 iCloud 下载文件，稍后自动重试。"
        case .tooLarge: return "同步文件超过 32 MB，已暂停本轮合并。本机书库仍会保存。"
        }
    }
}

struct CloudLink: Codable, Sendable, Equatable {
    var bookmark: Data
    var name: String
    var writer = UUID()

    init(_ url: URL) throws {
        name = url.lastPathComponent
        #if canImport(Darwin)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // The distributed Mac app is not sandboxed. iOS persists the grant from Files.
        bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        bookmark = Data(url.path.utf8)
        #endif
    }

    func withFolder<T>(_ action: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { throw CloudFailure.unavailable }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        #else
        let url = URL(fileURLWithPath: String(decoding: bookmark, as: UTF8.self))
        #endif
        guard url.isFileURL, try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CloudFailure.unavailable
        }
        return try action(url)
    }
}

struct CloudPass: Sendable {
    var book: CloudBook
    var files: Int
    var wrote: Bool
    var isCloud: Bool
}

enum CloudFolder {
    static let limit = 32 * 1024 * 1024
    static func coordinated<T>(_ file: URL, write: Bool, _ body: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<T, Error>?
        if write {
            coordinator.coordinate(writingItemAt: file, options: .forReplacing, error: &error) { url in
                result = Result { try body(url) }
            }
        } else {
            coordinator.coordinate(readingItemAt: file, options: [], error: &error) { url in
                result = Result { try body(url) }
            }
        }
        if let error { throw error }
        guard let result else { throw CloudFailure.unavailable }
        return try result.get()
        #else
        return try body(file)
        #endif
    }

    static func read(_ url: URL) throws -> CloudBook {
        try coordinated(url, write: false) { file in
            let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey])
            guard info.isSymbolicLink != true, info.isRegularFile == true else { throw CloudFailure.invalid }
            guard (info.fileSize ?? 0) <= limit else { throw CloudFailure.tooLarge }
            let bytes = try Data(contentsOf: file)
            guard bytes.count <= limit else { throw CloudFailure.tooLarge }
            guard let book = try? JSONDecoder().decode(CloudBook.self, from: bytes) else { throw CloudFailure.invalid }
            try book.validate()
            return book
        }
    }

    // One writer per file, so simultaneous offline edits never replace the
    // other device's changes. No file owned by a peer is ever deleted.
    static func exchange(_ local: CloudBook, link: CloudLink) throws -> CloudPass {
        try link.withFolder { folder in
            let own = "TideRead-" + link.writer.uuidString + ".json"
            var written: CloudBook?
            var combined = local
            var count = 0
            let manager = FileManager.default
            let files = try coordinated(folder, write: false) {
                try manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
            }
            #if canImport(Darwin)
            var waiting = false
            #endif
            for file in files {
                let name = file.lastPathComponent
                #if canImport(Darwin)
                if name.hasPrefix(".TideRead-"), name.hasSuffix(".json.icloud") {
                    let original = folder.appendingPathComponent(String(name.dropFirst().dropLast(7)))
                    try? manager.startDownloadingUbiquitousItem(at: original)
                    waiting = true
                    continue
                }
                #endif
                guard name.hasPrefix("TideRead-"), name.hasSuffix(".json"),
                      UUID(uuidString: String(name.dropFirst(9).dropLast(5))) != nil else { continue }
                #if canImport(Darwin)
                if (try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus == .notDownloaded {
                    try? manager.startDownloadingUbiquitousItem(at: file)
                    waiting = true
                    continue
                }
                #endif
                let peer = try read(file)
                if name == own { written = peer }
                combined.join(peer)
                count += 1
            }
            #if canImport(Darwin)
            if waiting { throw CloudFailure.waiting }
            #endif
            try combined.validate()
            if written != combined {
                let bytes = try JSONEncoder().encode(combined)
                guard bytes.count <= limit else { throw CloudFailure.tooLarge }
                let file = folder.appendingPathComponent(own)
                try coordinated(file, write: true) { target in
                    try bytes.write(to: target, options: .atomic)
                }
            }
            #if canImport(Darwin)
            let verified = (try? folder.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
                || (try? folder.appendingPathComponent(own).resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
            #else
            let verified = false
            #endif
            return CloudPass(book: combined, files: count + (written == nil ? 1 : 0),
                             wrote: written != combined, isCloud: verified)
        }
    }
}
