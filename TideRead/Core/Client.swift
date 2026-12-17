import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Download: @unchecked Sendable {
    var response: HTTPURLResponse
    var data: Data
}

// Keep one ephemeral session. The serial delegate queue owns each response buffer.
// Only registration, lookup and removal of task IDs cross queues.
final class Transport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let delegate = Transport()
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 35
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
    }()

    private final class ResponseState {
        var bytes = Data()
        var failure: Error?
        let allowRedirects: Bool
        let completion: CheckedContinuation<Download, Error>
        init(_ completion: CheckedContinuation<Download, Error>, allowRedirects: Bool) {
            self.completion = completion
            self.allowRedirects = allowRedirects
        }
    }
    private final class StopToken: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDataTask?
        private var cancelled = false
        func start(_ work: URLSessionDataTask) {
            lock.lock()
            task = work
            let abort = cancelled
            lock.unlock()
            if abort { work.cancel() }
            work.resume()
        }
        func cancel() {
            lock.lock()
            cancelled = true
            let work = task
            lock.unlock()
            work?.cancel()
        }
    }

    private let limit = 8 * 1024 * 1024
    private var pending: [Int: ResponseState] = [:]
    private let lock = NSLock()

    private func register(_ state: ResponseState, for task: URLSessionTask) {
        lock.lock()
        pending[task.taskIdentifier] = state
        lock.unlock()
    }
    private func state(_ task: URLSessionTask, finish: Bool = false) -> ResponseState? {
        lock.lock()
        defer { lock.unlock() }
        if finish { return pending.removeValue(forKey: task.taskIdentifier) }
        return pending[task.taskIdentifier]
    }

    static func perform(_ request: URLRequest, followRedirects: Bool = true) async throws -> Download {
        let token = StopToken()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let work = session.dataTask(with: request)
                delegate.register(ResponseState(continuation, allowRedirects: followRedirects && request.httpMethod == "GET"), for: work)
                token.start(work)
            }
        }, onCancel: { token.cancel() })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Only feed/page GET requests may redirect. A translation POST must never
        // forward credentials or article data, even for a 307 or 308.
        guard state(task)?.allowRedirects == true else {
            completionHandler(nil)
            return
        }
        guard let url = Address.web(request.url?.absoluteString),
              !(response.url?.scheme == "https" && url.scheme != "https") else {
            state(task)?.failure = ReaderError.insecure
            completionHandler(nil)
            return
        }
        var next = request
        if response.url?.host != url.host {
            next.setValue(nil, forHTTPHeaderField: "If-None-Match")
            next.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > Int64(limit), (response as? HTTPURLResponse)?.statusCode != 304 {
            state(dataTask)?.failure = ReaderError.tooLarge
            completionHandler(.cancel)
        } else { completionHandler(.allow) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = state(dataTask) else { return }
        guard job.bytes.count + data.count <= limit else {
            job.failure = ReaderError.tooLarge
            dataTask.cancel()
            return
        }
        job.bytes.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let job = state(task, finish: true) else { return }
        if let error = job.failure ?? error { job.completion.resume(throwing: error) }
        else if let http = task.response as? HTTPURLResponse {
            job.completion.resume(returning: Download(response: http, data: job.bytes))
        } else { job.completion.resume(throwing: URLError(.badServerResponse)) }
    }
}

struct RefreshResult: Sendable {
    let feed: Feed
    let content: ParsedFeed?
}

enum Client {
    static func download(_ url: URL, feed: Feed? = nil) async throws -> Download {
        try Task.checkCancellation()
        guard Address.web(url.absoluteString) != nil else { throw ReaderError.badAddress }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("TideRead/1.8 (RSS Reader)", forHTTPHeaderField: "User-Agent")
        if let feed {
            request.setValue("application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, text/html;q=0.8, */*;q=0.3", forHTTPHeaderField: "Accept")
            request.setValue(feed.etag, forHTTPHeaderField: "If-None-Match")
            request.setValue(feed.lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        let result = try await Transport.perform(request)
        try Task.checkCancellation()
        let code = result.response.statusCode
        guard (200...299).contains(code) || (code == 304 && feed != nil) else { throw ReaderError.http(code) }
        return result
    }

    static func load(_ feed: Feed, allowDiscovery: Bool = false) async throws -> RefreshResult {
        guard let url = feed.url else { throw ReaderError.badAddress }
        let result = try await download(url, feed: feed)
        let http = result.response
        var fresh = feed
        fresh.checked = Date()
        fresh.issue = nil
        if http.statusCode == 304 { return RefreshResult(feed: fresh, content: nil) }
        let base = http.url ?? url
        do {
            let parsed = try FeedParser.parse(result.data, base: base, feedID: feed.id)
            fresh.lastModified = http.value(forHTTPHeaderField: "Last-Modified")
            fresh.etag = http.value(forHTTPHeaderField: "ETag")
            if !fresh.renamed { fresh.title = parsed.title }
            fresh.site = parsed.site ?? fresh.site
            return RefreshResult(feed: fresh, content: parsed)
        } catch ReaderError.noFeed {
            if allowDiscovery, let discovered = Readable.discovery(result.data, base: base),
               Address.key(discovered) != Address.key(url) {
                var other = feed
                other.url = discovered
                other.site = base
                return try await load(other)
            }
            throw ReaderError.noFeed
        }
    }

    static func article(_ url: URL, longerThan length: Int) async throws -> Readable {
        let output = try await download(url)
        if let mime = output.response.mimeType, !mime.contains("html") { throw ReaderError.noContent }
        return try Readable.page(output.data, base: output.response.url ?? url, minimum: length)
    }
}

struct FeedChoice: Identifiable, Codable {
    let name: String
    let url: String
    let topic: String
    let symbol: String
    var id: String { url }

    static let options = [
        FeedChoice(name: "少数派", url: "https://sspai.com/feed", topic: "中文 · 数字生活", symbol: "bolt.fill"),
        FeedChoice(name: "Apple Newsroom", url: "https://www.apple.com/newsroom/rss-feed.rss", topic: "英文 · Apple 动态", symbol: "apple.logo"),
        FeedChoice(name: "RealGM Basketball", url: "https://basketball.realgm.com/rss/wiretap/15/0.xml", topic: "英文 · 篮球快讯", symbol: "basketball.fill"),
        FeedChoice(name: "NASA", url: "https://www.nasa.gov/feed/", topic: "英文 · 太空与科学", symbol: "moon.stars.fill"),
        FeedChoice(name: "The Verge", url: "https://www.theverge.com/rss/index.xml", topic: "英文 · 科技", symbol: "triangle.fill"),
        FeedChoice(name: "理想生活实验室", url: "https://www.toodaylab.com/feed", topic: "中文 · 设计与生活", symbol: "lamp.desk.fill"),
        FeedChoice(name: "IT之家", url: "https://www.ithome.com/rss/", topic: "中文 · 科技资讯", symbol: "desktopcomputer"),
        FeedChoice(name: "Hacker News", url: "https://hnrss.org/frontpage", topic: "英文 · 开发者社区", symbol: "chevron.left.forwardslash.chevron.right"),
        FeedChoice(name: "Swift.org", url: "https://www.swift.org/atom.xml", topic: "英文 · Swift 开发", symbol: "swift"),
        FeedChoice(name: "V2EX", url: "https://www.v2ex.com/index.xml", topic: "中文 · 创意工作者社区", symbol: "bubble.left.and.bubble.right.fill"),
        FeedChoice(name: "Daring Fireball", url: "https://daringfireball.net/feeds/json", topic: "英文 · 科技评论", symbol: "asterisk")
    ]
}
