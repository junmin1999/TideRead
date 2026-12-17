import Foundation

// Disk writes for a library run in submission order. Skip superseded snapshots and
// keep the previous file intact if encoding, disk space or an atomic rename fails.
final class Disk: @unchecked Sendable {
    let file: URL
    private let queue = DispatchQueue(label: "app.tideread.save", qos: .utility)
    private let lock = NSLock()
    private var revision: UInt64 = 0
    init(at folder: URL) { file = folder.appendingPathComponent("articles-v1.json") }

    func read(initial: () throws -> LibraryData) throws -> LibraryData {
        if !FileManager.default.fileExists(atPath: file.path) { return try initial() }
        return try JSONDecoder().decode(LibraryData.self, from: Data(contentsOf: file))
    }

    func save(_ data: LibraryData, onError: @escaping @Sendable (String) -> Void) {
        lock.lock()
        revision &+= 1
        let order = revision
        lock.unlock()
        queue.async { [self] in
            lock.lock()
            let skip = order != revision
            lock.unlock()
            if skip { return }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let bytes = try JSONEncoder().encode(data)
                try bytes.write(to: file, options: .atomic)
            } catch { onError(error.localizedDescription) }
        }
    }

    func flush() { queue.sync {} }
}
