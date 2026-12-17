import SwiftUI

struct BriefingView: View {
    @Environment(ReaderStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("target") private var target: Language = .chinese
    @AppStorage("translationProvider") private var provider: TranslationProvider = .apple
    @AppStorage("listAutoV16") private var autoList = true
    @AppStorage("listTranslated") private var translatedTitles = false
    @AppStorage("listEngine") private var listEngine: TranslationProvider = .apple
    let title: String
    let rows: [Story]
    let open: (UUID) -> Void

    var body: some View {
        let items = Briefing.picks(rows)
        let choice = ListLanguage(target: target.rawValue, engine: listEngine, reader: provider)
        NavigationStack {
            List {
                Section {
                    ForEach(items) { item in
                        let translated = item.cached(target.rawValue, fullText: true, provider: provider)
                            ?? item.cached(target.rawValue, fullText: false, provider: provider)
                        let preview = (autoList || translatedTitles) ? item.listCopy(choice) : nil
                        let heading = translated?.first ?? preview?.first ?? item.title
                        let text = (translated ?? preview).map { Array($0.dropFirst()) } ?? item.full ?? item.paragraphs
                        let excerpt = Briefing.excerpt(text, title: heading)
                        let source = store.feed(item.feedID)
                        Button {
                            dismiss()
                            open(item.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    PublisherIcon(feed: source, size: 16)
                                    Text(source?.title ?? "已存文章").lineLimit(1)
                                    Spacer()
                                    Text(item.date, style: .relative)
                                    Image(systemName: "chevron.right")
                                }.foregroundStyle(.secondary).font(.caption)
                                Text(heading).font(.headline).fixedSize(horizontal: false, vertical: true)
                                if !excerpt.isEmpty { Text(excerpt).lineSpacing(3).foregroundStyle(.secondary).lineLimit(4) }
                            }.padding(.vertical, 9).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } header: { Text(title + " · " + String(items.count) + " 篇") }
                footer: { Text("从当前列表的未读文章中轮流选取各来源的内容，最多 12 篇。仅摘录本地正文或已有译文，点开文章才会标为已读。") }
            }
            .navigationTitle("未读速览")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            #if os(macOS)
            .frame(minWidth: 460, idealWidth: 570, minHeight: 410, idealHeight: 660)
            #endif
        }
    }
}
