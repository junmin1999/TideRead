import SwiftUI
import ImageIO

// Multiple rows for one publisher share a single download. Store a small,
// decoded thumbnail in memory, including brief negative caching on failure.
@MainActor private final class IconPool {
    private final class Entry {
        let image: Image?
        let expiry: Date
        init(_ image: Image?) {
            self.image = image
            expiry = Date().addingTimeInterval(image == nil ? 600 : 86_400)
        }
    }
    static let shared = IconPool()
    private let cache = NSCache<NSURL, Entry>()
    private var pending = [URL: Task<Image?, Never>]()
    init() { cache.countLimit = 240 }
    func load(_ url: URL) async -> Image? {
        if let entry = cache.object(forKey: url as NSURL), entry.expiry > Date() { return entry.image }
        if let existing = pending[url] { return await existing.value }
        let request = Task<Image?, Never> {
            guard let result = try? await Client.download(url), result.data.count <= 524_288,
                  let source = CGImageSourceCreateWithData(result.data as CFData, nil) else { return nil }
            let settings = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, settings) else { return nil }
            return Image(decorative: thumb, scale: 2)
        }
        pending[url] = request
        let value = await request.value
        cache.setObject(Entry(value), forKey: url as NSURL)
        pending[url] = nil
        return value
    }
}

struct PublisherIcon: View {
    let feed: Feed?
    var size: CGFloat = 18
    @State private var fetched: (url: URL, image: Image)?
    @AppStorage("images") private var images = true
    @AppStorage("siteIcons") private var icons = true

    private var fallback: some View {
        FeedGlyph(title: feed?.title ?? "已存文章", size: size)
    }
    private var icon: URL? {
        guard images, icons, let url = feed?.url, url.scheme == "https",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = "/favicon.ico"
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.url
    }

    var body: some View {
        Group {
            if let icon, let fetched, fetched.url == icon {
                fetched.image.resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.17))
            } else { fallback }
        }.frame(width: size, height: size).accessibilityHidden(true)
        .task(id: icon) {
            guard let icon else { fetched = nil; return }
            if let image = await IconPool.shared.load(icon), !Task.isCancelled { fetched = (icon, image) }
        }
    }
}

struct FilingMenu: View {
    @Environment(ReaderStore.self) private var store
    let feed: Feed
    let create: () -> Void
    var body: some View {
        Menu {
            Button("新建文件夹…", systemImage: "folder.badge.plus", action: create)
            if feed.folder != nil {
                Button("移出文件夹", systemImage: "folder.badge.minus") { store.move(feed.id, to: nil) }
            }
            Divider()
            ForEach(store.data.folders, id: \.self) { name in
                Button(name, systemImage: feed.folder == name ? "checkmark" : "folder") {
                    store.move(feed.id, to: name)
                }
            }
        } label: { Label("移至文件夹", systemImage: "folder") }
    }
}

struct FolderPrompt: ViewModifier {
    @Environment(ReaderStore.self) private var store
    @Binding var feed: Feed?
    @State private var name = ""
    func body(content: Content) -> some View {
        content.alert("新建文件夹", isPresented: Binding(get: { feed != nil }, set: { if !$0 { feed = nil; name = "" } }),
                      presenting: feed) { entry in
            TextField("文件夹名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("移入") { store.move(entry.id, to: name) }.disabled(name.trimmed.isEmpty)
        } message: { entry in
            Text("将「" + entry.title + "」移入文件夹。")
        }
    }
}

struct SourceList: View {
    @Environment(ReaderStore.self) private var store
    @Binding var scope: Scope?
    @Binding var sheet: PageSheet?
    let newlyAdded: (UUID) -> Void
    @State private var filing: Feed?
    @State private var collapsed = Set<String>()
    @State private var asking = false
    @State private var term = ""
    @AppStorage("hideQuiet") private var hideQuiet = false

    var body: some View {
        let data = store.data
        let unread = data.stories.reduce(into: [UUID: Int]()) { if !$1.read { $0[$1.feedID, default: 0] += 1 } }
        let groups = Dictionary(grouping: data.feeds, by: { $0.folder ?? "" })
        List(selection: $scope) {
            Section("智能订阅") {
                shelf(.today, symbol: "sun.max.fill", tint: .orange,
                      count: data.stories.filter { !$0.read && Calendar.current.isDateInToday($0.date) }.count)
                shelf(.unread, symbol: "circle.inset.filled", tint: .blue, count: unread.values.reduce(0,+))
                shelf(.starred, symbol: "star.fill", tint: .yellow, count: 0)
                shelf(.all, symbol: "tray.full.fill", tint: .secondary, count: 0)
            }
            if let topics = data.topics, !topics.isEmpty {
                Section("关键词追踪") {
                    ForEach(topics, id: \.self) { term in
                        shelf(.topic(term), symbol: "number", tint: .indigo, count: 0)
                            .contextMenu {
                                Button("停止追踪", systemImage: "minus.circle") { store.untrack(term) }
                            }
                    }
                }
            }
            Section {
                ForEach(groups[""] ?? []) { feed in
                    entry(feed, count: unread[feed.id, default: 0])
                }
                ForEach(data.folders, id: \.self) { name in
                    let feeds = groups[name] ?? []
                    let count = feeds.reduce(0) { $0 + (unread[$1.id] ?? 0) }
                    if !hideQuiet || count > 0 || scope == .folder(name) || feeds.contains(where: { scope == .feed($0.id) || $0.issue != nil }) {
                        folderRow(name, feeds: feeds, count: count, unread: unread)
                    }
                }
                if data.feeds.isEmpty {
                    Button("添加订阅", systemImage: "plus.circle") { sheet = .add }.buttonStyle(.plain)
                }
            } header: {
                #if os(macOS)
                Text("我的 Mac")
                #else
                Text("本机订阅")
                #endif
            }
            if store.subscriptions.isEmpty {
                Section("推荐订阅") {
                    ForEach(FeedChoice.options.prefix(4)) { QuickSubscribe(option: $0, done: newlyAdded) }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("汐读")
        .onChange(of: scope) { _, value in
            if let id = value?.feedID, let name = store.feed(id)?.folder { collapsed.remove(name) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { Task { await store.refresh() } } label: {
                    if store.busy.isEmpty { Label("刷新全部订阅", systemImage: "arrow.clockwise") }
                    else { ProgressView().controlSize(.small) }
                }.disabled(!store.busy.isEmpty || store.subscriptions.isEmpty).help("刷新全部订阅")
                Menu {
                    Button("添加订阅…", systemImage: "plus") { sheet = .add }
                    Button("追踪关键词…", systemImage: "number") { term = ""; asking = true }
                    Button("管理订阅与文件夹…", systemImage: "folder") { sheet = .manage }
                } label: {
                    Label("添加订阅", systemImage: "plus")
                } primaryAction: { sheet = .add }
                .help("添加订阅 · 展开菜单可追踪关键词")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 14) {
                Button { sheet = .settings } label: { Label("设置", systemImage: "gearshape") }.help("设置")
                Button { sheet = .manage } label: {
                    Label("管理订阅", systemImage: store.issues.isEmpty ? "folder.badge.gearshape" : "exclamationmark.triangle.fill")
                }.help("管理订阅、文件夹和 OPML")
                Spacer()
                Button { asking = true; term = "" } label: {
                    Label("追踪关键词", systemImage: "number")
                }.help("追踪关键词")
                Button { hideQuiet.toggle() } label: {
                    Label("隐藏已读订阅源", systemImage: hideQuiet ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }.foregroundStyle(hideQuiet ? Color.accentColor : Color.secondary)
                    .help(hideQuiet ? "显示所有订阅源" : "隐藏已读订阅源")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
            .padding(.horizontal, 17).padding(.vertical, 10).background(.bar)
        }
        .modifier(FolderPrompt(feed: $filing))
        .alert("追踪关键词", isPresented: $asking) {
            TextField("例如，遥感", text: $term)
            Button("取消", role: .cancel) {}
            Button("追踪") {
                if let value = store.track(term) { scope = .topic(value) }
            }.disabled(term.trimmed.isEmpty)
        } message: { Text("自动汇集标题、作者、正文或已有译文中包含这个词的文章。") }
    }

    @ViewBuilder private func entry(_ feed: Feed, count: Int) -> some View {
        if !hideQuiet || count > 0 || scope == .feed(feed.id) || feed.issue != nil || store.busy.contains(feed.id) {
            Button { scope = .feed(feed.id) } label: {
                HStack(spacing: 8) {
                    PublisherIcon(feed: feed)
                    Text(feed.title).lineLimit(1)
                    Spacer(minLength: 0)
                    if store.busy.contains(feed.id) { ProgressView().controlSize(.small) }
                    else if let issue = feed.issue {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).help(issue)
                    }
                }.padding(.vertical, 2).contentShape(Rectangle())
            }
            .buttonStyle(.plain).tag(Scope.feed(feed.id)).badge(count)
            .contextMenu {
                if !feed.isLocal {
                    Button("刷新订阅", systemImage: "arrow.clockwise") {
                        Task { await store.refresh([feed]) }
                    }.disabled(store.busy.contains(feed.id))
                }
                FilingMenu(feed: feed) { filing = feed }
                Button("管理订阅…", systemImage: "slider.horizontal.3") { sheet = .manage }
            }
        }
    }

    private func folderRow(_ name: String, feeds: [Feed], count: Int, unread: [UUID:Int]) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { !collapsed.contains(name) }, set: { expanded in
            if expanded { collapsed.remove(name) } else { collapsed.insert(name) }
        })) {
            ForEach(feeds) { feed in entry(feed, count: unread[feed.id, default: 0]) }
        } label: {
            Button { scope = .folder(name) } label: {
                Label(name, systemImage: "folder").lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.tag(Scope.folder(name)).badge(count)
    }

    private func shelf(_ value: Scope, symbol: String, tint: Color, count: Int) -> some View {
        Button { scope = value } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
                Text(value.name(store.data)).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain).tag(value).badge(count)
    }
}
