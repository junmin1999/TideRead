import SwiftUI
import NaturalLanguage
import Translation
import Observation

@MainActor @Observable
final class ListProgress {
    var total = 0
    var finished = 0
    var error: String?
    var retry = UUID()
    var running = false
    func reset() {
        total = 0
        finished = 0
        error = nil
        running = false
    }
}

// This view lives on the reading window, not on a row or an opened article.
// The revision changes for subscription writes, never for list cache writes.
struct AutoListTranslation: View {
    @Environment(ReaderStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @Environment(ListProgress.self) private var progress
    @AppStorage("listAutoV16") private var enabled = true
    @AppStorage("listEngine") private var engine: TranslationProvider = .apple
    @AppStorage("translationProvider") private var reader: TranslationProvider = .apple
    @AppStorage("target") private var target: Language = .chinese
    let rows: [Story]
    let generation: UUID
    let newest: Bool

    private struct Trigger: Equatable {
        let active: Bool
        let choice: ListLanguage
        let revision: Int
        let generation: UUID
        let newest: Bool
        let retry: UUID
    }
    private struct AppleJob: Identifiable {
        let id = UUID()
        let run: UUID
        let group: ListGroup
        let choice: ListLanguage
    }

    @State private var current: AppleJob?
    @State private var remaining: [ListGroup] = []
    @State private var lastRetry: UUID?
    @State private var unavailable: Set<String> = []
    @State private var coolDown: Date?
    @State private var ticket = UUID()

    var body: some View {
        let choice = ListLanguage(target: target.rawValue, engine: engine == .googleFree ? .googleFree : .apple, reader: reader)
        let trigger = Trigger(active: enabled && phase != .background && !store.locked,
                              choice: choice, revision: store.listRevision, generation: generation,
                              newest: newest, retry: progress.retry)
        Color.clear
            .background {
                if let current {
                    let src = current.group.language
                    let config = TranslationSession.Configuration(
                        source: src == "und" ? nil : Locale.Language(identifier: src),
                        target: Locale.Language(identifier: current.choice.target))
                    Color.clear
                        .translationTask(config) { session in
                            await runApple(session, job: current)
                        }
                        .id(current.id)
                }
            }
            .task(id: trigger) { await begin(trigger) }
            .onDisappear {
                if store.listOwner == ticket { store.listOwner = nil }
                current = nil
            }
    }

    private func valid(_ run: UUID) -> Bool {
        !Task.isCancelled && run == ticket && store.listOwner == run && enabled
    }

    @MainActor private func begin(_ trigger: Trigger) async {
        if store.listOwner == ticket { store.listOwner = nil }
        current = nil
        remaining = []
        progress.reset()
        let run = UUID()
        ticket = run
        guard trigger.active else { return }
        if lastRetry != trigger.retry {
            lastRetry = trigger.retry
            unavailable = []
            coolDown = nil
        }
        do {
            // Coalesce launch, refresh and rapid sidebar changes.
            try await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, run == ticket else { return }
            store.listOwner = run
            let choice = trigger.choice
            let priority = rows.map(\.id)
            let plan = try await ListPlanner.plan(store.data.stories, priority: priority, choice: choice) { sample in
                NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue
            }
            guard valid(run), !plan.isEmpty else { return }
            progress.total = plan.reduce(0) { $0 + $1.count }
            progress.running = true
            if choice.engine == .googleFree {
                if let coolDown, coolDown > Date() {
                    progress.running = false
                    progress.error = "Google 请求已暂停。可稍后重试或切换至 Apple。"
                    return
                }
                let translator = GoogleFree(language: choice.target)
                for group in plan {
                    for batch in group.batches {
                        guard valid(run) else { return }
                        if progress.finished > 0 { try await Task.sleep(for: .milliseconds(850)) }
                        guard valid(run) else { return }
                        let output = try await translator.translate(batch.lines)
                        guard valid(run) else { return }
                        store.saveList(try batch.resolve(output), choice: choice)
                        progress.finished += batch.items.count
                    }
                }
                progress.running = false
            } else {
                remaining = plan.reversed()
                advance(run, choice: choice)
            }
        } catch {
            guard valid(run) else { return }
            progress.running = false
            coolDown = Date().addingTimeInterval(300)
            progress.error = error.localizedDescription
        }
    }

    private func advance(_ run: UUID, choice: ListLanguage) {
        guard valid(run) else { return }
        while let group = remaining.popLast() {
            if unavailable.contains(group.language + ":" + choice.target) {
                progress.error = "部分语言未完成翻译，请检查语言包或切换列表引擎。"
                continue
            }
            current = AppleJob(run: run, group: group, choice: choice)
            return
        }
        current = nil
        progress.running = false
    }

    @MainActor private func runApple(_ session: TranslationSession, job: AppleJob) async {
        guard valid(job.run), current?.id == job.id else { return }
        let pair = job.group.language + ":" + job.choice.target
        do {
            if job.group.language != "und" {
                let status = await LanguageAvailability().status(
                    from: Locale.Language(identifier: job.group.language),
                    to: Locale.Language(identifier: job.choice.target))
                guard valid(job.run), current?.id == job.id else { return }
                if status == .unsupported { throw TranslationError.unsupportedLanguagePairing }
                if status == .supported { try await session.prepareTranslation() }
            }
            for batch in job.group.batches {
                guard valid(job.run), current?.id == job.id else { return }
                let requests = batch.lines.enumerated().map {
                    TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
                }
                let replies = try await session.translations(from: requests)
                guard valid(job.run), current?.id == job.id else { return }
                let ordered = try batch.ordered(replies.map { ($0.clientIdentifier, $0.targetText) })
                store.saveList(try batch.resolve(ordered), choice: job.choice)
                progress.finished += batch.items.count
            }
        } catch {
            guard valid(job.run), current?.id == job.id else { return }
            unavailable.insert(pair)
            progress.error = "Apple 未完成部分列表翻译（\(job.group.language)）。请检查语言包或切换列表引擎。"
        }
        advance(job.run, choice: job.choice)
    }
}

struct ListTranslationNotice: View {
    @Environment(ListProgress.self) private var progress
    @AppStorage("listAutoV16") private var enabled = true
    @AppStorage("listEngine") private var engine: TranslationProvider = .apple
    @Binding var sheet: PageSheet?

    var body: some View {
        if enabled && (progress.running || progress.error != nil) {
            HStack(spacing: 7) {
                if progress.running {
                    ProgressView().controlSize(.small)
                    Text("\(engine.name) 正在翻译列表")
                    Spacer(minLength: 0)
                    Text("\(progress.finished)/\(progress.total)").monospacedDigit()
                } else if let error = progress.error {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    Text(error).lineLimit(3).help(error)
                    Spacer(minLength: 0)
                    Button("重试") { progress.retry = UUID() }
                    Button("设置") { sheet = .settings }
                }
            }
            .font(.caption).buttonStyle(.borderless)
            .padding(.horizontal, 12).padding(.vertical, 7).background(.bar)
        }
    }
}

struct ListTranslationPreferences: View {
    @AppStorage("listAutoV16") private var enabled = true
    @AppStorage("listEngine") private var engine: TranslationProvider = .apple
    @AppStorage("listTranslated") private var showCache = false
    var body: some View {
        Section {
            Toggle("自动翻译列表标题和摘要", isOn: $enabled)
            if enabled {
                Picker("列表翻译引擎", selection: $engine) {
                    Text("Apple 翻译").tag(TranslationProvider.apple)
                    Text("Google 免费（免密钥）").tag(TranslationProvider.googleFree)
                }
            } else {
                Toggle("显示已有列表译文", isOn: $showCache)
            }
        } header: { Text("文章列表") } footer: {
            if enabled && engine == .googleFree {
                Text("打开应用或刷新时，会将订阅库中未译的标题和摘要分批发送到 Google 非官方接口，可能限流。不会提交整篇文章或改用付费 API。")
            } else if enabled {
                Text("优先翻译当前列表，再补齐其他来源。目标语言与正文一致，首次使用可能需要下载 Apple 语言包。列表翻译不影响未读状态。")
            } else {
                Text("关闭后停止自动翻译列表。打开文章时是否翻译正文由下方设置决定。")
            }
        }
    }
}
