import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Each presentation owns one in-memory site data store; it is discarded on close.
// This view only displays the provider's page. It never reads the DOM or injects scripts.
struct WebTranslationSheet: View {
    let provider: TranslationProvider
    let target: Language
    let pages: [String]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var page = 0
    @State private var copied = false
    @State private var reload = 0
    @State private var status: LoadStage = .loading
    @State private var store = WKWebsiteDataStore.nonPersistent()

    init(provider: TranslationProvider, target: Language, lines: [String]) {
        self.provider = provider
        self.target = target
        pages = WebPages(lines: lines).pages
    }

    private var source: String { pages[page] }
    private var url: URL? {
        guard let pageURL = provider.website(source, target: target.rawValue),
              pageURL.absoluteString.utf8.count <= 2048 else {
            return provider.website("", target: target.rawValue)
        }
        return pageURL
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack { navigation; Spacer(minLength: 12); actions }.fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 10) { navigation; actions }
                }.padding(.horizontal, 14).padding(.vertical, 10).buttonStyle(.borderless)
                Divider()
                if let url {
                    ZStack(alignment: .top) {
                        TranslationBrowser(url: url, store: store, stage: $status)
                            .id("\(page)-\(reload)")
                        if status == .loading {
                            ProgressView().progressViewStyle(.linear).frame(maxWidth: .infinity)
                        } else if status == .failed {
                            ContentUnavailableView {
                                Label("未能载入翻译页", systemImage: "network.slash")
                            } description: {
                                Text("请检查网络，或复制这一段文字到浏览器翻译。")
                            } actions: {
                                Button("重新载入") { refresh() }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
                        }
                    }
                }
                Divider()
                Text("每次翻页只发送当前段落。如网页没有填入原文，可点「复制原文」后粘贴到输入框。")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .navigationTitle(provider.name + " 翻译 · " + target.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 945, maxWidth: 1350, minHeight: 405, idealHeight: 620, maxHeight: 1000)
        #endif
    }

    private var navigation: some View {
        HStack(spacing: 14) {
            Button { change(-1) } label: { Label("上一段", systemImage: "chevron.left") }
                .labelStyle(.iconOnly).disabled(page == 0)
            Text("\(page + 1) / \(pages.count)").monospacedDigit().font(.subheadline)
            Button { change(1) } label: { Label("下一段", systemImage: "chevron.right") }
                .labelStyle(.iconOnly).disabled(page + 1 >= pages.count)
        }.fixedSize()
    }
    private var actions: some View {
        HStack(spacing: 16) {
            Button(action: copySource) {
                Label(copied ? "已复制" : "复制原文", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            Button(action: refresh) { Label("重新载入", systemImage: "arrow.clockwise") }.labelStyle(.iconOnly)
            Button { if let url { openURL(url) } } label: {
                Label("在浏览器中打开", systemImage: "safari")
            }.labelStyle(.iconOnly).help("在浏览器中打开，网址含本段原文")
        }.fixedSize()
    }
    private func change(_ delta: Int) {
        guard pages.indices.contains(page + delta) else { return }
        copied = false
        status = .loading
        page += delta
    }
    private func refresh() {
        status = .loading
        reload += 1
    }
    private func copySource() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
        #else
        UIPasteboard.general.string = source
        #endif
        copied = true
    }
}

private enum LoadStage { case loading, ready, failed }

#if os(macOS)
private typealias PlatformBrowser = NSViewRepresentable
#else
private typealias PlatformBrowser = UIViewRepresentable
#endif

private struct TranslationBrowser: PlatformBrowser {
    let url: URL
    let store: WKWebsiteDataStore
    @Binding var stage: LoadStage

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let stage: Binding<LoadStage>
        init(_ binding: Binding<LoadStage>) { stage = binding }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { stage.wrappedValue = .ready }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { stage.wrappedValue = .failed }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { stage.wrappedValue = .failed }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { stage.wrappedValue = .failed }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, url.scheme == "https", let host = url.host?.lowercased() else { return .cancel }
            if action.targetFrame?.isMainFrame == false { return .allow }
            let allowed = ["google.com", "google.com.hk", "bing.com", "microsoft.com"]
            guard allowed.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
                if stage.wrappedValue == .loading { stage.wrappedValue = .failed }
                return .cancel
            }
            return .allow
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($stage) }
    private func create(_ context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25))
        return view
    }
    private static func teardown(_ view: WKWebView) {
        view.navigationDelegate = nil
        view.stopLoading()
    }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { create(context) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { teardown(view) }
    #else
    func makeUIView(context: Context) -> WKWebView { create(context) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { teardown(view) }
    #endif
}

// Fetch the provider's attribution artwork only for a new Google API result.
// The static request has no article data, referrer or API key. Reopening a
// cached article offline only consults the local file.
private actor GoogleAttributionAssets {
    static let shared = GoogleAttributionAssets()
    func data(allowNetwork: Bool) async -> Data? {
        let file = URL.cachesDirectory.appendingPathComponent("TideRead/GoogleTranslationCredit.png")
        if let data = try? Data(contentsOf: file) { return data }
        guard allowNetwork,
              let url = URL(string: "https://docs.cloud.google.com/static/translate/images/text-attribution.png"),
              let response = try? await Transport.perform(URLRequest(url: url, timeoutInterval: 8)),
              response.response.statusCode == 200,
              response.data.count < 250_000,
              response.data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? response.data.write(to: file, options: .atomic)
        return response.data
    }
}

struct GoogleAttribution: View {
    let freshlyTranslated: Bool
    @State private var artwork: Image?

    var body: some View {
        Link(destination: URL(string: "https://translate.google.com/")!) {
            if let artwork {
                // Show the full-colour first badge in the official three-row sheet.
                artwork.resizable().scaledToFit().frame(width: 184)
                    .frame(height: 30, alignment: .top).clipped().background(.white)
                    .accessibilityLabel("Powered by Google Translate")
            } else {
                Text("Powered by Google Translate").foregroundStyle(.secondary)
            }
        }
        .task(id: freshlyTranslated) {
            guard let data = await GoogleAttributionAssets.shared.data(allowNetwork: freshlyTranslated) else { return }
            #if os(macOS)
            if let image = NSImage(data: data) { artwork = Image(nsImage: image) }
            #else
            if let image = UIImage(data: data) { artwork = Image(uiImage: image) }
            #endif
        }
    }
}
