import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct QuickSubscribe: View {
    @Environment(ReaderStore.self) private var store
    let option: FeedChoice
    let done: (UUID) -> Void
    @State private var working = false
    var body: some View {
        Button {
            working = true
            Task {
                defer { working = false }
                do {
                    let id = try await store.add(option.url)
                    done(id)
                } catch { store.warning = error.localizedDescription }
            }
        } label: {
            HStack(spacing: 9) {
                FeedGlyph(title: option.name, size: 20)
                Text(option.name).lineLimit(1)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                else { Image(systemName: "plus").foregroundStyle(.secondary) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(working).padding(.vertical, 3)
        .help("订阅 \(option.name)")
    }
}

struct StoryList: View {
    @Environment(ReaderStore.self) private var store
    let scope: Scope
    let rows: [Story]
    let current: UUID?
    @Binding var selected: UUID?
    @Binding var search: String
    @Binding var sheet: PageSheet?
    @Binding var newest: Bool
    let onlyUnread: Bool
    let next: UUID?
    let toggleUnread: () -> Void
    @AppStorage("listSummary") private var showSummary = true
    @State private var confirmRead = false
    @AppStorage("listTranslated") private var translatedTitles = false
    @AppStorage("listAutoV16") private var autoList = true
    @AppStorage("listEngine") private var listEngine: TranslationProvider = .apple
    @AppStorage("target") private var target: Language = .chinese
    @AppStorage("translationProvider") private var provider: TranslationProvider = .apple

    var body: some View {
        let choice = ListLanguage(target: target.rawValue, engine: listEngine, reader: provider)
        let active = scope.feedID.flatMap { store.feed($0) }
        let refreshing = isRefreshing
        let sources = Dictionary(uniqueKeysWithValues: store.data.feeds.map { ($0.id, $0) })
        List(selection: $selected) {
            ForEach(rows) { item in
                Button { selected = item.id } label: {
                    StoryRow(item: item, source: sources[item.feedID], translation: (autoList || translatedTitles)
                             ? item.listCopy(choice)
                             : nil, showSummary: showSummary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tag(item.id)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 9))
                .listRowBackground(item.id == current && selected == nil ? Color.accentColor.opacity(0.10) : nil)
                .contextMenu {
                    Button(item.read ? "标为未读" : "标为已读", systemImage: item.read ? "envelope" : "envelope.open") {
                        store.update(item.id) { $0.read.toggle() }
                    }
                    Button(item.starred ? "取消收藏" : "收藏", systemImage: item.starred ? "star.slash" : "star") {
                        store.update(item.id) { $0.starred.toggle() }
                    }
                    if let url = item.link { Link("打开原文", destination: url) }
                }
                .swipeActions(edge: .trailing) {
                    Button(item.starred ? "取消收藏" : "收藏", systemImage: item.starred ? "star.slash" : "star") {
                        store.update(item.id) { $0.starred.toggle() }
                    }.tint(.orange)
                }
                .swipeActions(edge: .leading) {
                    Button(item.read ? "未读" : "已读", systemImage: item.read ? "envelope" : "envelope.open") {
                        store.update(item.id) { $0.read.toggle() }
                    }.tint(.blue)
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if rows.isEmpty {
                if !search.isEmpty { ContentUnavailableView.search(text: search) }
                else if onlyUnread {
                    ContentUnavailableView {
                        Label("已全部读完", systemImage: "checkmark.circle")
                    } actions: { Button("显示所有文章", action: toggleUnread) }
                }
                else if case .topic(let word) = scope {
                    ContentUnavailableView("正在追踪「" + word + "」", systemImage: "number", description: Text("新文章匹配时会显示在这里。"))
                }
                else if let active { FeedEmptyView(feed: active) }
                else if refreshing { ProgressView("正在获取文章…") }
                else {
                    ContentUnavailableView {
                        Label(scope == .unread ? "已全部读完" : (scope == .starred ? "暂无收藏" : "这里还没有文章"),
                              systemImage: scope == .starred ? "star" : "tray")
                    } description: {
                        Text(scope == .starred ? "点击文章上方的星标，方便以后再读。" : "可以刷新列表，或添加新的订阅。")
                    } actions: {
                        if scope != .starred { Button("添加订阅") { sheet = .add } }
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let feed = active, let issue = feed.issue, !rows.isEmpty, !refreshing {
                HStack {
                    Label("已显示缓存 · " + issue, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).help(issue)
                    Spacer(minLength: 0)
                    Button("重试") { Task { await store.refresh([feed]) } }.buttonStyle(.borderless)
                }.padding(10).background(.bar)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { ListTranslationNotice(sheet: $sheet) }
        .navigationTitle(scope.name(store.data))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索文章和译文")
        #else
        .navigationSubtitle("\(rows.filter { !$0.read }.count) 篇未读")
        #endif
        .refreshable { await store.refreshScope(scope) }
        .toolbar { listTools }
        .confirmationDialog("把当前列表的未读文章全部标为已读？", isPresented: $confirmRead, titleVisibility: .visible) {
            Button("标为已读") { store.markAll(Set(rows.map(\.id))) }
            Button("取消", role: .cancel) {}
        }
    }

    private var isRefreshing: Bool {
        if case .folder(let name) = scope {
            return store.data.feeds.contains { $0.folder == name && store.busy.contains($0.id) }
        }
        return scope.isRefreshing(store.busy)
    }

    @ToolbarContentBuilder private var listTools: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { sheet = .briefing } label: { Label("未读速览", systemImage: "newspaper") }
                .disabled(rows.allSatisfy(\.read)).keyboardShortcut("b", modifiers: [.command, .shift])
                .help("未读速览")
            if scope != .unread {
                Button(action: toggleUnread) {
                    Label(onlyUnread ? "显示全部" : "只看未读", systemImage: onlyUnread ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .help(onlyUnread ? "显示全部" : "只看未读")
            }
            Button { if let next { selected = next } } label: {
                Label("下一篇未读", systemImage: "chevron.down.circle")
            }.disabled(next == nil).keyboardShortcut("j", modifiers: .command).help("下一篇未读")
            Menu {
                Button("刷新", systemImage: "arrow.clockwise") { Task { await store.refreshScope(scope) } }
                    .disabled(isRefreshing || scope.feedID.flatMap { store.feed($0) }?.isLocal == true || store.subscriptions.isEmpty)
                Button("全部标为已读", systemImage: "checkmark.circle") { confirmRead = true }
                    .disabled(rows.allSatisfy(\.read))
                Toggle("最新文章在前", isOn: $newest)
                Toggle("显示摘要", isOn: $showSummary)
                Toggle("自动翻译标题和摘要", isOn: $autoList)
                if !autoList { Toggle("显示已有列表译文", isOn: $translatedTitles) }
                Divider()
                Button("添加订阅", systemImage: "plus") { sheet = .add }
                Button("管理订阅", systemImage: "folder") { sheet = .manage }
                Button("设置", systemImage: "gearshape") { sheet = .settings }
            } label: { Label("列表选项", systemImage: "ellipsis.circle") }.help("列表选项")
        }
    }
}

private struct StoryRow: View {
    let item: Story
    let source: Feed?
    let translation: [String]?
    let showSummary: Bool

    var body: some View {
        let title = translation?.first ?? item.title
        let teaser = translation?.dropFirst().first ?? item.teaser
        HStack(alignment: .top, spacing: 0) {
            Circle().fill(item.read ? Color.clear : Color.accentColor)
                .frame(width: 7, height: 7).padding(.top, 5).padding(.trailing, 7)
            PublisherIcon(feed: source, size: 37).padding(.top, 2).padding(.trailing, 9)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if item.starred { Image(systemName: "star.fill").font(.caption).foregroundStyle(.orange) }
                    Text(title).font(.body.weight(item.read ? .regular : .semibold))
                        .lineLimit(showSummary ? 2 : 3)
                }
                if showSummary && !teaser.isEmpty && teaser != title {
                    Text(teaser).font(.callout).lineLimit(title.count > 38 ? 1 : 2).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(source?.title ?? "已存文章").lineLimit(1)
                    Spacer(minLength: 1)
                    if Calendar.current.isDateInToday(item.date) {
                        Text(item.date, style: .time)
                    } else {
                        Text(item.date, format: .dateTime.month().day())
                    }
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 1)
            }
        }.padding(.vertical, 6).contentShape(Rectangle())
    }
}

struct StoryImage: View {
    let item: Story
    let thumbnail: Bool

    var body: some View {
        if let name = item.artwork {
            if let photo = bundled(name) {
                frameForImage(photo)
            }
        } else if let url = item.image {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image): frameForImage(image)
                case .empty:
                    Rectangle().fill(.quaternary).aspectRatio(thumbnail ? 1.0 : 1.58, contentMode: .fit)
                        .overlay { ProgressView().controlSize(.small) }
                default:
                    if thumbnail {
                        Rectangle().fill(.quaternary).overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    private func frameForImage(_ image: Image) -> some View {
        image.resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 620)
    }

    private func bundled(_ name: String) -> Image? {
        #if os(macOS)
        guard let image = NSImage(named: NSImage.Name(name + (thumbnail ? "-small" : "") + ".jpg")) else { return nil }
        return Image(nsImage: image)
        #else
        guard let image = UIImage(named: name + (thumbnail ? "-small" : "") + ".jpg") else { return nil }
        return Image(uiImage: image)
        #endif
    }
}

struct FeedEmptyView: View {
    @Environment(ReaderStore.self) private var store
    let feed: Feed
    var body: some View {
        if store.busy.contains(feed.id) {
            ProgressView("正在加载 " + feed.title + "…")
                .padding()
        } else {
            ContentUnavailableView {
                Label(feed.title, systemImage: feed.issue == nil ? "tray" : "wifi.exclamationmark")
            } description: {
                Text(feed.issue ?? "这个订阅源暂时没有文章。")
                    .textSelection(.enabled)
            } actions: {
                if !feed.isLocal {
                    Button(feed.issue == nil ? "刷新此订阅" : "重新加载") {
                        Task { await store.refresh([feed]) }
                    }.buttonStyle(.borderedProminent)
                }
                if let site = feed.site { Link("打开网站", destination: site) }
            }
        }
    }
}

struct FeedOverview: View {
    let feed: Feed
    @Binding var sheet: PageSheet?

    var body: some View {
        VStack(spacing: 14) {
            FeedGlyph(title: feed.title, size: 56)
            Text(feed.title).font(.title2.bold()).multilineTextAlignment(.center)
            if let host = feed.url?.host {
                Text(host).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let checked = feed.checked {
                HStack(spacing: 5) {
                    Text("上次检查")
                    Text(checked, format: .dateTime.month().day().hour().minute())
                }.font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("管理订阅") { sheet = .manage }
                if let url = feed.url { Link("打开订阅地址", destination: url) }
            }.buttonStyle(.bordered).padding(.top, 6)
        }.padding(24)
    }
}
