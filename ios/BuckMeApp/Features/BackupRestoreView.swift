import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct BackupRestoreView: View {
    @Environment(\.modelContext) private var context
    @State private var importing = false
    @State private var reading = false
    @State private var pending: PortableLedger?
    @State private var message: String?

    var body: some View {
        Button {
            importing = true
        } label: {
            Label(reading ? "正在校验备份…" : "从 JSON 恢复到空账本", systemImage: "square.and.arrow.down")
        }
        .disabled(reading)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case let .success(url) = result else { return }
            reading = true
            Task {
                defer { reading = false }
                do {
                    pending = try await Task.detached {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return try PortableLedger.read(Data(contentsOf: url, options: .mappedIfSafe))
                    }.value
                } catch { message = error.localizedDescription }
            }
        }
        .alert("确认恢复到本机？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { backup in
            Button("取消", role: .cancel) {}
            Button("确认恢复") {
                do {
                    try backup.restore(in: context, sync: .shared, recurring: .shared)
                    message = "已恢复到本机。请先核对账本，再按需配置同步。"
                } catch { message = error.localizedDescription }
            }
        } message: { backup in
            let deleted = backup.transactions.filter { $0.deletedAt != nil }.count
            let details = backup.settings.map { "每月 \($0.cycleStartDay) 日起算，固定账 \($0.recurringRules.count) 项。启用中的规则下次打开会按进度补记。" }
                ?? "旧版备份不含固定账和金库目标，周期按自然月恢复。"
            Text("有效流水 \(backup.transactions.count - deleted) 笔，已删除 \(deleted) 笔，分类 \(backup.categories.count) 项。\(details) 恢复会采用备份中的预算，不会启用同步。")
        }
        .alert("恢复账本", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("知道了") { message = nil }
        } message: { Text(message ?? "") }
    }
}
