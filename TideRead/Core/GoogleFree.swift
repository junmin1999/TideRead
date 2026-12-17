import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum FreeTranslationError: LocalizedError, Equatable {
    case restricted, unexpected, network, oversize, status(Int)
    var errorDescription: String? {
        switch self {
        case .restricted: return "Google 暂时限制了免密钥请求或要求验证。已停止请求，请稍后再试，或使用网页翻译。"
        case .unexpected: return "Google 未返回可用的完整译文。接口可能已变化，请改用网页翻译。"
        case .network: return "连接 Google 翻译失败，请检查网络或选择 Apple 翻译。"
        case .oversize: return "这一段超出了免密钥接口的长度限制。"
        case .status(let code): return "Google 翻译暂不可用（HTTP \(code)）。"
        }
    }
}

// Unofficial public translation endpoint. Never load a key or switch to a paid
// service. GET parameters include article text, so never log URLs or forward them.
struct GoogleFree: Sendable {
    let language: String
    static let maxBytes = 5600
    typealias Sender = @Sendable (URLRequest) async throws -> Download
    static func fetch(_ request: URLRequest) async throws -> Download {
        try await Transport.perform(request, followRedirects: false)
    }

    func request(_ text: String) throws -> URLRequest {
        let code = TranslationProvider.googleFree.language(language)
        var parts = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        parts.queryItems = [URLQueryItem(name: "client", value: "gtx"),
                            URLQueryItem(name: "sl", value: "auto"),
                            URLQueryItem(name: "tl", value: code),
                            URLQueryItem(name: "dt", value: "t"),
                            URLQueryItem(name: "dj", value: "1"),
                            URLQueryItem(name: "q", value: text)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard !text.trimmed.isEmpty, let url = parts.url, url.absoluteString.utf8.count <= Self.maxBytes else {
            throw FreeTranslationError.oversize
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = "GET"
        req.httpShouldHandleCookies = false
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    static func parse(_ bytes: Data, status: Int) throws -> String {
        switch status {
        case 200: break
        case 300..<400, 401, 403, 429: throw FreeTranslationError.restricted
        default: throw FreeTranslationError.status(status)
        }
        guard bytes.count < 1_048_576, let root = try? JSONSerialization.jsonObject(with: bytes) else {
            throw FreeTranslationError.unexpected
        }
        var segments = [String]()
        if let dict = root as? [String: Any], let rows = dict["sentences"] as? [[String: Any]] {
            for row in rows {
                if let text = row["trans"] as? String { segments.append(text) }
                else if row["orig"] != nil || (row["translit"] == nil && row["src_translit"] == nil) {
                    throw FreeTranslationError.unexpected
                }
            }
        } else if let result = root as? [Any], let rows = result.first as? [[Any]] {
            for row in rows {
                guard let text = row.first as? String else { throw FreeTranslationError.unexpected }
                segments.append(text)
            }
        } else { throw FreeTranslationError.unexpected }
        let result = segments.joined().trimmed
        guard !result.isEmpty else { throw FreeTranslationError.unexpected }
        return result
    }

    // Never discard paragraph boundaries. If a multi-line reply loses a line
    // break, request each distinct fragment separately instead of guessing.
    func translate(_ lines: [String], send: Sender = { try await Self.fetch($0) },
                   spacing: UInt64 = 650_000_000,
                   progress: @MainActor @Sendable (Double) -> Void = { _ in }) async throws -> [String] {
        try Task.checkCancellation()
        let plan = TranslationPlan(lines, limit: 510)
        let fragments = plan.fragments.map(\.text)
        var unique = [String]()
        var seen = Set<String>()
        for fragment in fragments where fragment.contains(where: \.isLetter) {
            if seen.insert(fragment).inserted { unique.append(fragment) }
        }
        var translations = [String: String]()
        var cursor = 0
        var sent = false
        var group = true
        while cursor < unique.count {
            try Task.checkCancellation()
            var end = cursor + 1
            var req = try request(unique[cursor])
            if group && !unique[cursor].contains(where: \.isNewline) {
                while end < min(cursor + 8, unique.count), !unique[end].contains(where: \.isNewline) {
                    let candidate = unique[cursor...end].joined(separator: "\n")
                    guard candidate.utf16.count <= 1800, let packed = try? request(candidate) else { break }
                    req = packed
                    end += 1
                }
            }
            if sent && spacing > 0 { try await Task.sleep(nanoseconds: spacing) }
            try Task.checkCancellation()
            sent = true
            let download: Download
            do { download = try await send(req) }
            catch {
                try Task.checkCancellation()
                throw FreeTranslationError.network
            }
            try Task.checkCancellation()
            let result = try Self.parse(download.data, status: download.response.statusCode)
            let values = end == cursor + 1 ? [result] :
                result.split(whereSeparator: \.isNewline).compactMap { String($0).trimmed.nonempty }
            if values.count != end - cursor {
                group = false
                continue
            }
            for (input, output) in zip(unique[cursor..<end], values) { translations[input] = output }
            cursor = end
            await progress(Double(cursor) / Double(unique.count))
        }
        try Task.checkCancellation()
        return try plan.render(fragments.map { translations[$0] ?? $0 }, language: language)
    }
}
