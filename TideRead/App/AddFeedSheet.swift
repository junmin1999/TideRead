import SwiftUI
#if os(macOS)
import AppKit
#endif

struct AddFeedSheet: View {
    @Environment(ReaderStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let added: (UUID) -> Void
    @State private var url = ""
    @State private var work: Task<Void, Never>?
    @State private var failure: String?
    @FocusState private var focused: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif

    private var action: SubscriptionInput { SubscriptionInput(url, feeds: store.data.feeds) }
    private var busy: Bool { work != nil }
    private var stacked: Bool {
        #if os(macOS)
        false
        #else
        width == .compact || typeSize.isAccessibilitySize
        #endif
    }

    var body: some View {
        Group {
            #if os(macOS)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("添加订阅").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("取消", action: close).keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 20).padding(.top, 17).padding(.bottom, 14)
                contents
            }
            .frame(minWidth: 400, idealWidth: 570, maxWidth: 760,
                   minHeight: 256, idealHeight: 450, maxHeight: 620, alignment: .topLeading)
            .presentationSizing(.fitted)
            .onAppear { focused = true }
            #else
            NavigationStack {
                VStack(alignment: .leading, spacing: 0) {
                    contents
                }
                .padding(.top, 10)
                .navigationTitle("添加订阅")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", action: close) }
                }
            }
            #endif
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var contents: some View {
        VStack(alignment: .leading, spacing: 9) {
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
            layout {
                addressField
                primaryButton
            }
            feedback
                .font(.callout)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 15)
        .fixedSize(horizontal: false, vertical: true)
        Divider()
        Text("推荐订阅").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 20).padding(.top, 13).padding(.bottom, 5)
            .accessibilityAddTraits(.isHeader)
        // Keep the composer and confirmation action outside the scrolling list.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(FeedChoice.options) { choice in
                    recommendation(choice)
                    if choice.id != FeedChoice.options.last?.id { Divider().padding(.leading, 44) }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var addressField: some View {
        HStack(spacing: 8) {
            Image(systemName: "link").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("订阅地址", text: $url, prompt: Text("粘贴网站或订阅源网址"), axis: .horizontal)
                .labelsHidden()
                .accessibilityLabel("网站或订阅源网址")
                .textFieldStyle(.plain)
                .multilineTextAlignment(.leading)
                .lineLimit(1)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .focused($focused)
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .submitLabel(.go)
                #endif
                .onChange(of: url) { _, _ in failure = nil }
                .onSubmit { perform(action) }
                .disabled(busy)
            if busy {
                ProgressView().controlSize(.small)
            } else if url.isEmpty {
                #if os(macOS)
                Button("粘贴") {
                    if let value = NSPasteboard.general.string(forType: .string)?.trimmed.nonempty {
                        url = value
                    } else if let value = NSPasteboard.general.string(forType: .URL) {
                        url = value
                    } else { failure = "剪贴板中没有可粘贴的网址。" }
                    focused = true
                }
                .buttonStyle(.borderless).fixedSize().help("从剪贴板粘贴网址")
                #else
                PasteButton(payloadType: String.self) { values in
                    if let value = values.first { url = value.trimmed }
                }.labelStyle(.iconOnly).controlSize(.small)
                #endif
            } else {
                Button { url = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary).frame(minWidth: 20, minHeight: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("清空网址").help("清空网址")
            }
        }
        .padding(.horizontal, 11)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: stacked ? 44 : 36)
        .background(.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused ? Color.accentColor : Color.secondary.opacity(0.36), lineWidth: focused ? 1.6 : 1)
                .allowsHitTesting(false)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private var primaryButton: some View {
        let intent = action
        return Button { perform(intent) } label: {
            Text(busy ? "订阅中" : intent.button)
                .fontWeight(.semibold).lineLimit(1)
                .frame(minWidth: 52, maxWidth: stacked ? .infinity : nil, minHeight: 20)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .fixedSize(horizontal: !stacked, vertical: true)
        .disabled(busy || intent == .empty)
    }

    @ViewBuilder private var feedback: some View {
        if let failure {
            Text(failure).foregroundStyle(.red).textSelection(.enabled)
        } else if busy {
            Text("正在获取订阅内容…").foregroundStyle(.secondary)
        } else if case .open(_, let title) = action {
            Text("已订阅「" + title + "」，可以直接打开。").foregroundStyle(.secondary).lineLimit(2)
        } else {
            Text("支持 RSS、Atom 和 JSON Feed，也可以粘贴网站首页。").foregroundStyle(.secondary)
        }
    }

    private func recommendation(_ choice: FeedChoice) -> some View {
        let intent = SubscriptionInput(choice.url, feeds: store.data.feeds)
        let subscribed: Bool
        if case .open = intent { subscribed = true } else { subscribed = false }
        return Button {
            if !subscribed { url = choice.url }
            perform(intent)
        } label: {
            HStack(spacing: 12) {
                FeedGlyph(title: choice.name, size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(choice.name).font(.headline).lineLimit(1)
                    Text(choice.topic).foregroundStyle(.secondary).font(.caption)
                }
                Spacer(minLength: 4)
                Image(systemName: subscribed ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title3).foregroundStyle(subscribed ? Color.secondary : Color.accentColor)
            }
            .padding(.vertical, 9).padding(.trailing, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(busy)
        .help(subscribed ? "打开此订阅" : "添加订阅")
        .accessibilityHint(subscribed ? "已订阅，打开此来源" : "添加订阅")
    }

    private func close() {
        work?.cancel()
        dismiss()
    }

    private func perform(_ intent: SubscriptionInput) {
        guard !busy else { return }
        switch intent {
        case .empty: focused = true
        case .invalid:
            failure = "请填写一个有效的网站或订阅源网址。"
            focused = true
        case .open(let id, _):
            added(id)
            dismiss()
        case .add(let address):
            failure = nil
            focused = false
            work = Task {
                defer { work = nil }
                do {
                    let id = try await store.add(address.absoluteString)
                    guard !Task.isCancelled else { return }
                    added(id)
                    dismiss()
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = error.localizedDescription
                    focused = true
                }
            }
        }
    }
}
