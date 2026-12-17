import SwiftUI
import UniformTypeIdentifiers

struct CloudSettings: View {
    @Environment(ReaderStore.self) private var store
    @State private var picker = false
    @State private var stopping = false
    private var link: CloudLink? { store.data.cloudLink }

    var body: some View {
        Section {
            if let link {
                LabeledContent("同步文件夹", value: link.name)
                HStack {
                    if store.syncing {
                        ProgressView().controlSize(.small)
                        Text("正在合并书库…")
                    } else if let date = store.lastCheck {
                        Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                        Text("上次检查 " + date.formatted(date: .abbreviated, time: .standard))
                    } else {
                        Text("等待首次同步").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("立即同步") { Task { await store.syncNow() } }
                        .buttonStyle(.borderless).disabled(store.syncing)
                }
                if store.syncFiles > 0 && !store.verifiedCloud {
                    Label("系统未确认这是 iCloud 云盘目录，请核对文件夹位置。", systemImage: "icloud.slash")
                        .font(.callout).foregroundStyle(.orange)
                }
                if store.syncFiles > 0 {
                    Text("已读取或写入 \(store.syncFiles) 份同步文件。跨设备传输由云盘完成。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("重新选择文件夹…") { picker = true }
                    Spacer()
                    Button("断开同步", role: .destructive) { stopping = true }
                }.buttonStyle(.borderless).disabled(store.syncing || store.locked)
            } else {
                Text("在 iCloud 云盘中新建一个私人文件夹，例如「汐读」。每台设备首次使用时选择同一个文件夹。")
                    .fixedSize(horizontal: false, vertical: true)
                Button { picker = true } label: {
                    Label(store.syncing ? "正在备份书库…" : "选择同步文件夹…", systemImage: "folder.badge.plus")
                }.disabled(store.syncing || store.locked)
            }
            if let message = store.syncError {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Label("iCloud 云盘同步", systemImage: "icloud")
        } footer: {
            Text("选择后自动合并订阅、分组、关键词、已读状态与收藏摘要。首次合并前会备份本机书库。文件包含订阅地址和可能的私人令牌，请勿使用共享文件夹。选择本机目录只会保存到本机。")
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                Task { await store.enableSync(url) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    store.syncError = "未能选择文件夹，请重新选择。"
                }
            }
        }
        .confirmationDialog("断开这台设备的同步？", isPresented: $stopping, titleVisibility: .visible) {
            Button("断开同步", role: .destructive) { store.disconnect() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机书库和云盘文件都会保留。尚未写入云盘的操作可能无法传到其他设备。")
        }
    }
}
