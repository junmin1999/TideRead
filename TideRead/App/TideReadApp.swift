import SwiftUI
import Combine
#if os(macOS)
import AppKit
#endif

enum PageSheet: Int, Identifiable {
    case add, settings, manage, typography, briefing
    var id: Int { rawValue }
}

@main
@MainActor
struct TideReadApp: App {
    @State private var store = ReaderStore()

    var body: some Scene {
        #if os(macOS)
        Window("汐读", id: "reader") {
            ReaderRoot().environment(store)
                .frame(minWidth: 940, minHeight: 570)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.disk.flush()
                }
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            CommandGroup(after: .newItem) {
                Button("添加订阅…") { NotificationCenter.default.post(name: .addFeed, object: nil) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("刷新全部订阅") { Task { await store.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!store.busy.isEmpty || store.subscriptions.isEmpty)
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { NotificationCenter.default.post(name: .readerSettings, object: nil) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        #else
        WindowGroup {
            ReaderRoot().environment(store)
        }
        #endif
    }
}

extension Notification.Name {
    static let addFeed = Notification.Name("TideRead.addFeed")
    static let readerSettings = Notification.Name("TideRead.settings")
}

enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { self == .system ? "跟随系统" : (self == .dark ? "深色" : "浅色") }
    var scheme: ColorScheme? {
        switch self { case .system: return nil; case .light: return .light; case .dark: return .dark }
    }
}

enum Language: String, CaseIterable, Identifiable {
    case chinese = "zh-Hans", english = "en", japanese = "ja", korean = "ko", french = "fr", german = "de", spanish = "es"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chinese: return "简体中文"
        case .english: return "英语"
        case .japanese: return "日语"
        case .korean: return "韩语"
        case .french: return "法语"
        case .german: return "德语"
        case .spanish: return "西班牙语"
        }
    }
}

enum ReadingMode: String, CaseIterable, Identifiable {
    case original, translated, bilingual
    var id: String { rawValue }
    var title: String {
        switch self { case .original: return "原文"; case .translated: return "译文"; case .bilingual: return "对照" }
    }
}

extension Scope {
    func name(_ store: LibraryData) -> String {
        switch self {
        case .all: return "全部文章"
        case .unread: return "全部未读"
        case .folder(let name): return name
        case .topic(let term): return term
        case .today: return "今天"
        case .starred: return "收藏"
        case .feed(let id): return store.feeds.first { $0.id == id }?.title ?? "订阅源"
        }
    }
}

struct FeedGlyph: View {
    let title: String
    var size: CGFloat = 22
    private var symbol: String? {
        if title == "汐读选刊" { return "water.waves" }
        return FeedChoice.options.first { title.localizedCaseInsensitiveContains($0.name) }?.symbol
    }
    private var color: Color {
        if title == "汐读选刊" { return .blue }
        if title.contains("Apple") { return Color(white: 0.22) }
        if title.contains("少数派") || title.contains("IT之家") { return .red }
        if title.contains("NASA") { return .indigo }
        let colors: [Color] = [.teal, .indigo, .purple, .orange, .cyan, .mint]
        return colors[title.utf8.reduce(0) { $0 + Int($1) } % colors.count]
    }
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Group {
                    if let symbol { Image(systemName: symbol).symbolRenderingMode(.monochrome) }
                    else { Text(String(title.prefix(1)).uppercased()) }
                }
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

struct ReaderRoot: View {
    @Environment(ReaderStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("theme") private var theme: Theme = .system
    @AppStorage("refreshMinutes") private var interval = 30
    @State private var navigation = ReaderNavigation()
    @State private var listProgress = ListProgress()
    @AppStorage("newestFirst") private var newest = true
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    private var wide: Bool { width == .regular }
    #else
    private var wide: Bool { true }
    #endif
    @State private var column: NavigationSplitViewColumn = .content
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var sheet: PageSheet?
    @State private var firstOpen = true
    @State private var lastAttempt: Date?

    private func show(_ destination: Scope, force: Bool = false) {
        let changed = navigation.switchTo(destination, in: store.data, force: force)
        guard navigation.scope == destination else { return }
        if wide && visibility == .detailOnly { visibility = .all }
        column = .content
        if changed, let id = destination.feedID {
            Task { await store.loadIfEmpty(id) }
        }
    }

    private func read(_ id: UUID, from token: UUID) {
        guard navigation.open(id, from: token, in: store.data) else { return }
        column = .detail
        store.read(id)
    }

    private func openSource(_ id: UUID) { show(.feed(id), force: true) }

    private var sidebarBinding: Binding<Scope?> {
        Binding(get: { navigation.scope }, set: { value in
            // Discard transient deselections produced by List reloads.
            if let value { show(value) }
        })
    }
    private func storyBinding(_ token: UUID) -> Binding<UUID?> {
        Binding(get: { token == navigation.generation ? navigation.selected : nil }, set: { value in
            if let value { read(value, from: token) }
        })
    }
    private func searchBinding(_ token: UUID) -> Binding<String> {
        Binding(get: { token == navigation.generation ? navigation.query : "" }, set: { value in
            navigation.search(value, from: token, in: store.data)
        })
    }

    var body: some View {
        let token = navigation.generation
        let rows = navigation.rows(in: store.data, newestFirst: newest)
        let current = navigation.detail(in: rows, wide: wide)
        let next = navigation.nextUnread(in: rows)
        let scope = navigation.scope
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            SourceList(scope: sidebarBinding, sheet: $sheet, newlyAdded: { id in
                if token == navigation.generation { openSource(id) }
            })
                .navigationSplitViewColumnWidth(min: 190, ideal: 224, max: 310)
        } content: {
            ScrollViewReader { proxy in
                StoryList(scope: scope, rows: rows, current: current?.id, selected: storyBinding(token),
                          search: searchBinding(token), sheet: $sheet, newest: $newest,
                          onlyUnread: navigation.onlyUnread, next: next, toggleUnread: {
                              if token == navigation.generation { navigation.toggleUnread(in: store.data) }
                          })
                    .onChange(of: navigation.selected) { _, id in
                        if wide, let id, token == navigation.generation { proxy.scrollTo(id) }
                    }
                    .onAppear {
                        if wide, scope.feedID != nil, let id = current?.id, id != rows.first?.id {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
            }
            .id(token)
            .navigationSplitViewColumnWidth(min: 268, ideal: 322, max: 460)
        } detail: {
            if let story = current {
                StoryReader(item: story, sheet: $sheet, highlight: navigation.highlight, preview: navigation.selected != story.id,
                            openArticle: { read(story.id, from: token) })
                    .id(story.id)
            } else if rows.isEmpty, !navigation.onlyUnread, let id = scope.feedID, let feed = store.feed(id), navigation.query.isEmpty {
                FeedOverview(feed: feed, sheet: $sheet)
            } else {
                ContentUnavailableView {
                    Label(scope.name(store.data), systemImage: "book.pages")
                } description: {
                    Text(rows.isEmpty && navigation.onlyUnread ? "当前筛选下没有未读文章。" : rows.isEmpty ? (navigation.query.isEmpty ? "当前列表暂无文章。" : "没有匹配的文章。") : "请在列表中选择一篇文章。")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .background {
            AutoListTranslation(rows: rows, generation: token, newest: newest)
        }
        .environment(listProgress)
        #if os(macOS)
        .searchable(text: searchBinding(token), placement: .toolbar, prompt: "搜索文章和译文")
        #endif
        .preferredColorScheme(theme.scheme)
        .onChange(of: column) { _, column in
            if !wide && column != .detail { navigation.closeArticle() }
        }
        .onChange(of: store.data.topics) { _, _ in navigation.reconcile(store.data) }
        .onChange(of: store.data.feeds) { _, _ in
            navigation.reconcile(store.data)
        }
        .onChange(of: rows.map(\.id)) { _, _ in
            navigation.reconcile(store.data)
            if !wide && navigation.selected == nil && column == .detail { column = .content }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { store.disk.flush() }
        }
        .onAppear {
            if firstOpen {
                firstOpen = false
                #if os(macOS)
                if let first = rows.first, first.isSample {
                    navigation.open(first.id, from: token, in: store.data)
                }
                #endif
            }
        }
        .task(id: scenePhase == .active && store.data.cloudLink != nil) {
            guard scenePhase == .active, store.data.cloudLink != nil else { return }
            while !Task.isCancelled {
                if !store.syncing { await store.syncNow() }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .task(id: "\(interval)-\(scenePhase == .active)") {
            guard scenePhase == .active, interval > 0 else { return }
            while !Task.isCancelled {
                let cutoff = Date().addingTimeInterval(-Double(interval * 60))
                if (lastAttempt ?? .distantPast) < cutoff {
                    let due = store.subscriptions.filter { ($0.checked ?? .distantPast) < cutoff }
                    if !due.isEmpty {
                        lastAttempt = Date()
                        await store.refresh(due)
                    }
                }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .addFeed)) { _ in
            if sheet == nil { sheet = .add }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerSettings)) { _ in
            if sheet == nil { sheet = .settings }
        }
        .sheet(item: $sheet) { panel in
            switch panel {
            case .briefing:
                BriefingView(title: scope.name(store.data), rows: rows) { id in read(id, from: token) }
            case .add:
                AddFeedSheet(added: openSource)
            case .settings: PreferencesSheet(typographyOnly: false)
            case .typography: PreferencesSheet(typographyOnly: true)
            case .manage: ManageSheet(openFeed: openSource)
            }
        }
        .alert("汐读", isPresented: Binding(get: { store.warning != nil }, set: { if !$0 { store.warning = nil } })) {
            Button("好") { store.warning = nil }
        } message: { Text(store.warning ?? "") }
    }
}
