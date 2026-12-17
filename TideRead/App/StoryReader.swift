import SwiftUI
import NaturalLanguage
import Translation

private struct ReaderSource: Equatable {
    let provider: TranslationProvider
    let language: String
    let revision: String
    let fullText: Bool
    let lines: [String]
}

private enum TranslationPanel: Int, Identifiable {
    case site, keys
    var id: Int { rawValue }
}

struct StoryReader: View {
    @Environment(ReaderStore.self) private var store
    @Environment(\.openURL) private var openURL
    let item: Story
    @Binding var sheet: PageSheet?
    let highlight: String
    let preview: Bool
    let openArticle: () -> Void
    @AppStorage("target") private var target: Language = .chinese
    @AppStorage("translationProvider") private var provider: TranslationProvider = .apple
    @AppStorage("automatic") private var appleAuto = false
    @AppStorage(TranslationProvider.googleFree.autoKey) private var freeAuto = false
    @AppStorage(TranslationProvider.google.autoKey) private var googleAuto = false
    @AppStorage(TranslationProvider.bing.autoKey) private var bingAuto = false
    @AppStorage(TranslationProvider.google.credentialRevisionKey) private var googleKey = ""
    @AppStorage(TranslationProvider.bing.credentialRevisionKey) private var bingKey = ""
    @State private var panel: TranslationPanel?
    @State private var remoteJob: UUID?
    @State private var newGoogleCredit = false
    @State private var pending: ReaderSource?
    @AppStorage("readerMode") private var preferredMode: ReadingMode = .bilingual
    @AppStorage("textSize") private var size = 18.0
    @AppStorage("serif") private var serif = false
    @AppStorage("readingStyle") private var readingStyle: ReadingStyle = .miaoyan
    @AppStorage("miaoyanTypeface") private var typeface: ReaderTypeface = .kai
    @Environment(\.colorScheme) private var colors
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: PageInk {
        PageInk(style: readingStyle, type: readingStyle == .classic ? (serif ? .serif : .system) : typeface,
                dark: colors == .dark, contrast: contrast == .increased, size: pointSize)
    }
    @AppStorage("images") private var images = true
    @ScaledMetric(relativeTo: .body) private var fontScale: CGFloat = 1
    @State private var mode: ReadingMode = .original
    @State private var useWeb = false
    @State private var loading = false
    @State private var articleError: String?
    @State private var translationError: String?
    @State private var sessionConfig: TranslationSession.Configuration?
    @State private var job = UUID()
    @State private var working = false
    @State private var progress = 0.0
    @State private var showTranslation = false
    @State private var hoveringTitle = false

    private var source: String { store.feed(item.feedID)?.title ?? "已存文章" }
    private var lines: [String] { item.units(fullText: useWeb) }
    private var choice: ReaderSource {
        let revision = provider == .google ? googleKey : (provider == .bing ? bingKey : "")
        return ReaderSource(provider: provider, language: target.rawValue, revision: revision,
                            fullText: useWeb, lines: lines)
    }
    private var webOnly: Bool { provider.usesKey && choice.revision.isEmpty }
    private var automatic: Bool {
        switch provider {
        case .apple: return appleAuto
        case .googleFree: return freeAuto
        case .google: return !webOnly && googleAuto
        case .bing: return !webOnly && bingAuto
        }
    }
    private var cached: [String]? { item.cached(target.rawValue, fullText: useWeb, provider: provider) }
    private var translation: [String]? { mode == .original ? nil : cached }
    private var pointSize: CGFloat { CGFloat(size) * fontScale }
    private var boundMode: Binding<ReadingMode> {
        Binding(get: { mode }, set: { select($0) })
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: ink.gap) {
                if ink.modern { miaoyanHeader }
                else { byline; headline }
                if showTranslation || working || translationError != nil || mode != .original || provider != .apple {
                    translationBar
                }
                if item.artwork != nil || (images && item.image != nil) {
                    StoryImage(item: item, thumbnail: false)
                        .clipShape(RoundedRectangle(cornerRadius: ink.modern ? 8 : 3, style: .continuous))
                        .accessibilityLabel("文章配图")
                }
                if let articleError { message(articleError, retry: false) }
                articleBody
                footer
            }
            .frame(maxWidth: ink.width, alignment: .leading)
            .padding(.top, 32)
            .padding(.horizontal, ink.modern ? 24 : 26)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .background(ink.paper)
        .tint(ink.link)
        .toolbar { readerTools }
        .onAppear {
            useWeb = item.full != nil
            resetMode()
        }
        .onChange(of: preview) { _, preview in
            if !preview && mode == .original && !working && translationError == nil { resetMode() }
        }
        .onChange(of: choice) { before, after in
            guard pending != after || !working else { return }
            let editLanguage = before.language != after.language && before.provider == after.provider
                && before.revision == after.revision && mode != .original && !webOnly
            newGoogleCredit = false
            if editLanguage { select(mode) } else { resetMode() }
        }
        .sheet(item: $panel) { current in
            switch current {
            case .site: WebTranslationSheet(provider: provider, target: target, lines: lines)
            case .keys: APIKeySheet(provider: provider)
            }
        }
        .task(id: remoteJob) {
            if let ticket = remoteJob, let requested = pending {
                await runCloud(ticket, requested: requested)
            }
        }
        .onDisappear { stopTranslation() }
        .task(id: loading) {
            guard loading else { return }
            defer { loading = false }
            do {
                try await store.loadWebText(item.id)
                if !Task.isCancelled { useWeb = true }
            } catch {
                if !Task.isCancelled { articleError = error.localizedDescription }
            }
        }
        .translationTask(sessionConfig) { session in
            await runTranslation(session)
        }
    }

    private var byline: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source).font(.body.weight(.semibold)).lineLimit(1)
                    if !item.author.isEmpty && item.author != source {
                        Text(item.author).font(.body).foregroundStyle(.secondary).lineLimit(1)
                    } else if let host = item.link?.host {
                        Text(host).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 5)
                PublisherIcon(feed: store.feed(item.feedID), size: 42)
            }
            Divider()
        }
    }

    private var webButton: String {
        if useWeb { return "订阅内容" }
        return item.full == nil ? "提取全文" : "网页全文"
    }
    private func toggleWeb() {
        articleError = nil
        if item.full != nil { useWeb.toggle() }
        else { loading = true }
    }

    private func emphasized(_ line: String) -> Text {
        ink.styled(line, term: highlight, pt: pointSize)
    }

    private var miaoyanHeader: some View {
        let heading = (mode == .translated ? translation?.first : nil) ?? item.title
        let titleSize = min(45, max(26, pointSize * 1.9))
        let label = emphasized(heading)
            .font(ink.font(titleSize, strong: true))
            .tracking(0.4)
            .lineSpacing(ink.leading(titleSize, heading: true))
            .foregroundStyle(hoveringTitle ? ink.link : ink.title)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        return VStack(alignment: .leading, spacing: 11) {
            if let url = item.link {
                Link(destination: url) { label }
                    .buttonStyle(.plain).help("用浏览器打开原文")
                    .onHover { value in hoveringTitle = value }
                    .animation(.easeOut(duration: 0.16), value: hoveringTitle)
                    .accessibilityAddTraits(.isHeader)
            } else { label.textSelection(.enabled).accessibilityAddTraits(.isHeader) }
            if mode == .bilingual, let translated = translation?.first, translated != item.title {
                emphasized(translated)
                    .font(ink.font(titleSize * 0.73, strong: true))
                    .foregroundStyle(ink.accent).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    sourceMark
                    Text("·")
                    published
                    if !item.author.isEmpty && item.author != source { Text("·"); Text(item.author) }
                }.fixedSize()
                VStack(alignment: .leading, spacing: 5) {
                    sourceMark
                    HStack(spacing: 6) {
                        published
                        if !item.author.isEmpty && item.author != source {
                            Text("·")
                            Text(item.author).lineLimit(1)
                        }
                    }
                }
            }.font(.system(size: 14)).foregroundStyle(ink.muted)
        }.padding(.bottom, 2)
    }

    private var published: some View {
        Text(item.date, format: .dateTime.year().month().day().hour().minute()).fixedSize()
    }

    private var sourceMark: some View {
        HStack(spacing: 6) {
            PublisherIcon(feed: store.feed(item.feedID), size: 17).clipShape(Circle())
            if let site = store.feed(item.feedID)?.site {
                Link(source, destination: site).buttonStyle(.plain).lineLimit(1).help("打开来源网站")
            } else { Text(source).lineLimit(1) }
        }.foregroundStyle(ink.accent)
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 7) {
            emphasized((mode == .translated ? translation?.first : nil) ?? item.title)
                .font(.system(size: min(40, 29 * fontScale), weight: .bold, design: serif ? .serif : .default))
                .fixedSize(horizontal: false, vertical: true)
            if mode == .bilingual, let translated = translation?.first, translated != item.title {
                emphasized(translated).font(.title2.weight(.medium)).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(item.date, format: .dateTime.year().month().day().hour().minute())
                if useWeb { Text("·  网页全文") }
                if preview && !item.read {
                    Button("标为已读", action: openArticle).buttonStyle(.borderless)
                        .help("预览不会改变已读状态")
                }
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 1)
        }.textSelection(.enabled)
    }

    private var translationBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    languages
                    Spacer(minLength: 8)
                    controls.frame(width: webOnly && cached == nil ? 122 : 190)
                }
                VStack(alignment: .leading, spacing: 12) { languages; controls }
            }
            if provider != .apple {
                cloudNote
            }
            if working {
                HStack(spacing: 12) {
                    ProgressView(value: progress).progressViewStyle(.linear)
                    Text(progress > 0 ? "\(Int(progress * 100))%" : "准备翻译…").font(.caption).foregroundStyle(.secondary)
                    Button("取消") { select(.original) }.buttonStyle(.borderless).font(.caption)
                }
            }
            if let translationError { message(translationError, retry: true) }
        }
    }

    private var languages: some View {
        HStack(spacing: 12) {
            Menu {
                Picker("翻译引擎", selection: $provider) {
                    ForEach(TranslationProvider.allCases) { option in
                        Text(option.menuTitle).tag(option)
                    }
                }
                if provider != .apple {
                    Divider()
                    Button("使用网页翻译", systemImage: "globe") { panel = .site }
                    if provider.usesKey {
                        Button(webOnly ? "配置 API 密钥…" : "管理 API 密钥…", systemImage: "key") { panel = .keys }
                    }
                }
            } label: {
                Label(provider.name, systemImage: "translate").font(.subheadline.weight(.medium))
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .help("切换翻译引擎")
            languageMenu
        }.fixedSize()
    }
    @ViewBuilder private var controls: some View {
        if webOnly && cached == nil {
            Button { panel = .site } label: {
                Label("网页翻译", systemImage: "globe").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        } else { modePicker }
    }
    private var cloudNote: some View {
        VStack(alignment: .leading, spacing: 5) {
            if translation != nil {
                if provider == .googleFree {
                    Text("Google 机器翻译 · 非官方接口")
                } else if provider == .google {
                    GoogleAttribution(freshlyTranslated: newGoogleCredit)
                } else {
                    Link("由 Microsoft Translator 自动翻译", destination: URL(string: "https://aka.ms/MicrosoftTranslatorAttrib")!)
                }
            } else if provider == .googleFree {
                Text("免密钥 · 翻译时将标题和正文分批发送给 Google，非官方接口可能限流。")
            } else if webOnly {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("按段发送原文到 \(provider.name) 翻译网页。")
                    Button("配置 API 对照阅读") { panel = .keys }.buttonStyle(.borderless)
                }
            } else if cached == nil {
                Text("使用 \(provider.name) 翻译时将发送标题和正文，可能产生 API 费用。")
            }
            if translationError != nil && !webOnly {
                HStack(spacing: 15) {
                    if provider.usesKey { Button("检查密钥") { panel = .keys } }
                    Button("改用网页翻译") { panel = .site }
                }.buttonStyle(.borderless)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private var languageMenu: some View {
        Menu {
            Picker("翻译到", selection: $target) {
                ForEach(Language.allCases) { language in Text(language.title).tag(language) }
            }
        } label: {
            Text(target.title)
                .font(.subheadline.weight(.medium))
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .fixedSize()
    }
    private var modePicker: some View {
        Picker("阅读模式", selection: boundMode) {
            ForEach(ReadingMode.allCases) { value in Text(value.title).tag(value) }
        }.pickerStyle(.segmented).labelsHidden()
    }

    @ViewBuilder private var articleBody: some View {
        let text = lines
        let output = translation
        if text.count < 2 {
            Text("订阅源仅提供了标题，可以打开原文或尝试提取全文。").foregroundStyle(.secondary)
        }
        ForEach(1..<text.count, id: \.self) { i in
            ReaderParagraph(line: text[i], translated: output?[i], mode: mode,
                            format: item.block(at: i-1, fullText: useWeb), ink: ink, highlight: highlight)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
            if item.isSample {
                Text("汐读选刊 · 摄影 \(item.author) / Unsplash").font(.caption).foregroundStyle(.secondary)
            } else if let url = item.link {
                Link(destination: url) { Label("打开原文", systemImage: "arrow.up.right.square") }
                if !useWeb {
                    Text("当前显示订阅源提供的内容。只有摘要时，可以尝试提取网页全文。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(.top, 10)
    }

    private var translateLabel: String {
        if mode != .original { return "返回原文" }
        return "使用 \(provider.name) 翻译" + (webOnly && cached == nil ? "网页" : "文章")
    }

    @ToolbarContentBuilder private var readerTools: some ToolbarContent {
        #if os(iOS)
        ToolbarItemGroup(placement: .bottomBar) { articleActions }
        ToolbarItemGroup(placement: .primaryAction) { readingActions }
        #else
        ToolbarItemGroup(placement: .primaryAction) {
            articleActions
            readingActions
        }
        #endif
    }

    @ViewBuilder private var articleActions: some View {
        Button {
            if preview && !item.read { openArticle() }
            else { store.update(item.id) { $0.read.toggle() } }
        } label: {
            Label(item.read ? "标为未读" : "标为已读", systemImage: item.read ? "circle" : "circle.fill")
        }.help(item.read ? "标为未读" : "标为已读").keyboardShortcut("u", modifiers: .command)
        Button { store.update(item.id) { $0.starred.toggle() } } label: {
            Label(item.starred ? "取消收藏" : "收藏", systemImage: item.starred ? "star.fill" : "star")
                .foregroundStyle(item.starred ? Color.orange : Color.primary)
        }.keyboardShortcut("d", modifiers: .command).help(item.starred ? "取消收藏" : "收藏")
        if item.link != nil {
            Button { toggleWeb() } label: {
                if loading { ProgressView().controlSize(.small) }
                else { Label(webButton, systemImage: useWeb ? "doc.plaintext.fill" : "doc.plaintext") }
            }.disabled(loading).help(webButton)
        }
        if let url = item.link {
            ShareLink(item: url) { Label("分享", systemImage: "square.and.arrow.up") }
            Button { openURL(url) } label: { Label("打开原文", systemImage: "safari") }.help("打开原文")
        } else {
            ShareLink(item: (translation ?? lines).joined(separator: "\n\n")) {
                Label("分享文字", systemImage: "square.and.arrow.up")
            }
        }
    }

    @ViewBuilder private var readingActions: some View {
        Menu {
            Toggle("保留翻译栏", isOn: $showTranslation)
            Picker("翻译引擎", selection: $provider) {
                ForEach(TranslationProvider.allCases) { option in
                    Text(option.menuTitle).tag(option)
                }
            }
            Picker("翻译到", selection: $target) {
                ForEach(Language.allCases) { language in Text(language.title).tag(language) }
            }
        } label: {
            Label(translateLabel, systemImage: "translate")
        } primaryAction: {
            select(mode == .original ? preferredMode : .original)
        }
        .keyboardShortcut("t", modifiers: .command).help(translateLabel)
        Button { sheet = .typography } label: { Label("阅读外观", systemImage: "textformat.size") }
            .help("阅读外观")
    }

    private func message(_ text: String, retry: Bool) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "info.circle")
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if retry { Button("重试") { select(preferredMode) }.buttonStyle(.borderless) }
        }
        .font(.callout).padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func stopTranslation() {
        job = UUID()
        remoteJob = nil
        pending = nil
        working = false
        progress = 0
        sessionConfig = nil
    }

    private func resetMode() {
        if cached != nil || (!preview && automatic && !item.isSample) { select(preferredMode) }
        else { select(.original) }
    }

    private func select(_ value: ReadingMode) {
        mode = value
        translationError = nil
        if value == .original || cached != nil { stopTranslation(); return }
        if webOnly {
            stopTranslation()
            mode = .original
            panel = .site
            return
        }
        if working && pending == choice { return }
        let previousConfig = sessionConfig
        stopTranslation()
        let sample = lines.dropFirst().prefix(4).joined(separator: " ").limited(1800)
        let guess = NLLanguageRecognizer.dominantLanguage(for: sample.nonempty ?? item.title)
        if guess?.rawValue == target.rawValue {
            mode = .original
            translationError = "这篇文章看起来已经是\(target.title)，可以选择另一种目标语言。"
            return
        }
        working = true
        pending = choice
        if provider != .apple {
            remoteJob = job
            return
        }
        let output = Locale.Language(identifier: target.rawValue)
        if var config = previousConfig, config.target == output {
            config.invalidate()
            sessionConfig = config
        } else {
            sessionConfig = TranslationSession.Configuration(source: nil, target: output)
        }
    }

    @MainActor private func runCloud(_ ticket: UUID, requested: ReaderSource) async {
        guard requested.provider == .googleFree || (requested.provider.usesKey && !requested.revision.isEmpty),
              requested == choice,
              ticket == job, working, !Task.isCancelled else { return }
        do {
            let output: [String]
            if requested.provider == .googleFree {
                let translator = GoogleFree(language: requested.language)
                output = try await translator.translate(requested.lines, progress: { fraction in
                    if ticket == job { progress = fraction }
                })
            } else {
                let secret = try await TranslationVault.shared.load(requested.provider)
                guard ticket == job, requested == choice, !Task.isCancelled else { return }
                let api = CloudTranslation(provider: requested.provider, credential: secret, language: requested.language)
                output = try await api.translate(requested.lines, progress: { fraction in
                    if ticket == job { progress = fraction }
                })
            }
            guard ticket == job, requested == choice, !Task.isCancelled else { return }
            newGoogleCredit = requested.provider == .google
            store.cache(output, for: item.id, language: requested.language, fullText: requested.fullText,
                        source: requested.lines, provider: requested.provider)
            stopTranslation()
        } catch {
            guard ticket == job, requested == choice, !Task.isCancelled else { return }
            stopTranslation()
            mode = .original
            translationError = error.localizedDescription
        }
    }

    @MainActor private func runTranslation(_ session: TranslationSession) async {
        let ticket = job
        guard provider == .apple, working, pending == choice, !Task.isCancelled else { return }
        let sourceLines = lines
        let language = target.rawValue
        let fromWeb = useWeb
        let plan = TranslationPlan(sourceLines)
        var translated = plan.fragments.map(\.text)
        // Separate batches for content in different languages. A nil source lets Apple
        // identify each batch. Short headings inherit the article's main language.
        let main = NLLanguageRecognizer.dominantLanguage(for: sourceLines.prefix(6).joined(separator: " ").limited(2200))
        var groups: [String: [Int]] = [:]
        for (index, part) in plan.fragments.enumerated() {
            let code = (part.text.count >= 32 ? NLLanguageRecognizer.dominantLanguage(for: part.text) : nil) ?? main
            if code?.rawValue == language || !part.text.contains(where: \.isLetter) { continue }
            groups[code?.rawValue ?? "und", default: []].append(index)
        }
        do {
            var done = 0
            let total = max(1, groups.values.reduce(0) { $0 + $1.count })
            for indices in groups.values {
                for start in stride(from: 0, to: indices.count, by: 12) {
                    guard ticket == job, pending == choice, !Task.isCancelled else { return }
                    let batch = Array(indices[start..<min(start + 12, indices.count)])
                    let requests = batch.map { TranslationSession.Request(sourceText: plan.fragments[$0].text) }
                    let replies = try await session.translations(from: requests)
                    guard ticket == job, pending == choice, !Task.isCancelled else { return }
                    guard replies.count == batch.count else { throw ReaderError.incomplete }
                    for (index, reply) in zip(batch, replies) { translated[index] = reply.targetText }
                    done += batch.count
                    progress = Double(done) / Double(total)
                }
            }
            guard ticket == job, pending == choice, !Task.isCancelled else { return }
            let result = try plan.render(translated, language: language)
            store.cache(result, for: item.id, language: language, fullText: fromWeb, source: sourceLines)
            stopTranslation()
        } catch {
            guard ticket == job, pending == choice, !Task.isCancelled else { return }
            mode = .original
            stopTranslation()
            translationError = "系统未完成翻译。请检查语言包及语言支持，或改用其他目标语言。\n\(error.localizedDescription)"
        }
    }
}
