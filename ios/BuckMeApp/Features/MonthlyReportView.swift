import CoreTransferable
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MonthlyReportData {
    struct CategoryBar: Identifiable {
        let id: String
        let name: String
        let icon: String
        let colorHex: String
        let cents: Int64
        let share: Double
    }

    struct LargestItem {
        let categoryName: String
        let note: String
        let cents: Int64
        let dateText: String
    }

    let monthTitle: String
    let periodLabel: String
    let isCurrent: Bool
    let expenseCents: Int64
    let incomeCents: Int64
    let vaultInCents: Int64
    let budgetCents: Int64
    let txCount: Int
    let dailyAverageCents: Int64
    let vaultBalanceCents: Int64
    let vaultGoalCents: Int64
    let vaultGoalName: String
    let mood: BuckMeMood
    let statusLabel: String
    let verdict: String
    let topSlices: [CategoryBar]
    let largestExpense: LargestItem?

    var netCents: Int64 { incomeCents - expenseCents }
    var budgetRatio: Double {
        budgetCents > 0 ? Double(expenseCents) / Double(budgetCents) : 0
    }
    var vaultRatio: Double {
        min(1, max(0, Double(max(0, vaultBalanceCents)) / Double(max(10_000, vaultGoalCents))))
    }

    @MainActor
    static func build(month: Date, monthRows suppliedRows: [BuckMeTransaction], allTransactions: [BuckMeTransaction],
                      categories: [BuckMeCategory], config: SyncConfig, now: Date = .now) -> MonthlyReportData {
        let interval = BillingCycle.interval(containing: month, startDay: config.cycleStartDay)
        let monthRows = LedgerBook.monthRows(suppliedRows, containing: month, startDay: config.cycleStartDay, now: now)
        let expense = LedgerBook.total(.expense, in: monthRows)
        let income = LedgerBook.total(.income, in: monthRows)
        let vaultIn = LedgerBook.total(.vaultIn, in: monthRows)
        let isCurrent = BillingCycle.contains(now, in: interval)
        let budget = isCurrent ? config.monthlyBudgetCents : 0
        let risk = BuckMeLedgerService.riskProfile(monthExpenseCents: expense, budgetCents: budget)
        let status = isCurrent ? risk.title : "历史账单"

        let days = BillingCycle.days(in: interval)
        let daysElapsed = BillingCycle.contains(now, in: interval) ? days.prefix { $0 <= now }.count : days.count
        let dailyAvg = expense / Int64(max(1, daysElapsed))

        let catMap: [String: BuckMeCategory] = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let expenses = monthRows.filter { $0.typeRaw == BuckMeTxType.expense.rawValue }
        let grouped = Dictionary(grouping: expenses, by: \.categoryId)
        var bars: [CategoryBar] = []
        bars.reserveCapacity(grouped.count)
        for (id, items) in grouped {
            let sum: Int64 = items.reduce(Int64(0)) { $0 + $1.amountCents }
            let cat = catMap[id]
            let share = expense > 0 ? Double(sum) / Double(expense) : 0
            bars.append(CategoryBar(id: id, name: cat?.name ?? "未分类",
                                    icon: cat?.icon ?? "circle.grid.2x2",
                                    colorHex: cat?.colorHex ?? "#6228BA",
                                    cents: sum, share: share))
        }
        let topSlices = Array(bars.sorted { $0.cents == $1.cents ? $0.id < $1.id : $0.cents > $1.cents }.prefix(5))

        let largest: LargestItem?
        if let peak = expenses.max(by: { $0.amountCents < $1.amountCents }) {
            let dateStr = peak.occurredAt.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
            largest = LargestItem(categoryName: catMap[peak.categoryId]?.name ?? "未分类",
                                  note: peak.note, cents: peak.amountCents, dateText: dateStr)
        } else {
            largest = nil
        }

        let verdict: String
        if !isCurrent {
            verdict = "历史预算和期末金库余额未留档。"
        } else if budget == 0 {
            verdict = "未设预算，仅统计本周期实际收支。"
        } else if expenses.isEmpty {
            verdict = "本月零消费，史上最省。"
        } else if risk.isOverBudget {
            verdict = "本月已爆仓，下月离购物车远点。"
        } else if vaultIn > 0 && !risk.isOverBudget {
            verdict = "管住了手，金库又厚了一层。"
        } else if risk.mood == .glum {
            verdict = "贴着红线过关，下月悠着点。"
        } else {
            verdict = "花得克制，钱包状态良好。"
        }

        let title = BillingCycle.title(for: interval, startDay: config.cycleStartDay)
        let year = Calendar.current.component(.year, from: interval.start)
        let period = config.cycleStartDay == 1 ? title : "\(year)年 \(title)"
        let vaultBal = isCurrent ? BuckMeLedgerService.macFundBalanceCents(
            from: allTransactions, remoteBaseCents: config.lastSyncAt == nil ? nil : config.remoteMacFundCents
        ) + (config.offlineVaultAdjustmentCents ?? 0) : 0
        return MonthlyReportData(
            monthTitle: title, periodLabel: period, isCurrent: isCurrent, expenseCents: expense, incomeCents: income, vaultInCents: vaultIn,
            budgetCents: budget, txCount: monthRows.count, dailyAverageCents: dailyAvg,
            vaultBalanceCents: vaultBal, vaultGoalCents: isCurrent ? config.vaultGoalCents : 0,
            vaultGoalName: isCurrent ? config.vaultGoalName : "", mood: risk.mood, statusLabel: status,
            verdict: verdict, topSlices: topSlices, largestExpense: largest
        )
    }
}

@MainActor
struct MonthlyReportSheet: View {
    let data: MonthlyReportData
    @Environment(\.dismiss) private var dismiss
    @State private var darkPoster = true
    @State private var includeDetails = false
    @State private var renderedImage: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("海报主题", selection: $darkPoster) {
                        Text("暗黑曜石").tag(true)
                        Text("明亮紫卡").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .onChange(of: darkPoster) { _, _ in
                        HapticChoreographer.shared.play(.categoryDetent)
                        renderPoster()
                    }

                    Toggle("在图片中显示真实金额、分类和备注", isOn: $includeDetails)
                        .padding(.horizontal, 16)
                        .onChange(of: includeDetails) { _, _ in renderPoster() }
                    MonthlyReportPoster(data: data, dark: darkPoster, includeDetails: includeDetails)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: .black.opacity(darkPoster ? 0.35 : 0.14), radius: 16, y: 8)
                        .padding(.horizontal, 16)

                    if let image = renderedImage {
                        let fileTitle = data.periodLabel.replacingOccurrences(of: "/", with: "-")
                        ShareLink(item: ReportPNGTransfer(image: image, filename: "buckme-\(fileTitle)-战报.png"),
                                  preview: SharePreview("buckme \(data.periodLabel) 账单战报", image: Image(uiImage: image))) {
                            Label("保存或分享战报图", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(BuckMeTheme.heroGradient, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .strokeBorder(.white.opacity(0.35), lineWidth: 0.8)
                                }
                        }
                        .buttonStyle(BuckMePressStyle())
                        .padding(.horizontal, 16)
                    }

                    Text(includeDetails ? "图片包含账本明细，请确认预览后再分享。" : "当前图片仅包含周期和笔数。")
                        .font(.caption)
                        .foregroundStyle(BuckMeTheme.muted)
                        .padding(.bottom, 16)
                }
                .padding(.top, 12)
            }
            .background(BuckMeTheme.canvas)
            .navigationTitle("月度战报").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { renderPoster() }
        }
    }

    private func renderPoster() {
        renderedImage = Self.image(data: data, dark: darkPoster, includeDetails: includeDetails)
    }

    static func image(data: MonthlyReportData, dark: Bool, includeDetails: Bool) -> UIImage? {
        let poster = MonthlyReportPoster(data: data, dark: dark, includeDetails: includeDetails)
            .frame(width: 390)
        let renderer = ImageRenderer(content: poster)
        renderer.scale = 3.0
        return renderer.uiImage
    }
}

private struct MonthlyReportPoster: View {
    let data: MonthlyReportData
    let dark: Bool
    let includeDetails: Bool

    private var bg: Color { dark ? Color(hex: "#0D0916") : Color(hex: "#F4F1FA") }
    private var cardBg: Color { dark ? Color(hex: "#19132A") : Color(hex: "#FFFFFF") }
    private var border: Color { dark ? Color(hex: "#32264D") : Color(hex: "#E5DFF0") }
    private var ink: Color { dark ? Color(hex: "#F5F1FC") : Color(hex: "#1F1733") }
    private var muted: Color { dark ? Color(hex: "#A59AB8") : Color(hex: "#706684") }
    private var accent: Color { dark ? Color(hex: "#C79EFF") : Color(hex: "#5B28B5") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if includeDetails {
                headerBanner
                if !data.topSlices.isEmpty { topCategoriesCard }
                if let peak = data.largestExpense { largestCard(peak) }
                if data.isCurrent { vaultCard }
                footer
            } else {
                BuckMeHeroCard(padding: 22) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            BuckMeLogoMark(color: .white, size: 24)
                            Text(verbatim: "buckme").font(.headline.bold())
                            Spacer()
                            Text(data.periodLabel).font(.caption.bold())
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("本周期已记录").font(.subheadline)
                                Text("\(data.txCount) 笔").font(.largeTitle.bold().monospacedDigit())
                            }
                            Spacer()
                            BuckMeMascotView(mood: .hopeful, size: 80)
                        }
                    }
                }
                Label("已隐藏账本明细", systemImage: "eye.slash").font(.footnote).foregroundStyle(muted)
            }
        }
        .padding(18)
        .background(bg)
        .environment(\.colorScheme, dark ? .dark : .light)
    }

    private var headerBanner: some View {
        BuckMeHeroCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    BuckMeLogoMark(color: .white, size: 22)
                    Text(verbatim: "buckme").font(.system(.headline, design: .rounded, weight: .black))
                    Text("· \(data.periodLabel)").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                    Spacer(minLength: 4)
                    Text(data.statusLabel).font(.caption2.bold()).buckMeHeroCapsule()
                }
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本月支出").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                        Text(CurrencyFormat.groupedYuan(data.expenseCents))
                            .font(.system(size: 38, weight: .heavy, design: .rounded).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.45)
                        Text("共 \(data.txCount) 笔 · 日均 \(CurrencyFormat.groupedYuan(data.dailyAverageCents))")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.82))
                    }
                    Spacer(minLength: 0)
                    BuckMeMascotView(mood: data.mood, size: 58)
                }
                HStack(spacing: 6) {
                    heroStat("本月收入", value: CurrencyFormat.groupedYuan(data.incomeCents))
                    dividerLine
                    heroStat("月结余", value: CurrencyFormat.groupedYuan(data.netCents, signed: true))
                    dividerLine
                    heroStat("锁进金库", value: CurrencyFormat.groupedYuan(data.vaultInCents))
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
                .background(.black.opacity(0.20), in: RoundedRectangle(cornerRadius: 12))
                if data.budgetCents > 0 {
                    HStack(spacing: 8) {
                        Text("预算 \(CurrencyFormat.shortYuan(data.budgetCents)) · 已用 \(data.budgetRatio.formatted(.percent.precision(.fractionLength(0))))")
                            .font(.caption2.weight(.medium).monospacedDigit())
                        BuckMeHeroMeter(value: data.budgetRatio,
                                        color: data.budgetRatio > 1 ? Color(hex: "#FFB3C1") : .white)
                    }
                }
            }
        }
    }

    private var dividerLine: some View {
        Rectangle().fill(.white.opacity(0.20)).frame(width: 0.75, height: 24)
    }

    private func heroStat(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.white.opacity(0.78))
            Text(value).font(.caption.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.55)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topCategoriesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("支出排行 Top \(data.topSlices.count)")
                .font(.subheadline.bold()).foregroundStyle(ink)
            ForEach(data.topSlices) { item in
                let tint = Color(hex: item.colorHex)
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: item.icon)
                            .font(.caption.bold())
                            .foregroundStyle(tint)
                            .frame(width: 24, height: 24)
                            .background(tint.opacity(0.16), in: Circle())
                        Text(item.name).font(.caption.weight(.semibold)).foregroundStyle(ink)
                        Text("\(Int((item.share * 100).rounded()))%")
                            .font(.caption2.monospacedDigit()).foregroundStyle(muted)
                        Spacer()
                        Text(CurrencyFormat.groupedYuan(item.cents))
                            .font(.caption.bold().monospacedDigit()).foregroundStyle(ink)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(tint.opacity(dark ? 0.18 : 0.12))
                            Capsule().fill(tint)
                                .frame(width: max(6, geo.size.width * CGFloat(min(1, max(0, item.share)))))
                        }
                    }
                    .frame(height: 6)
                }
            }
        }
        .padding(14)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(border, lineWidth: 0.8) }
    }

    private func largestCard(_ peak: MonthlyReportData.LargestItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "flame.fill")
                .font(.subheadline.bold())
                .foregroundStyle(Color(hex: "#FF7B54"))
                .frame(width: 34, height: 34)
                .background(Color(hex: "#FF7B54").opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("单笔之最 · \(peak.categoryName)").font(.caption.bold()).foregroundStyle(ink)
                    if peak.cents >= 100_000 {
                        Text("大出血").font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(.white)
                            .background(Color(hex: "#C93B4B"), in: Capsule())
                    }
                }
                Text(peak.note.isEmpty ? peak.dateText : "\(peak.note) · \(peak.dateText)")
                    .font(.caption2).foregroundStyle(muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(CurrencyFormat.groupedYuan(-peak.cents, signed: true))
                .font(.subheadline.bold().monospacedDigit()).foregroundStyle(ink)
        }
        .padding(12)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(border, lineWidth: 0.8) }
    }

    private var vaultCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("当前金库 · \(data.vaultGoalName)", systemImage: "lock.fill")
                    .font(.caption.bold()).foregroundStyle(accent)
                Spacer()
                Text("\(CurrencyFormat.shortYuan(data.vaultBalanceCents)) / \(CurrencyFormat.shortYuan(data.vaultGoalCents)) · \(Int((data.vaultRatio * 100).rounded()))%")
                    .font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(muted)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(accent.opacity(0.18))
                    Capsule().fill(BuckMeTheme.heroGradient)
                        .frame(width: max(6, geo.size.width * CGFloat(data.vaultRatio)))
                }
            }
            .frame(height: 7)
        }
        .padding(12)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(border, lineWidth: 0.8) }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(data.verdict).font(.caption.weight(.semibold)).foregroundStyle(ink)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                BuckMeLogoMark(color: accent, size: 15)
                Text(verbatim: "buckme").font(.caption.weight(.black)).foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 4).padding(.top, 2)
    }
}

private struct ReportPNGTransfer: Transferable {
    let image: UIImage
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { item in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(item.filename)
            guard let data = item.image.pngData() else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return SentTransferredFile(url)
        }
    }
}
