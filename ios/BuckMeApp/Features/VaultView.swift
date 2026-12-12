import Foundation
import SwiftData
import SwiftUI

@MainActor
struct VaultView: View {
    @Environment(\.modelContext) private var context
    @Query private var transactions: [BuckMeTransaction]
    @ObservedObject private var sync = SyncManager.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @State private var quickCents: Int64? = 10_000
    @State private var custom = ""
    @State private var showsEmergency = false
    @State private var confirmsWithdrawal = false
    @State private var showsGoalEditor = false
    @State private var withdrawal = ""
    @State private var withdrawalError: String?
    @State private var status: String?
    @FocusState private var enteringAmount: Bool

    private var balance: Int64 { LedgerBook.vaultBalance(in: transactions) }
    private var amount: Int64? { quickCents ?? LedgerAmount.cents(custom) }
    private var goalCents: Int64 { max(10_000, sync.config.vaultGoalCents) }
    private var goalName: String { sync.config.vaultGoalName }
    private var milestones: [(label: String, cents: Int64)] { BuckMeLedgerService.milestones(goalCents: goalCents) }

    private var mood: BuckMeMood {
        let ratio = Double(max(0, balance)) / Double(goalCents)
        switch ratio {
        case ..<0.05: return .crying
        case ..<0.25: return .glum
        case ..<0.75: return .hopeful
        default: return .proud
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    checkingCard
                    if balance < 0 {
                        Label("金库待核对。合并的存取记录出现负余额，请在账单检查取款或补记存入。已暂停取出。", systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(BuckMeTheme.danger)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(privacy.hideAmounts ? "金库" : goalName).font(.headline)
                            Spacer(minLength: 4)
                            Button {
                                HapticChoreographer.shared.play(.categoryDetent)
                                showsGoalEditor = true
                            } label: {
                                Label("目标 \(privacy.mask(CurrencyFormat.shortYuan(goalCents)))", systemImage: "flag.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(BuckMeTheme.purpleDark)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(BuckMeTheme.keypadOperator, in: Capsule())
                            }
                            .buttonStyle(BuckMePressStyle())
                            .accessibilityLabel("设置存款目标")
                        }
                        Text(privacy.mask(CurrencyFormat.groupedYuan(balance)))
                            .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.45)
                            .foregroundStyle(BuckMeTheme.purpleDark)
                        if !privacy.hideAmounts {
                            tank
                            milestoneBadges
                        }
                        Divider()
                        amountPicker
                        VaultHoldButton(title: "按住锁进金库", duration: 0.75, withdrawal: false,
                                        enabled: amount != nil, action: deposit)
                        if let status {
                            Text(status.contains("¥") ? privacy.mask(status) : status)
                                .font(.subheadline.weight(.medium)).foregroundStyle(BuckMeTheme.purpleDark)
                        }
                    }
                    .foregroundStyle(BuckMeTheme.ink).padding(16)
                    .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 20))
                    .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(BuckMeTheme.border) }
                    DisclosureGroup(isExpanded: $showsEmergency) {
                        VaultHoldButton(title: "长按 3 秒硬撬", duration: 3, withdrawal: true,
                                        enabled: balance > 0, action: presentWithdrawal)
                            .padding(.top, 8)
                    } label: {
                        Label("撬开金库", systemImage: "lock.open")
                            .font(.subheadline).foregroundStyle(BuckMeTheme.muted)
                    }
                    .padding(.horizontal, 4)
                }
                .padding(16)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(BuckMeTheme.canvas)
            .navigationTitle("金库").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $confirmsWithdrawal) { withdrawalSheet }
            .sheet(isPresented: $showsGoalEditor) {
                VaultGoalSheet(initialName: goalName, initialCents: goalCents) { newName, newCents in
                    sync.saveVaultGoal(name: newName, cents: newCents)
                    status = "目标已设为 \(newName) · \(CurrencyFormat.shortYuan(newCents))"
                }
            }
        }
    }

    private var checkingCard: some View {
        let checking = LedgerBook.checkingBalance(in: transactions, tutoringEarned: sync.config.remoteTutoringEarnedCents,
                                                 tutoringAllocated: sync.config.remoteTutoringAllocatedCents)
        let monthRows = LedgerBook.monthRows(transactions, containing: .now)
        let monthNet = LedgerBook.total(.income, in: monthRows) - LedgerBook.total(.expense, in: monthRows)
        let hasTutoring = sync.config.remoteTutoringEarnedCents > 0
        let coverage = LedgerBook.tutoringCoverage(in: transactions.filter { $0.occurredAt <= .now }, earned: sync.config.remoteTutoringEarnedCents)
        return BuckMeHeroCard(padding: 19) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    BuckMeLogoMark(color: .white, size: 21)
                    Text("buckme · 活期").font(.headline)
                    Spacer()
                    Image(systemName: "wave.3.right").accessibilityHidden(true)
                    AmountVisibilityButton(privacy: privacy)
                }
                Text("活期余额").font(.caption).padding(.top, 9)
                Text(privacy.mask(CurrencyFormat.groupedYuan(checking)))
                    .font(.system(size: 32, weight: .heavy, design: .rounded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
                HStack {
                    Text(hasTutoring ? "家教课费总计" : "本月净结余")
                    Spacer()
                    Text(privacy.mask(hasTutoring
                         ? CurrencyFormat.groupedYuan(sync.config.remoteTutoringEarnedCents)
                         : CurrencyFormat.groupedYuan(monthNet, signed: true)))
                        .monospacedDigit()
                }
                .font(.footnote.weight(.semibold)).padding(.top, 7)
                if hasTutoring {
                    Text("已划拨 \(privacy.mask(CurrencyFormat.groupedYuan(sync.config.remoteTutoringAllocatedCents))) · 未列明细 \(privacy.mask(CurrencyFormat.groupedYuan(coverage.unitemized)))")
                        .font(.caption)
                    if coverage.review {
                        Text("课费待核对。仅补计汇总中未列明细的部分，已删除课费不重复补回。")
                            .font(.caption)
                    }
                }
            }
        }
    }

    private var tank: some View {
        let saved = balance
        let steps = milestones
        let goal = goalCents
        let progress = min(1, max(0, Double(saved) / Double(goal)))
        let next = steps.first { $0.cents > saved }
        let caption: String
        if let next {
            let (gap, overflow) = next.cents.subtractingReportingOverflow(saved)
            caption = overflow ? "下一站 \(next.label)" : "距 \(next.label) 还差 \(CurrencyFormat.shortYuan(gap))"
        } else {
            caption = "金库已满仓"
        }
        return LiquidVaultView(progress: progress, height: 150)
            .overlay(alignment: .topLeading) {
                Text("\(Int(progress * 100))% · \(next == nil ? caption : privacy.mask(caption))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(BuckMeTheme.ink).padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.48), lineWidth: 0.75) }
                    .padding(12)
            }
            .overlay(alignment: .bottomTrailing) {
                BuckMeMascotView(mood: mood, coinCount: steps.filter { saved >= $0.cents }.count, size: 78)
                    .padding(6).allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    private var milestoneBadges: some View {
        HStack(spacing: 4) {
            ForEach(milestones, id: \.cents) { step in
                let reached = balance >= step.cents
                Label(privacy.mask(step.label), systemImage: reached ? "checkmark.circle.fill" : "lock.fill")
                    .font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(reached ? BuckMeTheme.purpleDark : BuckMeTheme.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background((reached ? BuckMeTheme.purple : BuckMeTheme.stone).opacity(0.12), in: Capsule())
                    .accessibilityLabel("\(privacy.mask(step.label))，\(reached ? "已达到" : "未达到")")
            }
        }
    }

    private var amountPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("这次锁多少").font(.subheadline.weight(.semibold))
            HStack(spacing: 5) {
                ForEach([Int64(10_000), 30_000, 50_000], id: \.self) { cents in
                    amountButton("+" + CurrencyFormat.shortYuan(cents), value: cents)
                }
                amountButton("自定义", value: nil)
            }
            if quickCents == nil {
                TextField("存入金额（元）", text: $custom,
                          prompt: Text("存入金额（元）").foregroundColor(BuckMeTheme.muted))
                    .keyboardType(.decimalPad).focused($enteringAmount)
                    .padding(10).background(BuckMeTheme.canvas, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func amountButton(_ title: String, value: Int64?) -> some View {
        Button {
            quickCents = value
            enteringAmount = value == nil
            HapticChoreographer.shared.play(.categoryDetent)
        } label: {
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(quickCents == value ? BuckMeTheme.purpleDark : BuckMeTheme.ink)
                .background(quickCents == value ? BuckMeTheme.purple.opacity(0.12) : BuckMeTheme.canvas,
                            in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain).accessibilityAddTraits(quickCents == value ? .isSelected : [])
    }

    private func deposit() {
        guard let amount, amount > 0 else { return }
        enteringAmount = false
        let previous = balance
        let (next, overflow) = previous.addingReportingOverflow(amount)
        guard !overflow, next <= LedgerAmount.maximum else { status = "这笔金额太大了"; return }
        do {
            try LedgerBook.record(.vaultIn, cents: amount, categoryID: "vault_transfer", note: "", in: context)
            let crossed = milestones.last { previous < $0.cents && next >= $0.cents }
            HapticChoreographer.shared.play(crossed == nil ? .vaultLockSnap : .milestoneBurst)
            status = crossed.map { "已锁 \(CurrencyFormat.groupedYuan(amount)) · 解锁 \($0.label)" }
                ?? "已锁 \(CurrencyFormat.groupedYuan(amount)) · 谁也别想动"
        } catch { status = "这笔没锁进去，再试一次" }
    }

    private func presentWithdrawal() {
        guard balance > 0 else { return }
        enteringAmount = false
        withdrawal = ""
        withdrawalError = nil
        confirmsWithdrawal = true
    }

    private var withdrawalSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        BuckMeMascotView(mood: .crying, coinCount: 0, size: 60)
                        Text("真要动储备金？撬开可就不算攒着了。")
                            .font(.subheadline.weight(.semibold))
                    }
                    TextField("取出金额（元）", text: $withdrawal).keyboardType(.decimalPad)
                } footer: { Text("最多可取 \(privacy.mask(CurrencyFormat.groupedYuan(balance)))") }
                if let withdrawalError { Text(withdrawalError).foregroundStyle(BuckMeTheme.danger) }
                Button("确认撬走", role: .destructive) { withdraw() }
                    .disabled(!validWithdrawal)
            }
            .navigationTitle("撬开金库").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("算了，留着") { confirmsWithdrawal = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var validWithdrawal: Bool {
        guard let cents = LedgerAmount.cents(withdrawal) else { return false }
        return cents <= balance
    }

    private func withdraw() {
        guard let cents = LedgerAmount.cents(withdrawal) else { return }
        do {
            try LedgerBook.record(.vaultOut, cents: cents, categoryID: "vault_transfer", note: "", in: context)
            HapticChoreographer.shared.play(.undoSnap)
            status = "已撬出 \(CurrencyFormat.groupedYuan(cents)) 到活期"
            confirmsWithdrawal = false
        } catch LedgerError.insufficientVault {
            withdrawalError = "金库余额已变动，请确认可取金额"
        } catch { withdrawalError = "取出失败，请再试一次" }
    }
}

@MainActor
private struct VaultGoalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var targetYuan: String
    let onSave: (String, Int64) -> Void

    private let presetNames = ["储备金库", "应急备用", "旅行基金", "换新装备", "心愿好物"]
    private let presetAmounts: [Int64] = [300_000, 500_000, 1_000_000, 2_500_000, 5_000_000]

    init(initialName: String, initialCents: Int64, onSave: @escaping (String, Int64) -> Void) {
        _name = State(initialValue: initialName)
        _targetYuan = State(initialValue: initialCents.isMultiple(of: 100)
                            ? String(initialCents / 100) : LedgerAmount.editableYuan(initialCents))
        self.onSave = onSave
    }

    private var parsedCents: Int64? {
        guard let cents = LedgerAmount.cents(targetYuan), cents >= 10_000 else { return nil }
        return cents
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("目标名称") {
                    PrivateLedgerField("金库目标名称", text: $name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(presetNames, id: \.self) { preset in
                                Button(preset) {
                                    name = preset
                                    HapticChoreographer.shared.play(.categoryDetent)
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .foregroundStyle(name == preset ? .white : BuckMeTheme.purpleDark)
                                .background(name == preset ? BuckMeTheme.purple : BuckMeTheme.keypadOperator, in: Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                Section {
                    LabeledContent("目标金额（元）") {
                        PrivateLedgerField("目标金额", text: $targetYuan)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(presetAmounts, id: \.self) { cents in
                                let selected = parsedCents == cents
                                Button(CurrencyFormat.shortYuan(cents)) {
                                    targetYuan = String(cents / 100)
                                    HapticChoreographer.shared.play(.categoryDetent)
                                }
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .foregroundStyle(selected ? .white : BuckMeTheme.purpleDark)
                                .background(selected ? BuckMeTheme.purple : BuckMeTheme.keypadOperator, in: Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("目标金额")
                } footer: {
                    Text("最低 ¥100，4 档阶段里程碑会自动按目标重算。")
                }
            }
            .navigationTitle("金库目标").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let cents = parsedCents else { return }
                        HapticChoreographer.shared.play(.vaultLockSnap)
                        onSave(name, cents)
                        dismiss()
                    }
                    .disabled(parsedCents == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Unified single-clock hold button: visual fill, lock ring, and completion timer share one
/// timestamp so releasing early or scrolling cancels immediately and never triggers prematurely.
@MainActor
private struct VaultHoldButton: View {
    let title: String
    let duration: TimeInterval
    let withdrawal: Bool
    let enabled: Bool
    let action: @MainActor () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var started: Date? = nil
    @State private var holdTask: Task<Void, Never>? = nil
    @State private var warnings: Task<Void, Never>? = nil
    @State private var completedThisPress = false
    @State private var confirmsAccessibleDeposit = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: started == nil)) { timeline in
            let fill = started.map { max(0, min(1, timeline.date.timeIntervalSince($0) / duration)) } ?? 0
            ZStack(alignment: .leading) {
                shape.fill(withdrawal ? BuckMeTheme.danger : BuckMeTheme.heroMid)
                GeometryReader { geo in
                    Rectangle()
                        .fill(.white.opacity(0.22))
                        .frame(width: geo.size.width * CGFloat(fill))
                }
                .clipShape(shape)
                HStack(spacing: 10) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.35), lineWidth: 2)
                        Circle().trim(from: 0, to: CGFloat(fill))
                            .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: withdrawal ? "lock.open.fill" : "lock.fill").font(.caption2)
                    }
                    .frame(width: 25, height: 25)
                    Text(started != nil ? (withdrawal ? "继续按住…" : "正在落锁…") : title)
                        .font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .scaleEffect(started != nil ? 0.985 : 1)
            .opacity(enabled ? 1 : 0.45)
        }
        .contentShape(shape)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard enabled, scenePhase == .active, !confirmsAccessibleDeposit else {
                        cancelHold(resetCompleted: false)
                        return
                    }
                    let moved = abs(value.translation.width) > 14 || abs(value.translation.height) > 14
                    if moved {
                        cancelHold(resetCompleted: false)
                        completedThisPress = true
                    } else if started == nil && !completedThisPress {
                        beginHold()
                    }
                }
                .onEnded { _ in
                    cancelHold(resetCompleted: true)
                }
        )
        .allowsHitTesting(enabled)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                confirmsAccessibleDeposit = false
                cancelHold(resetCompleted: true)
            }
        }
        .onChange(of: enabled) { _, value in if !value { cancelHold(resetCompleted: true) } }
        .onDisappear { cancelHold(resetCompleted: true) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(withdrawal ? "激活后输入取出金额并确认" : "激活后确认存入，或按住直至进度完成")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard enabled, scenePhase == .active, !completedThisPress, started == nil else { return }
            if withdrawal { action() } else { confirmsAccessibleDeposit = true }
        }
        .alert("确认将所选金额存入金库？", isPresented: $confirmsAccessibleDeposit) {
            Button("取消", role: .cancel) {}
            Button("确认存入") {
                guard enabled, scenePhase == .active else { return }
                action()
            }
        }
    }

    private func beginHold() {
        guard started == nil else { return }
        let startTime = Date()
        started = startTime
        if withdrawal {
            warnings = Task { @MainActor in
                for count in 1...3 {
                    for index in 0..<count {
                        if index > 0 { do { try await Task.sleep(for: .milliseconds(85)) } catch { return } }
                        guard !Task.isCancelled else { return }
                        HapticChoreographer.shared.play(.lockWarnTick)
                    }
                    do { try await Task.sleep(for: .milliseconds(1000 - (count - 1) * 85)) } catch { return }
                }
            }
        } else {
            HapticChoreographer.shared.playVaultPour(duration: duration)
        }
        let targetDuration = duration
        holdTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(targetDuration)) } catch { return }
            guard !Task.isCancelled, enabled, started == startTime, scenePhase == .active else { return }
            completedThisPress = true
            cancelHold(resetCompleted: false)
            action()
        }
    }

    private func cancelHold(resetCompleted: Bool) {
        holdTask?.cancel()
        holdTask = nil
        warnings?.cancel()
        warnings = nil
        if started != nil && !withdrawal { HapticChoreographer.shared.stopContinuous() }
        started = nil
        if resetCompleted { completedThisPress = false }
    }
}
