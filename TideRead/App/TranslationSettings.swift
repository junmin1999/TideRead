import SwiftUI
import Security

// Serialize Keychain calls off the UI thread. macOS uses the user's login
// keychain so the locally signed Mac build needs no shared access group.
actor TranslationVault {
    static let shared = TranslationVault()

    private func query(_ provider: TranslationProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "app.tideread.local.reader") + ".translation",
         kSecAttrAccount as String: provider.rawValue]
    }

    func load(_ provider: TranslationProvider) throws -> ServiceCredential {
        var match = query(provider)
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(match as CFDictionary, &found) == errSecSuccess,
              let bytes = found as? Data,
              let item = try? JSONDecoder().decode(ServiceCredential.self, from: bytes)
        else { throw ServiceFailure.storage }
        return try ServiceCredential(key: item.key, region: item.region)
    }

    func save(_ item: ServiceCredential, for provider: TranslationProvider) throws {
        let match = query(provider)
        let data = try JSONEncoder().encode(item)
        var fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrLabel as String: "汐读 · \(provider.service)"]
        #if os(iOS)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        var status = SecItemUpdate(match as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            let record = match.merging(fields) { _, value in value }
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ServiceFailure.storage }
    }

    func delete(_ provider: TranslationProvider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ServiceFailure.storage }
    }
}

struct TranslationSettings: View {
    @AppStorage("translationProvider") private var provider: TranslationProvider = .apple
    @AppStorage("target") private var target: Language = .chinese
    @AppStorage("readerMode") private var preferred: ReadingMode = .bilingual
    @AppStorage("automatic") private var automatic = false
    @AppStorage(TranslationProvider.googleFree.autoKey) private var freeAuto = false
    @State private var configure: TranslationProvider?

    var body: some View {
        Section {
            Picker("正文翻译引擎", selection: $provider) {
                ForEach(TranslationProvider.allCases) { option in
                    Text(option.menuTitle).tag(option)
                }
            }
            Picker("目标语言", selection: $target) {
                ForEach(Language.allCases) { language in Text(language.title).tag(language) }
            }
            if provider == .apple {
                Toggle("打开文章时自动翻译正文", isOn: $automatic)
            } else if provider == .googleFree {
                Toggle("打开文章时自动翻译正文", isOn: $freeAuto)
                FreeConnectionTest()
            } else {
                CloudChoice(provider: provider) { configure = provider }.id(provider)
            }
            Picker("应用内译文", selection: $preferred) {
                Text("逐段对照").tag(ReadingMode.bilingual)
                Text("只看译文").tag(ReadingMode.translated)
            }
        } header: { Text("正文翻译") } footer: {
            if provider == .apple {
                Text("首次使用 Apple 翻译时，系统可能提示下载语言包。译文保存在本机。")
            } else if provider == .googleFree {
                Text("使用非官方接口，无需填写密钥。翻译时会分批将标题和正文发送至 Google。开启自动翻译后，打开外文就会发送。接口可能限流或失效，不会转用付费接口。")
            } else {
                Text("网页模式无需密钥，点「网页翻译」后逐段打开服务商页面。配置 \(provider.service) 密钥后可在文中对照阅读，API 按服务商规则计费。")
            }
        }
        .sheet(item: $configure) { service in APIKeySheet(provider: service) }
    }
}

private struct CloudChoice: View {
    let provider: TranslationProvider
    let configure: () -> Void
    @AppStorage private var revision: String
    @AppStorage private var autoTranslate: Bool

    init(provider: TranslationProvider, configure: @escaping () -> Void) {
        self.provider = provider
        self.configure = configure
        _revision = AppStorage(wrappedValue: "", provider.credentialRevisionKey)
        _autoTranslate = AppStorage(wrappedValue: false, provider.autoKey)
    }
    var body: some View {
        Button(action: configure) {
            HStack {
                Label(revision.isEmpty ? "配置 API 密钥" : "管理 API 密钥", systemImage: "key")
                Spacer()
                Text(revision.isEmpty ? "网页模式" : "已保存")
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
        if !revision.isEmpty {
            Toggle("自动使用 \(provider.name) 翻译", isOn: $autoTranslate)
            Text("启用后，打开外文时会自动将标题和当前正文发送给 \(provider.service)，可能产生费用。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct APIKeySheet: View {
    let provider: TranslationProvider
    @Environment(\.dismiss) private var dismiss
    @AppStorage private var revision: String
    @AppStorage private var autoTranslate: Bool
    @State private var secret = ""
    @State private var region: String
    @State private var busy = false
    @State private var test: Task<Void, Never>?
    @State private var message: String?
    @State private var success = false
    @State private var confirmRemoval = false

    init(provider: TranslationProvider) {
        self.provider = provider
        _revision = AppStorage(wrappedValue: "", provider.credentialRevisionKey)
        _autoTranslate = AppStorage(wrappedValue: false, provider.autoKey)
        _region = State(initialValue: provider == .bing ? UserDefaults.standard.string(forKey: "translator.azureRegion") ?? "" : "")
    }

    private var saved: Bool { !revision.isEmpty }
    private var canSubmit: Bool { !busy && (saved || !secret.trimmed.isEmpty) }
    private var helpURL: URL {
        URL(string: provider == .google
            ? "https://console.cloud.google.com/apis/library/translate.googleapis.com"
            : "https://portal.azure.com/")!
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(saved ? "留空沿用已保存的密钥" : "输入 API 密钥", text: $secret)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    if provider == .bing {
                        TextField("区域代码，如 eastasia", text: $region)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                    }
                    Link(provider == .google ? "打开 Google Cloud 控制台" : "打开 Azure 门户", destination: helpURL)
                } header: { Text(provider.service) } footer: {
                    Text(provider == .google
                        ? "请启用 Cloud Translation API（Basic v2），创建仅允许调用该服务的 API 密钥。"
                        : "使用 Azure Translator 的密钥。区域资源按「密钥和终结点」填写区域，全球单服务资源可留空。")
                }
                Section {
                    HStack {
                        Button("测试连接") { testConnection() }.disabled(!canSubmit)
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if let message {
                        Label(message, systemImage: success ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .font(.callout).foregroundStyle(success ? Color.green : Color.orange)
                    }
                    if saved {
                        Button("删除密钥", role: .destructive) { confirmRemoval = true }.disabled(busy)
                    }
                } footer: {
                    Text("测试只翻译「Hello」。密钥保存在本机钥匙串。翻译时会向服务商发送文章标题和正文，可能产生费用。保存后自动翻译默认关闭。")
                }
            }
            .formStyle(.grouped)
            .disabled(busy && test == nil)
            .navigationTitle(provider.name + " 翻译")
            #if os(macOS)
            .frame(minWidth: 415, idealWidth: 465, minHeight: 390, idealHeight: 480)
            #else
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy && test == nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { update(remove: false) }.disabled(!canSubmit)
                }
            }
        }
        .interactiveDismissDisabled(busy && test == nil)
        .onChange(of: secret) { _, _ in clearTest() }
        .onChange(of: region) { _, _ in clearTest() }
        .onDisappear { test?.cancel(); secret = "" }
        .alert("删除 \(provider.name) 密钥？", isPresented: $confirmRemoval) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { update(remove: true) }
        } message: { Text("将关闭此服务的自动翻译，保留本机已有译文。仍可使用网页翻译。") }
    }

    private func draft() async throws -> ServiceCredential {
        var key = secret
        if key.trimmed.isEmpty && saved { key = try await TranslationVault.shared.load(provider).key }
        return try ServiceCredential(key: key, region: region)
    }

    private func clearTest() {
        if test != nil {
            test?.cancel()
            test = nil
            busy = false
        }
        message = nil
        success = false
    }

    private func testConnection() {
        clearTest()
        busy = true
        test = Task {
            do {
                let item = try await draft()
                let api = CloudTranslation(provider: provider, credential: item, language: "zh-Hans")
                _ = try await api.translate(["Hello"])
                try Task.checkCancellation()
                success = true
                message = "连接成功，服务已返回译文。"
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            busy = false
            test = nil
        }
    }

    private func update(remove: Bool) {
        clearTest()
        busy = true
        Task {
            defer { busy = false }
            do {
                if remove {
                    try await TranslationVault.shared.delete(provider)
                    if provider == .bing { UserDefaults.standard.removeObject(forKey: "translator.azureRegion") }
                } else {
                    let item = try await draft()
                    try await TranslationVault.shared.save(item, for: provider)
                    if provider == .bing { UserDefaults.standard.set(item.region, forKey: "translator.azureRegion") }
                }
                autoTranslate = false
                revision = remove ? "" : UUID().uuidString
                dismiss()
            } catch { message = error.localizedDescription }
        }
    }
}

private struct FreeConnectionTest: View {
    @State private var testing = false
    @State private var message: String?
    @State private var success = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button("测试免密钥翻译") { testing = true }.disabled(testing)
                Spacer()
                if testing { ProgressView().controlSize(.small) }
                else if message == nil { Text("仅发送 Hello").foregroundStyle(.secondary).font(.caption) }
            }
            if let message {
                Label(message, systemImage: success ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(.callout).foregroundStyle(success ? Color.green : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: testing) {
            guard testing else { return }
            message = nil
            defer { testing = false }
            do {
                let reply = try await GoogleFree(language: "zh-Hans").translate(["Hello"])
                guard !Task.isCancelled else { return }
                success = true
                message = "连接成功 · Hello → " + (reply.first ?? "").limited(60)
            } catch {
                guard !Task.isCancelled else { return }
                success = false
                message = error.localizedDescription
            }
        }
    }
}
