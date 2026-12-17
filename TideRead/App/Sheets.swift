import SwiftUI
import UniformTypeIdentifiers

private extension View {
    @ViewBuilder func sheetSize(_ height: CGFloat = 590) -> some View {
        #if os(macOS)
        self.frame(minWidth: 450, idealWidth: 490, maxWidth: 680, minHeight: min(400, height), idealHeight: height, maxHeight: 850)
        #else
        self.navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

struct PreferencesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let typographyOnly: Bool
    @AppStorage("theme") private var theme: Theme = .system
    @AppStorage("refreshMinutes") private var interval = 30
    @AppStorage("textSize") private var size = 18.0
    @AppStorage("serif") private var serif = false
    @AppStorage("readingStyle") private var readingStyle: ReadingStyle = .miaoyan
    @AppStorage("miaoyanTypeface") private var typeface: ReaderTypeface = .kai
    @Environment(\.colorScheme) private var colors
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: PageInk {
        PageInk(style: readingStyle, type: readingStyle == .classic ? (serif ? .serif : .system) : typeface,
                dark: colors == .dark, contrast: contrast == .increased, size: CGFloat(size))
    }
    @AppStorage("images") private var images = true
    @AppStorage("siteIcons") private var siteIcons = true

    var body: some View {
        NavigationStack {
            Form {
                if !typographyOnly { CloudSettings(); ListTranslationPreferences(); TranslationSettings() }
                Section("阅读外观") {
                    Picker("阅读主题", selection: $readingStyle) {
                        ForEach(ReadingStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented)
                    ReadingSample(ink: ink)
                    if readingStyle == .miaoyan {
                        Picker("正文字体", selection: $typeface) {
                            ForEach(ReaderTypeface.allCases, id: \.self) { face in
                                Text(face == .kai ? KaiFont.face.label : face.label).tag(face)
                            }
                        }
                    } else {
                        Toggle("衬线字体", isOn: $serif)
                    }
                    HStack {
                        Text("小").font(.caption)
                        Slider(value: $size, in: 14...28, step: 1) { Text("正文字号") }
                            .labelsHidden()
                        Text("\(Int(size))").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Picker("外观", selection: $theme) {
                        ForEach(Theme.allCases) { value in Text(value.title).tag(value) }
                    }
                }
                if !typographyOnly {
                    Section {
                        Picker("自动刷新", selection: $interval) {
                            Text("手动").tag(0)
                            Text("每 15 分钟").tag(15)
                            Text("每 30 分钟").tag(30)
                            Text("每小时").tag(60)
                            Text("每 3 小时").tag(180)
                        }
                        Toggle("加载网络图片", isOn: $images)
                        Toggle("从订阅网站加载图标", isOn: $siteIcons).disabled(!images)
                    } header: { Text("订阅与网络") } footer: {
                        Text("自动刷新仅在应用处于前台时运行。加载网络图片会连接图片所在的网站。每个订阅保留最近 250 篇，已收藏的文章会一直保留。")
                    }
                    Section {
                        LabeledContent("汐读 · TideRead", value: "1.8")
                        Text("各设备保留本地书库，也可在「管理订阅」中用 OPML 迁移订阅列表。")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(typographyOnly ? "阅读外观" : "设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheetSize(typographyOnly ? 365 : 645)
        }
        .preferredColorScheme(theme.scheme)
    }
}

private struct OPMLDocument: FileDocument {
    static var fileType: UTType { UTType(filenameExtension: "opml", conformingTo: .xml) ?? .xml }
    static var readableContentTypes: [UTType] { [fileType, .xml] }
    let bytes: Data
    init(_ feeds: [Feed]) { bytes = OPML.export(feeds) }
    init(configuration: ReadConfiguration) throws {
        bytes = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct ManageSheet: View {
    let openFeed: (UUID) -> Void
    @Environment(ReaderStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var filing: Feed?
    @State private var removing: Feed?
    @State private var renaming: Feed?
    @State private var name = ""
    @State private var importing = false
    @State private var exporting = false
    @State private var pending: [Feed] = []
    @State private var errorMessage: String?
    @State private var status = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("导入 OPML", systemImage: "square.and.arrow.down") { importing = true }
                    Button("导出 OPML", systemImage: "square.and.arrow.up") { exporting = true }
                        .disabled(store.subscriptions.isEmpty)
                    if !status.isEmpty { Text(status).font(.callout).foregroundStyle(.secondary) }
                } header: { Text("迁移订阅列表") } footer: {
                    Text("导入和导出来源、名称与文件夹，不含文章或阅读记录。私人订阅地址可能包含访问令牌，请妥善保管文件。")
                }
                Section("订阅源") {
                    ForEach(store.data.feeds) { source in feedRow(source) }
                    if store.data.feeds.isEmpty { Text("尚未添加订阅").foregroundStyle(.secondary) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("管理订阅")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheetSize()
        }
        .modifier(FolderPrompt(feed: $filing))
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                let scope = url.startAccessingSecurityScopedResource()
                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                let info = try url.resourceValues(forKeys: [.fileSizeKey])
                guard (info.fileSize ?? 0) <= 8_388_608 else { throw ReaderError.tooLarge }
                let list = try OPML.read(Data(contentsOf: url))
                let existing = store.data.addresses
                pending = list.filter { $0.url.map { !existing.contains(Address.key($0)) } ?? false }
                if pending.isEmpty { status = "文件中的订阅源均已添加。" }
            } catch { errorMessage = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: OPMLDocument(store.subscriptions),
                      contentType: OPMLDocument.fileType, defaultFilename: "TideRead.opml") { result in
            switch result {
            case .success: status = "已导出订阅列表。"
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .alert("重命名订阅", isPresented: shown($renaming), presenting: renaming) { source in
            TextField("订阅名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { store.rename(source.id, to: name) }.disabled(name.trimmed.isEmpty)
        }
        .alert("移除订阅源？", isPresented: shown($removing), presenting: removing) { source in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { store.remove(source.id) }
        } message: { source in
            Text("将移除「\(source.title)」及其本机文章，已收藏的文章会保留。")
        }
        .alert("无法完成操作", isPresented: shown($errorMessage)) { Button("好") {} } message: {
            Text(errorMessage ?? "")
        }
        .alert("导入 \(pending.count) 个新订阅源？", isPresented: Binding(
            get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }
        ), presenting: pending.isEmpty ? nil : pending) { sources in
            Button("取消", role: .cancel) {}
            Button("导入并刷新") {
                let added = store.importFeeds(sources)
                status = "已导入 \(added.count) 个订阅源。"
                Task { await store.refresh(added) }
            }
        } message: { sources in
            Text("将连接文件中的网站，请只导入可信的列表。\n" +
                 sources.prefix(5).compactMap { $0.url?.host }.joined(separator: "、") +
                 (sources.count > 5 ? " 等" : ""))
        }
    }

    private func shown<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func feedRow(_ feed: Feed) -> some View {
        HStack(spacing: 10) {
            Button {
                openFeed(feed.id)
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    FeedGlyph(title: feed.title, size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(feed.title).font(.headline).lineLimit(1)
                        if let folder = feed.folder { Label(folder, systemImage: "folder").font(.caption).foregroundStyle(.secondary) }
                        if feed.isLocal {
                            Text("本机内置 · 可移除").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(feed.url?.host ?? "").font(.caption).foregroundStyle(.secondary)
                            if let issue = feed.issue {
                                Text(issue).font(.caption).foregroundStyle(.orange)
                            } else if let checked = feed.checked {
                                Text(checked, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    if store.busy.contains(feed.id) { ProgressView().controlSize(.small) }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开 " + feed.title)
            Menu {
                FilingMenu(feed: feed) { filing = feed }
                if !feed.isLocal {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await store.refresh([feed]) } }
                    Button("重命名", systemImage: "pencil") { name = feed.title; renaming = feed }
                }
                Button("移除", systemImage: "trash", role: .destructive) { removing = feed }
            } label: { Label("管理", systemImage: "ellipsis.circle") }
            .labelStyle(.iconOnly).fixedSize()
        }.padding(.vertical, 4)
    }
}
