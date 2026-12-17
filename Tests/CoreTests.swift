import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct CoreTests {
    @MainActor
    static func main() async throws {
        var checks = 0
        func check(_ passed: Bool, _ message: String) {
            precondition(passed, message)
            checks += 1
        }
        let url = URL(string: "https://example.org/news/feed")!
        let feed = Feed(title: "未命名", url: url)
        let now = Date(timeIntervalSince1970: 1_735_689_600)
        func parse(_ xml: String) throws -> ParsedFeed {
            try FeedParser.parse(Data(xml.utf8), base: url, feedID: feed.id, now: now)
        }
        let rss = """
        <rss version="2.0" xmlns:content="urn:content" xmlns:dc="urn:dc"><channel>
        <title>海岸 &amp; 灯塔</title><link>https://example.org/</link>
        <item><title>Rain &amp;amp; sun</title><guid>11</guid><link>/p</link>
        <pubDate>Wed, 01 Jan 2025 00:00:00 GMT</pubDate><dc:creator>Alice</dc:creator>
        <description>短摘要</description><content:encoded><![CDATA[<p>长正文 &amp; 光</p>
        <img src="/lake.jpg"><script>alert('bad')</script><p>第二段</p>]]></content:encoded></item>
        <item><guid>11</guid><title>重复项</title></item><item><title>无日期</title><link>javascript:alert(1)</link></item>
        </channel></rss>
        """
        let set = try parse(rss)
        check(set.title == "海岸 & 灯塔", "Channel name")
        check(set.items.count == 2, "Duplicate GUID")
        let story = set.items[0]
        check(story.title == "Rain & sun", "HTML entities")
        check(story.date == now, "RFC 822")
        check(story.link?.absoluteString == "https://example.org/p", "Relative URL")
        check(story.author == "Alice", "dc:creator")
        check(story.paragraphs == ["长正文 & 光", "第二段"], "Full RSS over summary")
        check(story.image?.absoluteString == "https://example.org/lake.jpg", "Image")
        check(set.items[1].link == nil, "Disallowed link")
        let atom = try parse("""
        <feed xmlns="http://www.w3.org/2005/Atom" xml:base="https://example.net/">
        <title>Atom</title><entry><id>abc</id><author><name>Bob</name></author>
        <link rel="self" href="item.xml"/><link href="story"/><title>Title</title>
        <updated>2025-01-01T08:00:00.000+08:00</updated>
        <link rel="enclosure" type="image/png" href="/photo.png"/>
        <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Hello, <b>reader</b>.</p><p>Hi</p></div></content>
        </entry></feed>
        """)
        let a = atom.items[0]
        check(a.author == "Bob" && a.date == now, "Atom author and ISO time")
        check(a.link?.absoluteString == "https://example.net/story", "Atom alternate")
        check(a.image?.lastPathComponent == "photo.png", "Atom image")
        check(a.paragraphs == ["Hello, reader.", "Hi"], "XHTML paragraphs")
        let rdf = try parse("""
        <rdf:RDF xmlns:rdf="urn:rdf"><channel><title>RDF</title></channel>
        <item><title>One</title><description>Foxtrot</description></item></rdf:RDF>
        """)
        check(rdf.items.first?.title == "One", "RSS 1")
        let json = try parse("""
        {"version":"https://jsonfeed.org/version/1.1","title":"J","items":[{"id":"a","content_html":"<p>A</p><p>B</p>","authors":[{"name":"Mo"}]}]}
        """)
        check(json.items[0].author == "Mo" && json.items[0].paragraphs == ["A","B"], "JSON Feed")
        check((try? parse("<html><title>A</title></html>")) == nil, "Not a feed")
        check((try? parse("<!DOCTYPE rss [<!ENTITY x 'hello'>]><rss><channel><title>&x;</title></channel></rss>")) == nil, "DTD")
        check(Address.web("file:///etc/hosts") == nil && Address.web("https://foo:bar@example.com") == nil, "Invalid address")
        check(try Address.fromInput("example.org/news/feed") == url, "Scheme normalization")
        do {
            let real = "https://basketball.realgm.com/rss/wiretap/15/0.xml"
            let link = URL(string: real)!
            let feed = Feed(title: "篮球新闻", url: link)
            let input = SubscriptionInput(" \t" + real + "\n", feeds: [])
            check(input == .add(link) && input.button == "订阅", "RealGM entry and paste trimming")
            let existing = SubscriptionInput(real, feeds: [feed])
            check(existing == .open(feed.id, "篮球新闻") && existing.button == "打开", "Open existing source from action")
            check(SubscriptionInput("basketball.realgm.com/rss/wiretap/15/0.xml", feeds: [feed]) == existing, "Bare host opens existing source")
            check(SubscriptionInput("feed://basketball.realgm.com/rss/wiretap/15/0.xml", feeds: [feed]) == existing, "RSS scheme paste")
            check(SubscriptionInput(real+"#story", feeds: [feed]) == existing, "Deduplicate with a fragment")
            check(SubscriptionInput("\n   ", feeds: [feed]) == .empty, "Empty field disables submission")
            check(SubscriptionInput(real+"\nhttps://example.org/feed", feeds: []) == .invalid, "Reject multi-address input")
            check(SubscriptionInput("not a url", feeds: []) == .invalid, "Invalid entry gives feedback")
            check(SubscriptionInput("file:///tmp/feed.xml", feeds: []) == .invalid, "Reject local URLs")
            let query = real + "?lang=en&token=" + String(repeating: "a", count: 600)
            check(SubscriptionInput(query, feeds: [feed]) == .add(URL(string: query)!), "Long address is never truncated")
            check(FeedChoice.options.contains { $0.url == real }, "RealGM recommendation")
            check(FeedChoice.options.allSatisfy { SubscriptionInput($0.url, feeds: []) == .add(URL(string: $0.url)!) }, "Recommendation URLs match direct input")
            check(Set(FeedChoice.options.map(\.id)).count == FeedChoice.options.count, "Unique recommendations")
        }
        let html = Data("""
        <html><head><link rel="alternate" href="/feed.xml" type="application/rss+xml"></head>
        <body><nav>Ignore me</nav><article><p>\(String(repeating: "Some long text. ",count: 20))</p>
        <script>window.foo=1</script><p>Last paragraph.</p><footer>Footer</footer></article></body></html>
        """.utf8)
        check(Readable.discovery(html, base: url)?.absoluteString == "https://example.org/feed.xml", "Feed discovery")
        let web = try Readable.page(html, base: url, minimum: 70)
        check(web.lines.count == 2 && web.lines.last == "Last paragraph.", "Article extraction")
        check((try? Readable.page(html, base: url, minimum: 1000)) == nil, "Prefer existing content")
        let extra = Data(("""
        <html><body><div>\(String(repeating: "Global Navigation ", count: 110))</div>
        <article><p hidden>hidden</p><p>\(String(repeating: "This is the real story. ", count: 9))</p>
        <p>Last line.</p><h2>Most Popular</h2><p>unrelated</p></article></body></html>
        """).utf8)
        let clean = try Readable.page(extra, base: url, minimum: 80)
        check(clean.lines.count == 2 && clean.lines.last == "Last line.", "Skip related, navigation and hidden content")
        check((try? Readable.page(extra, base: url, minimum: 350)) == nil, "Never pad a short article with navigation")
        let opml = Data("""
        <opml><body><outline text="A"><outline text="A &amp; B" xmlUrl="https://example.org/news/feed?a=1&amp;b=2"/></outline>
        <outline xmlUrl="https://example.org/news/feed?a=1&amp;b=2"/><outline xmlUrl="javascript:foo"/></body></opml>
        """.utf8)
        let sources = try OPML.read(opml)
        check(sources.count == 1 && sources.first?.title == "A & B", "Nested OPML, deduplication")
        let restored = try OPML.read(OPML.export(sources))
        check(restored[0].title == sources[0].title && restored[0].url == sources[0].url, "OPML round trip")
        let plan = TranslationPlan(["A title",String(repeating:"Green field. ",count:300), "A last sentence."], limit: 82)
        check(plan.fragments.count > 40 && plan.fragments.allSatisfy { $0.text.count <= 82 }, "Long input")
        let translated = try plan.render(plan.fragments.map(\.text), language: "en")
        check(translated == plan.lines.map(\.trimmed), "Paragraph alignment")
        check((try? plan.render([], language: "zh-Hans")) == nil, "Reject partial translation")

        let marker = "C++ / R&D? # + = % 波浪 🌊\n"
        let longLines = [marker, String(repeating: "TideRead 你好。 🚀 ", count: 900), String(repeating: "A", count: 9120)]
        let pages = WebPages(lines: longLines).pages
        check(pages.count > 5 && pages.joined() == longLines.joined(separator: "\n\n"), "Web page reassembly")
        check(TranslationProvider.apple.website(marker, target: "en") == nil, "Apple stays local")
        check(TranslationProvider.apple.autoKey == "automatic" && TranslationProvider.bing.autoKey != "automatic"
              && TranslationProvider.google.autoKey != TranslationProvider.bing.autoKey, "No inherited cloud opt-in")
        check((try? ServiceCredential(key: "X\nSpoof")) == nil, "Bad key")
        check((try? ServiceCredential(key: "dummy", region: "x\r\ny")) == nil, "Bad region")
        let dummy = try ServiceCredential(key: " unit-test-only ", region: " EastAsia ")
        check(dummy.region == "eastasia" && dummy.key == "unit-test-only", "Trimmed configuration")
        let global = try ServiceCredential(key: "unit-test-only", region: "Global")
        let query = try CloudTranslation(provider: .bing, credential: global, language: "de").request(for: [marker])
        check(query.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Region") == nil
              && query.url?.query?.contains("to=de") == true, "Global Microsoft translation")
        for provider in [TranslationProvider.google, .bing] {
            let google = provider == .google
            let code = google ? "zh-CN" : "zh-Hans"
            check(provider.language("zh-Hans") == code && provider.language("ja") == "ja", "Target language")
            let validPages = pages.allSatisfy { piece in
                guard let address = provider.website(piece, target: "zh-Hans"),
                      address.absoluteString.utf8.count < 2048,
                      let params = URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems else { return false }
                return address.scheme == "https" && address.host == (google ? "translate.google.com" : "www.bing.com")
                    && params.first(where: { $0.name == "text" })?.value == piece
                    && !address.absoluteString.contains("+")
                    && params.contains(URLQueryItem(name: google ? "tl" : "to", value: code))
            }
            check(validPages, "Web URL encoding and length")
            let engine = CloudTranslation(provider: provider, credential: dummy, language: "zh-Hans")
            let request = try engine.request(for: [marker, "apple"])
            let endpoint = request.url!
            check(endpoint.host == (google ? "translation.googleapis.com" : "api.cognitive.microsofttranslator.com")
                  && endpoint.scheme == "https" && request.httpMethod == "POST" && !request.httpShouldHandleCookies, "Provider HTTPS endpoint")
            check(!endpoint.absoluteString.contains(dummy.key) && !endpoint.absoluteString.contains("apple")
                  && !String(decoding: request.httpBody!, as: UTF8.self).contains(dummy.key), "Request privacy")
            let valid = Data((google
                ? #"{"data":{"translations":[{"translatedText":"汐读"},{"translatedText":"晴朗 & 平静"}]}}"#
                : #"[{"translations":[{"to":"zh-Hans","text":"汐读"}]},{"translations":[{"to":"zh-Hans","text":"晴朗 & 平静"}]}]"#).utf8)
            check(try engine.parse(valid, status: 200, count: 2) == ["汐读", "晴朗 & 平静"], "Ordered response")
            check((try? engine.parse(valid, status: 200, count: 3)) == nil, "Reject missing segments")
            check((try? engine.parse(Data("{".utf8), status: 200, count: 1)) == nil, "Reject malformed response")
            for (status, reason) in [(403, ServiceFailure.credentials), (429, .limit), (503, .rejected(503))] {
                do {
                    _ = try engine.parse(valid, status: status, count: 2)
                    fatalError("HTTP failure accepted")
                } catch let error as ServiceFailure { check(error == reason, "Service status") }
            }
            let cancelled = Task {
                try await engine.translate(["Hello"], send: { _ in
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    throw ServiceFailure.connection
                })
            }
            cancelled.cancel()
            do { _ = try await cancelled.value; fatalError("Cancel") }
            catch is CancellationError { check(true, "Cancelled request") }
        }
        let noLetters = try await CloudTranslation(provider: .bing, credential: dummy, language: "fr")
            .translate(["123", "…"], send: { _ in fatalError("Unnecessary paid request") })
        check(noLetters == ["123", "…"], "Non-word fragments")

        let free = GoogleFree(language: "zh-Hans")
        let req = try free.request(marker)
        let comps = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
        let options = Dictionary(uniqueKeysWithValues: comps.queryItems!.map { ($0.name, $0.value ?? "") })
        check(req.httpMethod == "GET" && comps.scheme == "https" && comps.host == "translate.googleapis.com"
              && comps.path == "/translate_a/single", "Free translation host")
        check(options == ["sl":"auto","tl":"zh-CN","client":"gtx","dt":"t","dj":"1","q":marker], "Free query")
        check(!req.httpShouldHandleCookies && !req.url!.absoluteString.contains("+") &&
              req.value(forHTTPHeaderField: "X-Goog-Api-Key") == nil && req.value(forHTTPHeaderField: "Authorization") == nil,
              "Free translation without credentials")
        check(!TranslationProvider.googleFree.usesKey && TranslationProvider.googleFree.autoKey != TranslationProvider.google.autoKey, "Keyless opt-in")
        check((try? CloudTranslation(provider: .googleFree, credential: dummy, language: "de").request(for: ["x"])) == nil, "No paid fallback")
        check(TranslationProvider.googleFree.website("text", target: "zh-Hans")?.host == "translate.google.com", "Manual website option")
        let object = Data(#"{"sentences":[{"trans":"春天。","orig":"Spring."},{"trans":"\n湖水。","orig":"Lake."}],"src":"en"}"#.utf8)
        let array = Data(#"[[["你好","Hello",null,null,3],["。","."]],null,"en"]"#.utf8)
        check(try GoogleFree.parse(object, status: 200) == "春天。\n湖水。", "Dictionary format")
        check(try GoogleFree.parse(array, status: 200) == "你好。", "Array format")
        for status in [302,403,429] {
            do { _ = try GoogleFree.parse(object, status: status); fatalError("Expected rejection") }
            catch let error as FreeTranslationError { check(error == .restricted, "Request restriction") }
        }
        for input in ["<html>verify</html>", "{}", #"{"sentences":[{"trans":"A"},{"orig":"B"}]}"#, "[[]]"] {
            check((try? GoogleFree.parse(Data(input.utf8), status: 200)) == nil, "Invalid or partial response")
        }
        let numericOnly = try await free.translate(["123", "…"], send: { _ in fatalError("No web request necessary") })
        check(numericOnly == ["123","…"], "Keep punctuation")
        let aborted = Task {
            try await free.translate(["Test"], send: { _ in
                try await Task.sleep(nanoseconds: 1_000_000_000)
                throw FreeTranslationError.network
            })
        }
        aborted.cancel()
        do { _ = try await aborted.value; fatalError("Cancel") }
        catch is CancellationError { check(true, "Free translation cancelled") }

        var lib = LibraryData(feeds: [feed])
        lib.merge(set, into: feed.id)
        lib.stories[0].read = true
        lib.stories[0].starred = true
        lib.stories[0].translations["en.feed"] = ["Title","Paragraph","Another"]
        let stable = lib.stories[0].id
        lib.merge(set, into: feed.id)
        check(lib.stories.count == 2 && lib.stories[0].id == stable && lib.stories[0].read && lib.stories[0].starred, "Merge")
        check(lib.stories[0].cached("en", fullText: false) != nil, "Preserve translation")
        check(lib.matching(.unread, query: "").count == 1, "Unread")
        check(lib.matching(.starred, query: "another").count == 1, "Search translation")
        var revision = set
        revision.items[0].paragraphs = ["New"]
        lib.merge(revision, into: feed.id)
        check(lib.stories[0].translations.isEmpty && lib.stories[0].starred, "Invalidate stale translation")
        lib.remove(feed.id)
        check(lib.stories.count == 1 && lib.stories[0].starred, "Preserve favorite on unsubscribe")

        do {
            let a = Feed(title: "同名", url: url)
            let b = Feed(title: "同名", url: URL(string: "https://example.org/b"))
            let empty = Feed(title: "空源", url: nil)
            let first = Story(feedID: a.id, key: "shared", title: "文章", link: nil, date: now, paragraphs: ["月光"])
            var second = Story(feedID: a.id, key: "2", title: "蓝色", link: nil, date: now, paragraphs: ["湖水"])
            second.starred = true
            let third = Story(feedID: b.id, key: "shared", title: "文章", link: nil, date: now, paragraphs: ["森林"])
            var data = LibraryData(feeds: [a, b, empty], stories: [first, third, second])
            var nav = ReaderNavigation()
            check(nav.scope == .all && nav.rows(in: data).count == 3, "All articles")
            check(nav.switchTo(.feed(a.id), in: data), "Open source")
            let old = nav.generation
            check(nav.rows(in: data).map(\.id) == [first.id, second.id], "Match source by ID")
            check(nav.detail(in: nav.rows(in: data), wide: true)?.id == first.id, "First row preview")
            check(nav.detail(in: nav.rows(in: data, newestFirst: false), wide: true)?.id == second.id, "Preview respects sort")
            check(nav.detail(in: nav.rows(in: data), wide: false) == nil, "Phone stays in article list")
            check(nav.selected == nil && !data.stories[0].read, "Preview is passive")
            check(!nav.open(third.id, from: old, in: data), "Reject item from other feed")
            check(nav.open(second.id, from: old, in: data), "Explicit open")
            check(nav.detail(in: nav.rows(in: data), wide: false)?.id == second.id, "Phone opens selected story")
            nav.search("月光", from: old, in: data)
            check(nav.selected == nil && nav.rows(in: data).count == 1, "Remove excluded selection")
            check(!nav.open(second.id, from: old, in: data), "Reject hidden article")
            nav.switchTo(.feed(b.id), in: data)
            check(nav.query.isEmpty && nav.selected == nil, "Clear search on switch")
            check(nav.detail(in: nav.rows(in: data), wide: true)?.id == third.id, "Duplicate GUID does not leak")
            nav.switchTo(.feed(a.id), in: data)
            nav.search("stale", from: old, in: data)
            check(!nav.open(first.id, from: old, in: data) && nav.query.isEmpty, "A-B-A ignores stale events")
            check(nav.detail(in: nav.rows(in: data), wide: true)?.id == second.id, "Remember last open story")
            check(!nav.switchTo(.feed(a.id), in: data) && nav.generation != old, "Idempotent repeat")
            check(nav.switchTo(.feed(a.id), in: data, force: true), "Open via manage subscriptions")
            nav.search("missing", from: nav.generation, in: data)
            check(nav.rows(in: data).isEmpty && nav.detail(in: nav.rows(in: data), wide: true) == nil, "Search cannot retain preview")
            check(nav.switchTo(.feed(a.id), in: data) && nav.query.isEmpty, "Clear search on reselect")
            nav.switchTo(.feed(empty.id), in: data)
            check(nav.rows(in: data).isEmpty && nav.detail(in: [], wide: true) == nil, "Empty feed clears detail")
            check(!nav.switchTo(.feed(UUID()), in: data) && nav.scope == .feed(empty.id), "Ignore deleted row")
            nav.switchTo(.unread, in: data)
            nav.open(first.id, from: nav.generation, in: data)
            data.stories[0].read = true
            nav.reconcile(data)
            check(nav.selected == first.id && nav.rows(in: data).count == 3, "Keep opened unread story")
            nav.closeArticle()
            check(nav.rows(in: data).count == 2, "Back excludes read article")
            nav.switchTo(.starred, in: data)
            nav.open(second.id, from: nav.generation, in: data)
            data.stories[2].starred = false
            nav.reconcile(data)
            check(nav.selected == nil && nav.rows(in: data).isEmpty, "Unstar closes selection")
            let rapid = (0..<200).allSatisfy { i in
                let feed = i.isMultiple(of: 2) ? a : b
                let token = nav.generation
                nav.switchTo(.feed(feed.id), in: data)
                let rows = nav.rows(in: data)
                guard let preview = nav.detail(in: rows, wide: true), preview.feedID == feed.id else { return false }
                return !nav.open(preview.id, from: token, in: data) && nav.open(preview.id, from: nav.generation, in: data)
            }
            check(rapid, "200 rapid switches")
            data.stories.removeAll { $0.feedID == b.id }
            nav.reconcile(data)
            check(nav.selected == nil && nav.scope == .feed(b.id), "Pruned story")
            data.feeds.removeAll { $0.id == b.id }
            nav.reconcile(data)
            check(nav.scope == .all && nav.selected == nil, "Removing active source returns to all")
        }

        do {
            let nested = Data("""
            <opml><body><outline text="Science &amp; Nature"><outline text="Water">
              <outline title="River" xmlUrl="https://example.org/items"/>
            </outline></outline><outline title="Atlas" xmlUrl="https://example.org/map"/></body></opml>
            """.utf8)
            let feeds = try OPML.read(nested)
            let a = feeds[0], b = feeds[1]
            check(sources.first?.folder == "A" && restored.first?.folder == "A", "Keep OPML folder")
            check(a.folder == "Science & Nature / Water" && b.folder == nil, "Nested OPML paths and unfiled sources")
            let roundTrip = try OPML.read(OPML.export(feeds))
            check(roundTrip.count == 2 && roundTrip.first(where: { $0.url == a.url })?.folder == a.folder, "OPML path escaping")
            var one = Story(feedID: a.id, key: "1", title: "Maps", link: nil, date: now, paragraphs: ["地表水变化"])
            let two = Story(feedID: a.id, key: "2", title: "Lake", link: nil, date: now, paragraphs: [])
            var three = Story(feedID: b.id, key: "3", title: "Land", link: nil, date: now, paragraphs: ["模型"])
            three.full = ["地表水储量"]
            one.translations = ["zh-Hans.feed": ["地图","流域"]]
            var data = LibraryData(feeds: feeds, stories: [one, two, three])
            let oldBytes = try JSONEncoder().encode(LibraryData(feeds: [b], stories: [three]))
            let old = try JSONDecoder().decode(LibraryData.self, from: oldBytes)
            check(old.topics == nil && old.folders.isEmpty && old.stories.first?.id == three.id, "Read library without new fields")
            data.move(a.id, to: "  自然    地理  ")
            data.move(b.id, to: "自然 地理")
            check(data.folders == ["自然 地理"], "Merge folder by normalized name")
            var nav = ReaderNavigation()
            check(nav.detail(in: nav.rows(in: data), wide: true)?.id == one.id && nav.selected == nil, "Wide launch offers passive preview")
            check(nav.switchTo(.folder("自然 地理"), in: data) && nav.rows(in: data).count == 3, "Read folder")
            check(nav.detail(in: nav.rows(in: data), wide: true)?.id == one.id, "Folder preview")
            check(nav.nextUnread(in: nav.rows(in: data)) == one.id, "Next unread from preview")
            nav.open(two.id, from: nav.generation, in: data)
            check(nav.nextUnread(in: nav.rows(in: data)) == three.id, "Move forward to next unread")
            nav.open(three.id, from: nav.generation, in: data)
            check(nav.nextUnread(in: nav.rows(in: data)) == one.id, "Wrap around unread")
            data.stories[2].read = true
            let token = nav.generation
            nav.toggleUnread(in: data)
            check(nav.onlyUnread && nav.selected == nil && nav.rows(in: data).count == 2, "Filter discards read selection")
            check(!nav.open(one.id, from: token, in: data), "Reject late event on filter switch")
            check(!nav.open(three.id, from: nav.generation, in: data), "Reject filtered-out item")
            nav.open(two.id, from: nav.generation, in: data)
            data.stories[1].read = true
            nav.reconcile(data)
            check(nav.selected == two.id && nav.rows(in: data).count == 2, "Keep open reading position in unread filter")
            nav.closeArticle()
            check(nav.rows(in: data).count == 1, "Filter excludes read story after closing")
            data.move(a.id, to: nil)
            data.move(b.id, to: "")
            nav.reconcile(data)
            check(nav.scope == .all && !nav.onlyUnread && data.folders.isEmpty, "Leave emptied folder")
            check(data.track(" \n") == nil, "Reject blank keyword")
            check(data.track("  Maps ") == "Maps" && data.track("maps") == "Maps" && data.topics == ["Maps"], "Unique keywords")
            check(data.track("地表水") != nil && nav.switchTo(.topic("地表水"), in: data), "Open topic")
            check(nav.rows(in: data).map(\.id) == [one.id,three.id], "Match feed text or full article")
            check(nav.highlight == "地表水", "Emphasize active keyword")
            nav.search("Land", from: nav.generation, in: data)
            check(nav.highlight == "Land", "Search highlight takes precedence")
            check(nav.rows(in: data).map(\.id) == [three.id], "Narrow tracked topic")
            data.topics = ["流域"]
            nav.reconcile(data)
            check(nav.scope == .all && nav.query.isEmpty, "Return to all after removing keyword")
            nav.switchTo(.topic("流域"), in: data)
            check(nav.rows(in: data).map(\.id) == [one.id], "Match cached translation")
            check(Briefing.picks([one,two,three]).map(\.id) == [one.id,three.id,two.id], "Rotate publishers")
            check(Briefing.picks(data.stories).map(\.id) == [one.id], "Briefing excludes read")
            check(Briefing.picks([one,two,three], limit: 2).map(\.id) == [one.id,three.id], "Briefing cap")
            check(Briefing.picks([], limit: 0).isEmpty, "Zero limit")
            check(Briefing.excerpt(["Maps","https://example.org","地图数据"], title: "Maps") == "地图数据", "Ignore heading and standalone URL")
            check(Briefing.excerpt(["每天阅读一篇。下面是更多的介绍"], title: "选刊", maxLength: 10) == "每天阅读一篇。", "Excerpt ends at full stop")
            check(Briefing.excerpt(["山川湖海"], title: "标题", maxLength: 2) == "山川…", "Unicode excerpt")
        }

        do {
            let markup = """
            <h2>小标题</h2>
            <p>🏔️ 远山 &amp; <a href="../read?note=1&amp;x=2"><b>云层</b></a> 和 <code>rain</code>。</p>
            <blockquote><p>引用 第一段</p><p>引用 第二段</p></blockquote>
            <pre><code>def example():\n    return 42</code></pre>
            <h3>再读</h3><h4>书单</h4>
            <p><a href="javascript:alert(1)">不可点击</a><a href="file:///etc/">不要文件</a></p>
            <figure><figcaption>摄于湖边</figcaption></figure>
            """
            let body = Readable.markup(markup, base: url)
            check(body.lines.count == 9 && body.blocks[0]?.kind == .title, "Preserve heading metadata")
            check(body.lines[1] == "🏔️ 远山 & 云层 和 rain。", "Preserve inline spaces and entities")
            let links = body.blocks[1]?.runs ?? []
            check(links.count == 2 && links[0].strong, "Bold link and inline code")
            check(links[0].url?.absoluteString == "https://example.org/read?note=1&x=2", "Resolve safe relative links")
            let line = body.lines[1]
            check(links[0].range(in: line).map { String(line[$0]) } == "云层", "UTF16 span after emoji")
            check(links[1].monospace && links[1].range(in: line).map { String(line[$0]) } == "rain", "Inline monospace span")
            check(links[0].range(in: "短") == nil, "Reject stale span")
            var outOfBounds = links[0]
            outOfBounds.length = Int.max
            check(outOfBounds.range(in: line) == nil, "Invalid span cannot overflow")
            check(body.blocks[2]?.kind == .quote && body.blocks[3]?.kind == .quote, "Nested quote formatting")
            check(body.blocks[4]?.kind == .code && body.lines[4] == "def example():\n    return 42", "Preformatted whitespace")
            check(body.blocks[5]?.kind == .subhead && body.blocks[6]?.kind == .minor, "Subhead hierarchy")
            check(body.blocks[7] == nil && body.lines[7] == "不可点击不要文件", "Blocked URL schemes leave only text")
            check(body.blocks[8]?.kind == .caption, "Figure caption")
            check(Readable.plain("正文").formatting == nil, "Plain paragraph has no formatting overhead")
            let parsed = try parse("<rss><channel><item><guid>one</guid><link>https://example.org/news/feed</link><title>Title</title><description><![CDATA[" + markup + "]]></description></item></channel></rss>")
            let rich = parsed.items[0]
            check(rich.block(at: 1, fullText: false).runs == links, "RSS inline links")
            check(rich.block(at: 2, fullText: true).kind == .quote, "Use feed if no web text")
            let atom = try parse("<feed><entry><title>测试</title><content type='xhtml'><div><h2>书</h2><p>内容</p></div></content></entry></feed>")
            check(atom.items.first?.block(at: 0, fullText: false).kind == .title, "Atom heading")
            let json = try JSONSerialization.data(withJSONObject: ["version":"https://jsonfeed.org/version/1.1","items":[["title":"题","content_html":markup]]])
            let parsedJSON = try FeedParser.parse(json, base: url, feedID: feed.id)
            check(parsedJSON.items[0].block(at: 4, fullText: false).kind == .code, "JSON Feed code")
            let html = "<article><p>Share</p><h2>第一节</h2><p>" + String(repeating: "一段足够长的正文。", count: 18) + "</p><blockquote>引用</blockquote></article>"
            let web = try Readable.page(Data(html.utf8), base: url, minimum: 50)
            check(web.lines.count == 3 && web.blocks[0]?.kind == .title && web.blocks[2]?.kind == .quote, "Page cleanup reindexes format")
            var story = rich
            story.full = web.lines
            story.webBlocks = web.formatting
            check(story.block(at: 1, fullText: true).runs.isEmpty, "Feed and full text offsets separate")
            let bytes = try JSONEncoder().encode(story)
            let copy = try JSONDecoder().decode(Story.self, from: bytes)
            check(copy.feedBlocks == rich.feedBlocks && copy.webBlocks == web.formatting, "Style round trip")
            var data = LibraryData(feeds: [feed], stories: [copy])
            var revision = parsed
            revision.items[0].link = URL(string: "https://example.org/other")
            revision.items[0].feedBlocks = nil
            data.merge(revision, into: feed.id)
            check(data.stories[0].webBlocks == nil && data.stories[0].feedBlocks == nil && data.stories[0].full == nil, "Drop obsolete formats on refresh")
            let unchanged = Story(feedID: feed.id, key: "legacy", title: "Old", link: nil, date: now, paragraphs: ["Plain"])
            let old = try JSONDecoder().decode(Story.self, from: JSONEncoder().encode(unchanged))
            check(old.block(at: 0, fullText: false) == ArticleBlock(), "Unstyled cache opens normally")
        }

        do {
            let nba = Feed(title: "NBA", url: url)
            let other = Feed(title: "别的来源", url: URL(string: "https://example.org/other"))
            let apple = ListLanguage(target: "zh-Hans", engine: .apple, reader: .googleFree)
            let google = ListLanguage(target: "zh-Hans", engine: .googleFree, reader: .googleFree)
            let detector: ListPlanner.Detector = { text in text.hasPrefix("Bonjour") ? "fr" : "en" }
            func news(_ title: String, summary: String? = nil) -> Story {
                Story(feedID: nba.id, key: title, title: title, link: url, date: now, paragraphs: summary.map { [$0] } ?? [])
            }
            var all: [Story] = []
            for i in 0..<28 {
                var row = news("Wolves win game \(i)", summary: "The home team held its lead in game \(i).")
                row.paragraphs.append("This private paragraph must never be sent as list text.")
                row.starred = i == 0
                all.append(row)
            }
            let prior = all[0]
            let plan = try await ListPlanner.plan(all, priority: all.map(\.id), choice: apple, detect: detector)
            check(plan.count == 1 && plan[0].language == "en" && plan[0].count == 28, "Plan unopened NBA articles")
            let batches = plan[0].batches
            check(batches.count == 5 && batches.allSatisfy { $0.lines.count <= 12 }, "Bounded Apple batches")
            check(!batches.flatMap(\.lines).joined().contains("private paragraph"), "Only title and summary")
            var data = LibraryData(feeds: [nba], stories: all)
            for batch in batches {
                let simulated = batch.lines.enumerated().reversed().map { (Optional(String($0.offset)), "中译" + $0.element) }
                let ordered = try batch.ordered(simulated)
                let changes = try batch.resolve(ordered)
                _ = data.applyList(changes, choice: apple)
            }
            check(data.stories.allSatisfy { $0.listCopy(apple) == ["中译" + $0.title, "中译" + $0.teaser] }, "Map out-of-order responses to original items")
            check(data.stories.filter { !$0.read }.count == 28 && data.stories[0].starred, "List translations never mark read or unstar")
            check(data.stories.allSatisfy { $0.cached("zh-Hans", fullText: false) == nil && $0.cached("zh-Hans", fullText: true) == nil }, "Preview cannot masquerade as body")
            check(data.matching(.feed(nba.id), query: "中译").count == 28, "Search translated previews")
            let bytes = try JSONEncoder().encode(data)
            let restored = try JSONDecoder().decode(LibraryData.self, from: bytes)
            let duplicate = try await ListPlanner.plan(restored.stories, priority: [], choice: apple, detect: detector)
            check(duplicate.isEmpty, "Reopening skips saved previews")
            check(restored.stories.first?.listCopy(google) == nil, "Do not mix list engines")
            let japanese = ListLanguage(target: "ja", engine: .apple, reader: .googleFree)
            check(restored.stories.first?.listCopy(japanese) == nil, "Do not mix target languages")
            var newer = prior
            newer.paragraphs[0] = "A changed summary."
            data.merge(ParsedFeed(title: "NBA", site: nil, items: [newer]), into: nba.id)
            let remaining = try await ListPlanner.plan(data.stories, priority: [], choice: apple, detect: detector)
            check(remaining.first?.count == 1, "Refresh invalidates only changed preview")
            let late = try batches.first!.resolve(batches[0].lines.map { "旧" + $0 })
            check(data.applyList(late, choice: apple) == 0, "Reject stale response after refresh")
            var removed = LibraryData()
            check(removed.applyList(late, choice: apple) == 0, "Deleted rows stay removed")
            check((try? batches[0].ordered([("0","x"),("0","y")])) == nil, "Reject duplicate response IDs")
            check((try? batches[0].ordered([("12","x")])) == nil, "Reject invalid response IDs")
            check((try? batches[0].resolve(["x"])) == nil, "Reject partial list response")
            check((try? batches[0].resolve(batches[0].lines.map { _ in "" })) == nil, "No blank translations")
            let native = news("NBA 球队公布新名单", summary: "波特首秀拿下二十八分")
            let mixedA = news("Celtics bounce back", summary: "球队逆转赢球")
            let mixedB = news("赛后新闻", summary: "The final quarter was decisive.")
            let justTitle = news("The final quarter was decisive.")
            let digits = news("2026 — 2027", summary: "123")
            let mixed = try await ListPlanner.plan([native,mixedA,mixedB,justTitle,digits], priority: [], choice: apple, detect: detector)
            check(mixed[0].count == 3 && mixed[0].batches[0].lines.count == 2, "Skip Chinese, numbers, repeated text")
            let resolved = try mixed[0].batches[0].resolve(["凯尔特人反弹","末节决定胜负。"])
            check(resolved[0].output == ["凯尔特人反弹","球队逆转赢球"], "Preserve Chinese teaser")
            check(resolved[1].output == ["赛后新闻","末节决定胜负。"], "Preserve Chinese title")
            check(resolved[2].output == ["末节决定胜负。"], "Title-only feed")
            let long = news("Team report", summary: String(repeating: "basketball ", count: 90))
            check(long.listSource[1].count <= 155 && justTitle.listSource.count == 1, "Bounded excerpt and no host translation")
            var already = prior
            already.translations[Story.slot("zh-Hans", fullText: false, provider: .googleFree)] = ["已译","已有译文","第三段"]
            let skip = try await ListPlanner.plan([already], priority: [], choice: apple, detect: detector)
            check(skip.isEmpty && already.listCopy(apple)?.first == "已译", "Reuse previous reader translation")
            var offscreen = news("Unrelated news")
            offscreen.feedID = other.id
            let fr = news("Bonjour le monde")
            let priority = try await ListPlanner.plan([offscreen,fr,prior], priority: [prior.id,fr.id,prior.id], choice: apple, detect: detector)
            check(priority.flatMap(\.batches).flatMap(\.items).map(\.id) == [prior.id,fr.id,offscreen.id], "Active feed before unrelated articles")
            check(priority.map(\.language) == ["en","fr","en"], "Separate source languages and priorities")
            let fallback = try await ListPlanner.plan([news("Ball scores 29 points")], priority: [], choice: apple, detect: { _ in nil })
            check(fallback.first?.language == "en", "Unidentified Latin sports title")
            let asian = try await ListPlanner.plan([news("日本のニュース"),news("오늘 뉴스")], priority: [], choice: apple, detect: detector)
            check(asian.map(\.language) == ["ja","ko"], "Japanese and Korean script detection")
            let remote = try await ListPlanner.plan(all, priority: [], choice: google, detect: detector)
            check(remote[0].batches.count == 7 && remote[0].batches.allSatisfy { $0.lines.count <= 8 }, "Small Google batches")
        }

        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let edition = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let store = ReaderStore(folder: temporary, starter: edition)
        check(store.data.stories.count == 6 && store.data.stories.allSatisfy { $0.cached("zh-Hans", fullText: false) != nil }, "Bundled stories")
        check(store.importFeeds(sources + sources).count == 1, "Store import")
        let ref = store.data.stories[2]
        store.update(ref.id) { $0.starred = true }
        store.read(ref.id)
        store.cache(["obsolete"], for: ref.id, language: "fr", fullText: false, source: ["obsolete"])
        let originalEdition = ref.cached("zh-Hans", fullText: false)
        let text = ref.units(fullText: false)
        let fromGoogle = text.map { "谷" + $0 }
        let fromBing = text.map { "微" + $0 }
        store.cache(fromGoogle, for: ref.id, language: "zh-Hans", fullText: false, source: text, provider: .google)
        store.cache(fromBing, for: ref.id, language: "zh-Hans", fullText: false, source: text, provider: .bing)
        store.cache(fromGoogle, for: ref.id, language: "zh-Hans", fullText: false, source: fromBing, provider: .bing)
        check(store.item(ref.id)?.cached("zh-Hans", fullText: false) == originalEdition, "Backward compatible 1.0 Apple cache")
        check(store.item(ref.id)?.cached("zh-Hans", fullText: true, provider: .google) == nil, "Full text cache isolation")
        check(store.item(ref.id)?.cached("zh-Hans", fullText: false, provider: .googleFree) == nil, "Separate keyless results")
        let fromFree = text.map { "免费" + $0 }
        store.cache(fromFree, for: ref.id, language: "zh-Hans", fullText: false, source: text, provider: .googleFree)
        store.move(sources[0].id, to: "新闻")
        _ = store.track("Lake")
        store.disk.flush()
        let reopened = ReaderStore(folder: temporary)
        check(reopened.data.folders == ["新闻"] && reopened.data.topics == ["Lake"], "Folders and topics persist")
        reopened.untrack("Lake")
        check(reopened.data.topics == [], "Untrack does not remove content")
        reopened.disk.flush()
        check(reopened.item(ref.id)?.starred == true && reopened.item(ref.id)?.read == true, "Save and reopen")
        check(reopened.item(ref.id)?.translations["fr.feed"] == nil, "Race during translation")
        check(reopened.item(ref.id)?.cached("zh-Hans", fullText: false, provider: .google) == fromGoogle, "Saved Google cache")
        check(reopened.item(ref.id)?.cached("zh-Hans", fullText: false, provider: .bing) == fromBing, "Saved Bing cache and stale response protection")
        check(!String(decoding: try Data(contentsOf: store.disk.file), as: UTF8.self).contains(dummy.key), "No keys in article library")
        check(reopened.item(ref.id)?.cached("zh-Hans", fullText: false, provider: .googleFree) == fromFree, "Reopen keyless translation")
        try Data("broken".utf8).write(to: store.disk.file)
        let protected = ReaderStore(folder: temporary)
        protected.disk.flush()
        check(protected.locked && (try? Data(contentsOf: protected.disk.file)) == Data("broken".utf8), "Read-only on damaged data")
        if CommandLine.arguments.count > 2 {
            let server = CommandLine.arguments[2]
            let freeMock: GoogleFree.Sender = { request in
                var stub = request
                stub.url = URL(string: server + "/free?" + request.url!.query!)!
                return try await GoogleFree.fetch(stub)
            }
            let nba = Story(feedID: feed.id, key: "nba", title: "NBA news", link: nil, date: now, paragraphs: ["A close game", "Long article"])
            let settings = ListLanguage(target: "zh-Hans", engine: .googleFree, reader: .apple)
            let autoPlan = try await ListPlanner.plan([nba], priority: [], choice: settings, detect: { _ in "en" })
            let autoBatch = autoPlan[0].batches[0]
            let translatedList = try await free.translate(autoBatch.lines, send: freeMock, spacing: 0)
            var autoData = LibraryData(feeds: [feed], stories: [nba])
            let autoReply = try autoBatch.resolve(translatedList)
            check(autoData.applyList(autoReply, choice: settings) == 1, "Cache Google list response")
            check(autoData.stories[0].listCopy(settings) == ["译NBA news","译A close game"] && !autoData.stories[0].read, "Google listing without opening article")
            let shortReply = try await free.translate(["Sun", "Lake", "123", "Sun"], send: freeMock, spacing: 0)
            check(shortReply == ["译Sun", "译Lake", "123", "译Sun"], "Free batched HTTP translation")
            let merged = try await free.translate(["Merge", "Lines"], send: freeMock, spacing: 0)
            check(merged == ["译Merge","译Lines"], "Recover lost line breaks")
            var increases = 0
            let big = (0..<42).map { "Article \($0) " + String(repeating: "测试", count: 130) }
            let bigReply = try await free.translate(big, send: freeMock, spacing: 0, progress: { _ in increases += 1 })
            check(bigReply == big.map { "译" + $0 } && increases > 2, "Long article order, batch length and progress")
            do { _ = try await free.translate(["Restricted"], send: freeMock); fatalError("Expected stop") }
            catch let failure as FreeTranslationError { check(failure == .restricted, "Never follow a free API redirect") }
            let many = ["Headline", "123"] + (0..<100).map { "Tide \($0) " + marker.trimmed } +
                (0..<12).map { "River \($0) " + String(repeating: "🚀", count: 640) }
            for provider in [TranslationProvider.google, .bing] {
                let client = CloudTranslation(provider: provider, credential: dummy, language: "zh-Hans")
                var count = 0
                var progress = 0.0
                let translated = try await client.translate(many, send: { request in
                    var stub = request
                    stub.url = URL(string: server + "/" + provider.rawValue)!
                    return try await Transport.perform(stub)
                }, progress: { fraction in
                    precondition(fraction > progress)
                    count += 1
                    progress = fraction
                })
                let prefix = provider == .google ? "甲" : "乙"
                check(translated == many.map { $0 == "123" ? $0 : prefix + $0 }, "Mock HTTP full translation")
                check(count > 3 && progress == 1, "Progress, long texts and batch size")
                var test = try client.request(for: ["hello"])
                test.url = URL(string: server + "/stop")!
                let stopped = try await Transport.perform(test)
                check(stopped.response.statusCode == 307, "Stop API redirect")
            }
            let local = ReaderStore(folder: temporary.appendingPathComponent("http"), starter: edition)
            let id = try await local.add(server)
            let active = local.feed(id)!
            check(active.title == "Fixture" && active.url?.lastPathComponent == "items.xml", "HTTP discovery")
            check(local.data.stories.first(where: { $0.feedID == id }) != nil, "HTTP import")
            let result = try await Client.load(active)
            check(result.content == nil, "HTTP conditional 304")
            await local.refresh([active])
            check(local.busy.isEmpty && local.issues.isEmpty, "Refresh finished")
            let idOfStory = local.data.stories.first(where: { $0.feedID == id })!.id
            try await local.loadWebText(idOfStory)
            check(local.item(idOfStory)?.full?.count == 2, "Web article over HTTP")
            do { _ = try await local.add(server + "/items.xml"); fatalError("duplicate") }
            catch ReaderError.duplicate { check(true, "Duplicate") }
            do { _ = try await Client.download(URL(string: server + "/large")!); fatalError("size limit") }
            catch ReaderError.tooLarge { check(true, "Size guard") }
            do { _ = try await Client.download(URL(string: server + "/missing")!); fatalError("404") }
            catch ReaderError.http(404) { check(true, "404 response") }
            var empty = Feed(title: "未载入", url: URL(string: server + "/items.xml"))
            empty.etag = "\"one\""
            let delayed = Feed(title: "慢速", url: URL(string: server + "/slow.xml"))
            let broken = Feed(title: "异常", url: URL(string: server + "/missing"))
            let isolated = ReaderStore(folder: temporary.appendingPathComponent("nav"), starter: edition)
            _ = isolated.importFeeds([empty, delayed, broken])
            await isolated.loadIfEmpty(empty.id)
            check(isolated.data.matching(.feed(empty.id), query: "").first?.title == "Lake", "Bypass stale ETag on empty source")
            check(isolated.feed(delayed.id)?.checked == nil && isolated.issues.isEmpty, "Only requested source loaded")
            let stamp = isolated.feed(empty.id)?.checked
            await isolated.loadIfEmpty(empty.id)
            check(stamp != nil && isolated.feed(empty.id)?.checked == stamp, "Cached content avoids new request")
            await isolated.refreshScope(.feed(broken.id))
            check(isolated.issues.map(\.id) == [broken.id] && isolated.busy.isEmpty, "Error isolated to failing source")
            var nav = ReaderNavigation()
            nav.switchTo(.feed(delayed.id), in: isolated.data)
            let pending = Task { await isolated.loadIfEmpty(delayed.id) }
            for _ in 0..<50 where !isolated.busy.contains(delayed.id) {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            check(nav.scope.isRefreshing(isolated.busy) && !Scope.feed(empty.id).isRefreshing(isolated.busy), "Per-feed loading state")
            isolated.move(delayed.id, to: "科学")
            nav.switchTo(.feed(empty.id), in: isolated.data)
            await pending.value
            nav.reconcile(isolated.data)
            check(isolated.data.matching(.feed(delayed.id), query: "").first?.title == "Slow" && isolated.busy.isEmpty, "Slow response loaded")
            check(nav.detail(in: nav.rows(in: isolated.data), wide: true)?.title == "Lake", "Late response cannot replace active preview")
            check(isolated.feed(delayed.id)?.folder == "科学", "Refresh preserves newly assigned folder")
            let previous = isolated.feed(empty.id)?.checked
            await isolated.refreshScope(.folder("科学"))
            check(isolated.feed(empty.id)?.checked == previous && isolated.busy.isEmpty, "Folder refresh scoped")
            let syncFolder = temporary.appendingPathComponent("DriveRSS")
            try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
            local.read(idOfStory)
            await local.enableSync(syncFolder)
            let tablet = ReaderStore(folder: temporary.appendingPathComponent("fresh-tablet"), starter: edition)
            await tablet.enableSync(syncFolder)
            let incoming = tablet.data.stories.filter { !$0.isSample }
            check(tablet.subscriptions.count == 1 && tablet.issues.isEmpty && incoming.first?.title == "Lake", "Auto-download new synchronized source")
            check(incoming.first?.read == true && incoming.first?.full == nil && incoming.first?.id != idOfStory, "Match remote read by feed GUID")
            let jobs = try await ListPlanner.plan(incoming, priority: [], choice: settings, detect: { _ in "en" })
            check(tablet.listRevision > 0 && jobs.first?.count == 1, "List planner includes newly synced story")
            let batch = jobs[0].batches[0]
            let response = try await free.translate(batch.lines, send: freeMock, spacing: 0)
            tablet.saveList(try batch.resolve(response), choice: settings)
            check(tablet.item(incoming[0].id)?.listCopy(settings) == ["译Lake", "译Brief"], "Local list translation after sync")
            tablet.update(incoming[0].id) { $0.starred = true }
            try await Task.sleep(for: .milliseconds(1300))
            await local.syncNow()
            check(local.item(idOfStory)?.starred == true && local.item(idOfStory)?.full?.count == 2, "Automatic write after reading change")
            check(local.item(idOfStory)?.listCopy(settings) == nil, "Translation cache stays on tablet")
            tablet.disk.flush()
            isolated.disk.flush()
            local.disk.flush()
        }
        try await cloudTests(check, temporary)
        print("PASS \(checks) checks")
    }

    @MainActor
    static func cloudTests(_ check: (Bool, String) -> Void, _ temporary: URL) async throws {
        let fm = FileManager.default
        let drive = temporary.appendingPathComponent("Cloud")
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        let url = URL(string: "https://example.org/nba.xml")!
        let macFeed = Feed(title: "NBA", url: url, folder: "篮球")
        let phoneFeed = Feed(title: "NBA", url: URL(string: "https://EXAMPLE.org:443/nba.xml#v1"))
        let item = Story(feedID: macFeed.id, key: "nba-3", title: "News", link: url, date: Date(),
                         paragraphs: ["Game"], full: ["PRIVATE_FULL"], translations: ["zh-Hans.feed":["PRIVATE_TRANSLATION","正文"]])
        var other = item
        other.id = UUID()
        other.feedID = phoneFeed.id
        other.translations = [:]
        other.full = nil
        other.starred = true
        var first = item
        first.read = true
        func make(_ name: String, _ feed: Feed, _ story: Story) throws -> ReaderStore {
            let root = temporary.appendingPathComponent(name)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let original = LibraryData(feeds: [feed], stories: [story])
            let bytes = try JSONEncoder().encode(original)
            try bytes.write(to: Disk(at: root).file)
            return ReaderStore(folder: root)
        }
        let mac = try make("desktop", macFeed, first)
        let phone = try make("phone", phoneFeed, other)
        check(mac.data.cloud == nil && mac.data.cloudLink == nil, "1.7 defaults local")
        await mac.enableSync(drive)
        check(mac.syncFiles == 1 && mac.lastCheck != nil && mac.syncError == nil, "First device writes")
        let copies = try fm.contentsOfDirectory(atPath: mac.disk.file.deletingLastPathComponent().path)
        check(copies.filter { $0.hasPrefix("before-sync-") }.count == 1, "Pre-merge local copy")
        await phone.enableSync(drive)
        check(phone.syncFiles == 2 && phone.subscriptions.count == 1, "Canonical URL merges independently generated UUIDs")
        check(phone.item(other.id)?.read == true && phone.item(other.id)?.starred == true, "Initial union")
        check(phone.feed(phoneFeed.id)?.folder == "篮球", "Non-empty existing folder retained")
        await mac.syncNow(fetchNew: false)
        check(mac.item(item.id)?.starred == true && mac.item(item.id)?.full == ["PRIVATE_FULL"], "Full text local")
        let files = try fm.contentsOfDirectory(at: drive, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        check(files.count == 2, "Per-device files")
        for file in files {
            let raw = try String(contentsOf: file, encoding: .utf8)
            check(!raw.contains("PRIVATE_") && !raw.contains("bookmark") && !raw.contains("translations"), "No unrelated local data")
        }
        let stable = try CloudFolder.exchange(mac.data.cloud!, link: mac.data.cloudLink!)
        check(!stable.wrote, "No sync write loop")
        mac.update(item.id) { $0.read = false }
        phone.update(other.id) { $0.starred = false }
        mac.rename(macFeed.id, to: "ESPN")
        phone.move(phoneFeed.id, to: "体育")
        _ = phone.track("Lakers")
        let left = mac.data.cloud!, right = phone.data.cloud!
        var a = left, b = right
        a.join(right); b.join(left)
        check(a == b, "Concurrent edits converge regardless of arrival order")
        a.join(b)
        check(a == b, "Replaying state has no effect")
        await phone.syncNow(fetchNew: false)
        await mac.syncNow(fetchNew: false)
        await phone.syncNow(fetchNew: false)
        check(mac.data.cloud == phone.data.cloud, "Bidirectional state")
        check(phone.item(other.id)?.read == false && mac.item(item.id)?.starred == false, "Unread and unstar propagate")
        check(mac.feed(macFeed.id)?.folder == "体育" && phone.feed(phoneFeed.id)?.title == "ESPN", "Folder and rename don't collide")
        check(mac.data.topics == ["Lakers"], "Topic propagates")
        mac.markAll([item.id])
        mac.move(macFeed.id, to: nil)
        mac.untrack("Lakers")
        await mac.syncNow(fetchNew: false)
        await phone.syncNow(fetchNew: false)
        check(phone.data.topics?.isEmpty == true && phone.feed(phoneFeed.id)?.folder == nil, "Remove topic and clear folder")
        check(phone.item(other.id)?.read == true, "Mark all")
        var third = LibraryData()
        let incoming = third.integrate(phone.data.cloud!)
        check(incoming.count == 1 && third.stories.isEmpty, "New device can refresh imported feed")
        third.merge(ParsedFeed(title: "New", items: [item]), into: incoming[0].id)
        third.restoreMarks()
        check(third.stories.first?.read == true && third.feeds.first?.title == "ESPN", "Marks before RSS refresh")
        phone.update(other.id) { $0.starred = true }
        await phone.syncNow(fetchNew: false)
        mac.remove(macFeed.id)
        await mac.syncNow(fetchNew: false)
        await phone.syncNow(fetchNew: false)
        check(phone.subscriptions.isEmpty && mac.subscriptions.isEmpty, "Explicit unsubscribe wins")
        check(mac.data.stories.first?.starred == true && phone.data.stories.first?.starred == true, "Concurrent deletion preserves stars")
        var empty = LibraryData()
        _ = empty.integrate(mac.data.cloud!)
        check(empty.stories.first?.paragraphs == ["Game"] && empty.feeds.isEmpty, "Archived favorite restored without active source")
        var offline = LibraryData(feeds: [macFeed], stories: [item])
        _ = offline.integrate(mac.data.cloud!)
        check(offline.feeds.isEmpty, "Old install cannot resurrect deleted feed")
        let again = Feed(title: "Back", url: url)
        _ = mac.importFeeds([again])
        await mac.syncNow(fetchNew: false)
        await phone.syncNow(fetchNew: false)
        check(phone.subscriptions.count == 1 && phone.data.stories.count == 1 && phone.data.stories.first?.feedID == phone.subscriptions.first?.id, "Re-add reattaches saved article")
        mac.disk.flush()
        let restart = ReaderStore(folder: mac.disk.file.deletingLastPathComponent())
        await restart.syncNow(fetchNew: false)
        check(restart.syncError == nil && restart.syncFiles == 2 && restart.data.cloud == phone.data.cloud, "Restart and bookmark reuse")
        let broken = drive.appendingPathComponent("TideRead-" + UUID().uuidString + ".json")
        try Data("bad".utf8).write(to: broken)
        let before = restart.data.cloud
        await restart.syncNow(fetchNew: false)
        check(restart.syncError != nil && restart.data.cloud == before && restart.subscriptions.count == 1, "Corrupt file cannot replace data")
        try fm.removeItem(at: broken)
        try Data("other".utf8).write(to: drive.appendingPathComponent("random.json"))
        await restart.syncNow(fetchNew: false)
        check(restart.syncError == nil && restart.syncFiles == 2, "Retry and ignore unrelated files")
        var invalid = CloudBook()
        invalid.feeds["file:///etc"] = CloudFeed()
        do { try invalid.validate(); fatalError("Non-web address accepted") }
        catch CloudFailure.invalid { check(true, "Bad sync URL refused") }
        phone.disconnect()
        check(phone.data.cloudLink == nil && phone.data.cloud == nil && phone.subscriptions.count == 1, "Disconnect keeps local library")
        let stillThere = try fm.contentsOfDirectory(atPath: drive.path)
        check(stillThere.count == 3, "Disconnect keeps cloud files")
        phone.disk.flush()
        mac.disk.flush()
        restart.disk.flush()
    }
}
