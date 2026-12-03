import Foundation
import SwiftData
import SwiftUI

@MainActor
struct VaultView: View {
    @Environment(\.modelContext) private var context
    @Query private var transactions: [BuckMeTransaction]
    @ObservedObject private var sync = SyncManager.shared
    @State private var quickCents: Int64? = 10_000
    @State private var custom = ""
    @State private var showsEmergency = false
    @State private var confirmsWithdrawal = false
    @State private var withdrawal = ""
    @State private var withdrawalError: String?
    @State private var status: String?
    @FocusState private var enteringAmount: Bool

    private var balance: Int64 { LedgerBook.vaultBalance(in: transactions) }
    private var amount: Int64? { quickCents ?? LedgerAmount.cents(custom) }
    private var milestones: [(label: String, cents: Int64)] { BuckMeLedgerService.milestones() }

    private var mood: BuckMeMood {
        switch balance {
        case ..<100_000: return .crying
        case ..<500_000: return .glum
        case ..<1_500_000: return .hopeful
        default: return .proud
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    checkingCard
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Mac 储蓄金库").font(.headline)
                        Text(CurrencyFormat.groupedYuan(balance))
                            .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.45)
                            .foregroundStyle(BuckMeTheme.purpleDark)
                        tank
                        milestoneBadges
                        Divider()
                        amountPicker
                        VaultHoldButton(title: "按住锁进金库", duration: 0.45, withdrawal: false,
                                        enabled: amount != nil, action: deposit)
                        if let status {
                            Text(status).font(.subheadline.weight(.medium)).foregroundStyle(BuckMeTheme.purpleDark)
                        }
                    }
                    .foregroundStyle(BuckMeTheme.ink).padding(16)
                    .background(BuckMeTheme.card, in: RoundedRectangle(cornerRadius: 20))
                    .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(BuckMeTheme.border) }
                    DisclosureGroup(isExpanded: $showsEmergency) {
                        VaultHoldButton(title: "长按 3 秒破锁", duration: 3, withdrawal: true,
                                        enabled: balance > 0, action: presentWithdrawal)
                            .padding(.top, 8)
                    } label: {
                        Label("紧急动用金库", systemImage: "lock.open")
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
        }
    }

    private var checkingCard: some View {
        let checking = LedgerBook.checkingBalance(in: transactions, tutoringEarned: sync.config.remoteTutoringEarnedCents,
                                                 tutoringAllocated: sync.config.remoteTutoringAllocatedCents)
        return BuckMeHeroCard(padding: 19) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    BuckMeLogoMark(color: .white, size: 21)
                    Text("buckme · 活期").font(.headline)
                    Spacer()
                    Image(systemName: "wave.3.right").accessibilityHidden(true)
                }
                Text("活期余额").font(.caption).padding(.top, 9)
                Text(CurrencyFormat.groupedYuan(checking))
                    .font(.system(size: 32, weight: .heavy, design: .rounded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
                HStack {
                    Text("家教课费总计")
                    Spacer()
                    Text(CurrencyFormat.groupedYuan(sync.config.remoteTutoringEarnedCents)).monospacedDigit()
                }
                .font(.footnote.weight(.semibold)).padding(.top, 7)
            }
        }
    }

    private var tank: some View {
        let saved = balance
        let steps = milestones
        let goal = steps.last?.cents ?? 2_500_000
        let progress = min(1, max(0, Double(saved) / Double(goal)))
        let next = steps.first { $0.cents > saved }
        let caption: String
        if let next {
            let (gap, overflow) = next.cents.subtractingReportingOverflow(saved)
            caption = overflow ? "下一站 \(next.label)" : "距 \(next.label) 还差 \(CurrencyFormat.shortYuan(gap))"
        } else {
            caption = "Mac 基金已就位"
        }
        return LiquidVaultView(progress: progress, height: 150)
            .overlay(alignment: .topLeading) {
                Text("\(Int(progress * 100))% · \(caption)")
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
                Label(step.label, systemImage: reached ? "checkmark.circle.fill" : "lock.fill")
                    .font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(reached ? BuckMeTheme.purpleDark : BuckMeTheme.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background((reached ? BuckMeTheme.purple : BuckMeTheme.stone).opacity(0.12), in: Capsule())
                    .accessibilityLabel("\(step.label)，\(reached ? "已达到" : "未达到")")
            }
        }
    }

    private var amountPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("这次存多少").font(.subheadline.weight(.semibold))
            HStack(spacing: 5) {
                ForEach([Int64(10_000), 30_000, 50_000], id: \.self) { cents in
                    amountButton(CurrencyFormat.groupedYuan(cents, signed: true), value: cents)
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
                .frame(maxWidth: .infinity, minHeight: 40)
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
        guard !overflow else { status = "这笔金额太大了"; return }
        do {
            try LedgerBook.record(.vaultIn, cents: amount, categoryID: "vault_transfer", note: "", in: context)
            let crossed = milestones.last { previous < $0.cents && next >= $0.cents }
            HapticChoreographer.shared.play(crossed == nil ? .vaultLockSnap : .milestoneBurst)
            status = crossed.map { "已锁进 \(CurrencyFormat.groupedYuan(amount)) · 拿下 \($0.label) 里程碑" }
                ?? "已锁进 \(CurrencyFormat.groupedYuan(amount))"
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
                    HStack {
                        BuckMeMascotView(mood: .crying, coinCount: 0, size: 64)
                        Text("确定要动 Mac 基金吗？锁仓不容易，真急用再拆")
                            .font(.subheadline.weight(.semibold))
                    }
                    TextField("取出金额（元）", text: $withdrawal).keyboardType(.decimalPad)
                } footer: { Text("最多可取 \(CurrencyFormat.groupedYuan(balance))") }
                if let withdrawalError { Text(withdrawalError).foregroundStyle(BuckMeTheme.danger) }
                Button("确定取出", role: .destructive) { withdraw() }
                    .disabled(!validWithdrawal)
            }
            .navigationTitle("紧急动用金库").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("再想想") { confirmsWithdrawal = false } }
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
            let latest = try context.fetch(FetchDescriptor<BuckMeTransaction>())
            guard cents <= LedgerBook.vaultBalance(in: latest) else {
                withdrawalError = "金库余额变了，看看还能取多少"
                return
            }
            try LedgerBook.record(.vaultOut, cents: cents, categoryID: "vault_transfer", note: "", in: context)
            HapticChoreographer.shared.play(.undoSnap)
            status = "已取回 \(CurrencyFormat.groupedYuan(cents)) 到活期"
            confirmsWithdrawal = false
        } catch { withdrawalError = "这笔没取出来，再试一次" }
    }
}

@MainActor
private struct VaultHoldButton: View {
    let title: String
    let duration: TimeInterval
    let withdrawal: Bool
    let enabled: Bool
    let action: @MainActor () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var started: Date? = nil
    @State private var warnings: Task<Void, Never>? = nil
    @State private var interrupted = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: started == nil)) { timeline in
            let fill = started.map { max(0, min(1, timeline.date.timeIntervalSince($0) / duration)) } ?? 0
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(.white.opacity(0.35), lineWidth: 2)
                    Circle().trim(from: 0, to: CGFloat(fill)).stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: withdrawal ? "lock.open.fill" : "lock.fill").font(.caption2)
                }
                .frame(width: 25, height: 25)
                Text(title).font(.headline)
            }
            .foregroundStyle(withdrawal ? BuckMeTheme.card : .white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(withdrawal ? BuckMeTheme.danger : BuckMeTheme.heroMid, in: RoundedRectangle(cornerRadius: 14))
            .opacity(enabled ? 1 : 0.45)
        }
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: duration, maximumDistance: 16) {
            guard enabled, !interrupted, scenePhase == .active else { return }
            stop()
            action()
        } onPressingChanged: { pressing in
            if pressing && enabled { start() } else { stop() }
        }
        .disabled(!enabled)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { interrupted = true; stop() }
        }
        .onDisappear { interrupted = true; stop() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(withdrawal ? "按住三秒后确认取款" : "按住不到半秒即可存入，提前松手可取消")
        .accessibilityAddTraits(.isButton)
    }

    private func start() {
        guard started == nil else { return }
        interrupted = false
        started = .now
        if withdrawal {
            warnings = Task { @MainActor in
                // 每秒多敲一下，直到松手或进入确认页。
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
    }

    private func stop() {
        warnings?.cancel()
        warnings = nil
        if started != nil && !withdrawal { HapticChoreographer.shared.stopContinuous() }
        started = nil
    }
}
