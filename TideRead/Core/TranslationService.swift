import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TranslationProvider: String, CaseIterable, Identifiable, Sendable {
    case apple, googleFree, google, bing
    var id: String { rawValue }
    var name: String {
        switch self {
        case .apple: return "Apple"
        case .googleFree: return "Google 免费"
        case .google: return "Google"
        case .bing: return "Bing"
        }
    }
    var service: String {
        switch self {
        case .apple: return "Apple 翻译"
        case .googleFree: return "Google 免费（非官方）"
        case .google: return "Google Cloud Translation"
        case .bing: return "Microsoft Azure Translator"
        }
    }
    var menuTitle: String {
        switch self {
        case .apple: return "Apple 翻译"
        case .googleFree: return "Google 免费（免密钥）"
        case .google: return "Google 官方 / 网页"
        case .bing: return "Bing 翻译 · 微软"
        }
    }
    var usesKey: Bool { self == .google || self == .bing }
    var credentialRevisionKey: String { "translator.keyVersion." + rawValue }
    var autoKey: String { self == .apple ? "automatic" : "translator.auto." + rawValue }

    func language(_ locale: String) -> String {
        (self == .google || self == .googleFree) && locale == "zh-Hans" ? "zh-CN" : locale
    }

    // Let the service's own page present the result. No API credentials go in a URL.
    func website(_ content: String, target: String) -> URL? {
        var c = URLComponents()
        c.scheme = "https"
        let destination = language(target)
        switch self {
        case .apple: return nil
        case .google, .googleFree:
            c.host = "translate.google.com"
            c.path = "/"
            c.queryItems = [URLQueryItem(name: "sl", value: "auto"),
                            URLQueryItem(name: "tl", value: destination),
                            URLQueryItem(name: "text", value: content),
                            URLQueryItem(name: "op", value: "translate")]
        case .bing:
            c.host = "www.bing.com"
            c.path = "/translator"
            c.queryItems = [URLQueryItem(name: "from", value: "auto-detect"),
                            URLQueryItem(name: "to", value: destination),
                            URLQueryItem(name: "text", value: content)]
        }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }
}

// Account for UTF-8 percent encoding (CJK, accented text and emoji). Keep every
// character, preferring paragraph and sentence boundaries when a page fills up.
struct WebPages: Sendable {
    let pages: [String]
    init(lines: [String]) {
        let input = lines.filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
        var result: [String] = []
        var start = input.startIndex
        while start < input.endIndex {
            var cursor = start
            var cut: String.Index?
            var spaces: String.Index?
            var size = 0
            var units = 0
            while cursor < input.endIndex {
                let ch = input[cursor]
                let cost = String(ch).utf8.reduce(0) { total, byte in
                    switch byte {
                    case 48...57, 65...90, 97...122, 45, 46, 95, 126: return total + 1
                    default: return total + 3
                    }
                }
                units += String(ch).utf16.count
                if (size + cost > 1800 || units > 990) && cursor != start { break }
                size += cost
                cursor = input.index(after: cursor)
                if size > 900 || units > 500 {
                    if ".?!。！？\n".contains(ch) { cut = cursor }
                    else if ch.isWhitespace { spaces = cursor }
                }
            }
            let end = cursor == input.endIndex ? cursor : cut ?? spaces ?? cursor
            result.append(String(input[start..<end]))
            start = end
        }
        pages = result.isEmpty ? [""] : result
    }
}

struct ServiceCredential: Codable, Sendable {
    let key: String
    let region: String
    init(key: String, region: String = "") throws {
        let value = key.trimmed
        let zone = region.trimmed.lowercased()
        guard !value.isEmpty, value.utf8.count <= 1024,
              value.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ServiceFailure.key }
        guard zone.utf8.count <= 64, zone.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
        else { throw ServiceFailure.region }
        self.key = value
        self.region = zone == "global" ? "" : zone
    }
}

enum ServiceFailure: LocalizedError, Equatable {
    case key, region, credentials, limit, connection, response, rejected(Int), storage, segment
    var errorDescription: String? {
        switch self {
        case .key: return "请填写有效的 API 密钥，检查中间是否有空格或换行。"
        case .region: return "请使用 Azure 显示的区域代码，例如 eastasia。全球资源可以留空。"
        case .credentials: return "无法验证密钥。请检查服务是否已启用、密钥权限和 Azure 区域。"
        case .limit: return "已达到服务限额或请求过于频繁，请检查用量或稍后重试。"
        case .connection: return "未能连接到翻译服务，请检查网络后重试。"
        case .response: return "服务未返回完整译文，已保留原文。"
        case .rejected(let status): return "服务返回 HTTP \(status)。请检查密钥、语言支持和服务状态。"
        case .storage: return "无法访问系统钥匙串。请解锁钥匙串或重新保存密钥。"
        case .segment: return "单个字符超出翻译服务的长度限制。"
        }
    }
}


struct CloudTranslation: Sendable {
    let provider: TranslationProvider
    let credential: ServiceCredential
    let language: String

    private struct GoogleReply: Decodable {
        struct Output: Decodable {
            struct Unit: Decodable { let translatedText: String }
            let translations: [Unit]
        }
        let data: Output
    }
    private struct MicrosoftReply: Decodable {
        struct Unit: Decodable { let text: String; let to: String }
        let translations: [Unit]
    }

    func request(for fragments: [String]) throws -> URLRequest {
        let target = provider.language(language)
        var request: URLRequest
        switch provider {
        case .apple, .googleFree: throw ServiceFailure.response
        case .google:
            request = URLRequest(url: URL(string: "https://translation.googleapis.com/language/translate/v2")!)
            request.setValue(credential.key, forHTTPHeaderField: "X-Goog-Api-Key")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "q": fragments, "format": "text", "target": target
            ])
        case .bing:
            var endpoint = URLComponents(string: "https://api.cognitive.microsofttranslator.com/translate")!
            endpoint.queryItems = [URLQueryItem(name: "api-version", value: "3.0"),
                                   URLQueryItem(name: "to", value: target)]
            guard let url = endpoint.url else { throw ServiceFailure.response }
            request = URLRequest(url: url)
            request.setValue(credential.key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
            if !credential.region.isEmpty {
                request.setValue(credential.region, forHTTPHeaderField: "Ocp-Apim-Subscription-Region")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: fragments.map { ["Text": $0] })
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func parse(_ bytes: Data, status: Int, count: Int) throws -> [String] {
        switch status {
        case 200: break
        case 401, 403: throw ServiceFailure.credentials
        case 429: throw ServiceFailure.limit
        default: throw ServiceFailure.rejected(status)
        }
        let output: [String]
        let decoder = JSONDecoder()
        switch provider {
        case .apple, .googleFree: throw ServiceFailure.response
        case .google:
            guard let response = try? decoder.decode(GoogleReply.self, from: bytes) else { throw ServiceFailure.response }
            output = response.data.translations.map(\.translatedText)
        case .bing:
            guard let response = try? decoder.decode([MicrosoftReply].self, from: bytes) else { throw ServiceFailure.response }
            let target = provider.language(language).lowercased()
            output = response.compactMap { item in
                item.translations.first { $0.to.lowercased() == target }?.text
            }
            guard output.count == response.count else { throw ServiceFailure.response }
        }
        guard output.count == count, output.allSatisfy({ !$0.trimmed.isEmpty }) else { throw ServiceFailure.response }
        return output
    }

    typealias SendRequest = @Sendable (URLRequest) async throws -> Download

    func translate(_ lines: [String],
                   send: SendRequest = { try await Transport.perform($0) },
                   progress: @MainActor @Sendable (Double) -> Void = { _ in }) async throws -> [String] {
        try Task.checkCancellation()
        let plan = TranslationPlan(lines)
        var output = plan.fragments.map(\.text)
        var batches = [[Int]]()
        var batch = [Int]()
        var length = 0
        for index in output.indices where output[index].contains(where: \.isLetter) {
            let cost = output[index].utf16.count
            guard cost <= 4000 else { throw ServiceFailure.segment }
            if batch.count == 48 || length + cost > 4000 {
                batches.append(batch)
                length = 0
                batch.removeAll(keepingCapacity: true)
            }
            batch.append(index)
            length += cost
        }
        if !batch.isEmpty { batches.append(batch) }
        for (number, indices) in batches.enumerated() {
            try Task.checkCancellation()
            let req = try request(for: indices.map { output[$0] })
            let response: Download
            do { response = try await send(req) }
            catch {
                try Task.checkCancellation()
                // Underlying errors may contain URLs, request headers or provider messages.
                throw ServiceFailure.connection
            }
            try Task.checkCancellation()
            let results = try parse(response.data, status: response.response.statusCode, count: indices.count)
            for (i, result) in zip(indices, results) { output[i] = result }
            await progress(Double(number + 1) / Double(batches.count))
        }
        try Task.checkCancellation()
        return try plan.render(output, language: language)
    }
}
