import CoreTransferable
import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var haptics = HapticChoreographer.shared
    @ObservedObject private var sync = SyncManager.shared
    @ObservedObject private var gemini = GeminiSettings.shared
    @ObservedObject private var recurring = RecurringStore.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @ObservedObject private var lock = AppLockManager.shared
    @Query private var categories: [BuckMeCategory]
    @State private var settingLock = false

    var body: some View {
        List {
            Section {
                statusCard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section("账本与智能") {
                NavigationLink { BudgetCycleSettingsView() } label: {
                    menuRow("预算与周期", symbol: "calendar", color: .indigo,
                            value: "\(privacy.mask(CurrencyFormat.shortYuan(sync.config.monthlyBudgetCents))) · 每月 \(sync.config.cycleStartDay) 日")
                }
                NavigationLink { CategoryManagerView() } label: {
                    menuRow("分类管理", symbol: "square.grid.2x2.fill", color: .orange, value: categoryCounts)
                }
                NavigationLink { RecurringRulesView() } label: {
                    menuRow("周期固定账", symbol: "repeat", color: .teal,
                            value: "\(recurring.rules.filter(\.isEnabled).count) 项")
                }
                NavigationLink { GeminiSettingsView() } label: {
                    menuRow("Gemini 智能分类", symbol: "sparkles", color: BuckMeTheme.purple,
                            value: gemini.isConfigured ? gemini.model.shortName : "未配置",
                            dot: gemini.isActive ? BuckMeTheme.purple : nil)
                }
            }
            Section("同步与备份") {
                NavigationLink { SyncSettingsView() } label: {
                    menuRow("云端与电脑同步", symbol: "icloud.fill", color: .blue,
                            value: sync.connectionTitle, dot: sync.connectionColor)
                }
                ShareLink(item: backup(.csv), preview: SharePreview("buckme 账单.csv")) {
                    menuRow("导出账单表格（CSV）", symbol: "tablecells", color: .green)
                }
                .disabled(privacy.hideAmounts)
                ShareLink(item: backup(.json), preview: SharePreview("buckme 账本.json")) {
                    menuRow("备份账本与固定账（JSON）", symbol: "square.and.arrow.up", color: .indigo)
                }
                .disabled(privacy.hideAmounts)
                BackupRestoreView()
                Text(privacy.hideAmounts ? "显示金额后可导出。文件包含真实金额和备注。" : "CSV 仅含有效流水。JSON 另含删除记录、分类、预算周期、金库目标、课费汇总与固定账进度，不含密钥、商户记忆或同步连接。请妥善保管明文文件。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                NavigationLink { SoundHapticLabView() } label: {
                    menuRow("声触实验室", symbol: "waveform", color: .pink, value: "手感 · \(haptics.hapticLevel.titleZh)")
                }
                Toggle("启动时隐藏金额", isOn: $privacy.hideOnLaunch)
                Toggle("Face ID 锁定", isOn: Binding(get: { lock.lockEnabled }, set: setLock))
                    .disabled(settingLock)
                if !BuckMeWidgetSnapshot.hasSharedContainer {
                    Text("小组件共享容器不可用。请检查重签后的 App Group。").font(.footnote)
                } else if privacy.hideAmounts || privacy.hideOnLaunch || lock.lockEnabled {
                    Text("应用锁或金额保护开启期间，小组件不展示账本金额。").font(.footnote)
                }
                if let message = lock.authError, !lock.lockEnabled {
                    Text(message).font(.caption).foregroundStyle(BuckMeTheme.muted)
                }
            } header: {
                Text("声触与隐私")
            } footer: {
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                Text("buckme v\(version) · 零广告，不推理财，不收全福银行式手续费。")
                    .frame(maxWidth: .infinity).padding(.top, 18)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden).background(BuckMeTheme.canvas)
        .tint(BuckMeTheme.purpleDark)
        .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }

    private var statusCard: some View {
        BuckMeHeroCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    BuckMeMascotView(mood: .hopeful, size: 50).accessibilityHidden(true)
                    Text("buckme").font(.system(.title, design: .rounded, weight: .heavy))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { statusPills }
                    VStack(alignment: .leading, spacing: 4) { statusPills }
                }
            }
        }
    }

    @ViewBuilder private var statusPills: some View {
        pill(sync.lastConnectionSucceeded == true && !sync.isSyncing ? "云同步已连" : sync.connectionTitle)
        pill(gemini.isActive ? "Gemini 已开启" : "本地识别")
        pill(haptics.soundLevel == .off && haptics.hapticLevel == .off ? "静音" : "声触已开")
    }

    private func pill(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).fixedSize().buckMeHeroCapsule()
    }

    private var categoryCounts: String {
        let active = categories.filter { !$0.isArchived }
        return "\(active.filter { $0.kindRaw == "expense" }.count) 支出 · \(active.filter { $0.kindRaw == "income" }.count) 收入"
    }

    private func menuRow(_ title: String, symbol: String, color: Color, value: String? = nil, dot: Color? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                .foregroundStyle(color).frame(width: 30, height: 30)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            Text(title).foregroundStyle(BuckMeTheme.ink)
            Spacer(minLength: 3)
            if let value {
                HStack(spacing: 5) {
                    if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                    Text(value).font(.footnote).foregroundStyle(BuckMeTheme.muted).multilineTextAlignment(.trailing)
                }
            }
        }
        .padding(.vertical, 3).contentShape(Rectangle())
    }

    private func setLock(_ enabled: Bool) {
        settingLock = true
        Task {
            _ = await lock.setLockEnabled(enabled)
            settingLock = false
        }
    }

    private func backup(_ format: LedgerBackup.Format) -> LedgerBackup {
        let container = context.container
        return LedgerBackup(format: format) {
            let context = container.mainContext
            let rows = try context.fetch(FetchDescriptor<BuckMeTransaction>())
            let categories = try context.fetch(FetchDescriptor<BuckMeCategory>())
            switch format {
            case .csv:
                return Data(LedgerCSVExporter.export(transactions: rows, categories: categories).utf8)
            case .json:
                let backup = try PortableLedger(transactions: rows, categories: categories,
                                                config: SyncManager.shared.config, rules: RecurringStore.shared.rules)
                return try SyncWire.encode(backup)
            }
        }
    }
}

private struct LedgerBackup: Transferable {
    enum Format: Sendable { case csv, json }
    let format: Format
    let contents: @MainActor @Sendable () throws -> Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { (backup: LedgerBackup) in try await backup.file() }
            .exportingCondition { $0.format == .csv }
        FileRepresentation(exportedContentType: .json) { (backup: LedgerBackup) in try await backup.file() }
            .exportingCondition { $0.format == .json }
    }

    private func file() async throws -> SentTransferredFile {
        let data = try await contents()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(format == .csv ? "buckme-账单.csv" : "buckme-账本.json")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return SentTransferredFile(url)
    }
}
