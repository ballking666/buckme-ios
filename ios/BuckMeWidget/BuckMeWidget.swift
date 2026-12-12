import Foundation
import SwiftUI
import WidgetKit

private struct LedgerEntry: TimelineEntry {
    let date: Date
    let snapshot: BuckMeWidgetSnapshot

    var today: Int64 {
        Calendar.current.isDate(snapshot.updatedAt, inSameDayAs: date) ? snapshot.todayExpenseCents : 0
    }
    var month: Int64 {
        snapshot.monthExpense(on: date)
    }
    var budgetProgress: Double { snapshot.budgetCents > 0 ? min(1, max(0, Double(month) / Double(snapshot.budgetCents))) : 0 }
    var vaultGoal: Int64 { max(10_000, snapshot.vaultGoalCents) }
    var vaultProgress: Double { min(1, max(0, Double(snapshot.macFundCents) / Double(vaultGoal))) }
}

private struct LedgerTimeline: TimelineProvider {
    func placeholder(in context: Context) -> LedgerEntry {
        let now = Date()
        return LedgerEntry(date: now, snapshot: BuckMeWidgetSnapshot(
            todayExpenseCents: 1_850, monthExpenseCents: 89_000, budgetCents: 300_000,
            macFundCents: 1_180_000, vaultGoalCents: 2_500_000, vaultGoalName: "储备金库",
            moodRaw: "hopeful", updatedAt: now
        ))
    }

    func getSnapshot(in context: Context, completion: @escaping (LedgerEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : LedgerEntry(date: .now, snapshot: .loadShared()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LedgerEntry>) -> Void) {
        let now = Date()
        let snapshot = BuckMeWidgetSnapshot.loadShared()
        let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86_400)
        completion(Timeline(entries: [LedgerEntry(date: now, snapshot: snapshot), LedgerEntry(date: midnight, snapshot: snapshot)],
                            policy: .after(midnight)))
    }
}

private struct LedgerWidgetView: View {
    let entry: LedgerEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.showsWidgetContainerBackground) private var showsBackground

    var body: some View {
        Group {
            if entry.snapshot.updatedAt == .distantPast {
                let hidden = BuckMeWidgetSnapshot.hasSharedContainer && BuckMeWidgetSnapshot.sharedIsPrivate
                VStack(spacing: 5) {
                    Image(systemName: hidden ? "lock.fill" : "arrow.clockwise")
                    if family != .accessoryCircular {
                        Text(hidden ? "金额已隐藏" : "待更新").font(.caption.bold())
                        Text("打开 buckme").font(.caption2)
                    }
                }
                .foregroundStyle(family == .systemSmall && showsBackground ? Color.white : Color.primary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(hidden ? "金额已隐藏，打开 buckme" : "账本待更新，打开 buckme")
            } else {
                ledger.privacySensitive()
            }
        }
        .widgetURL(URL(string: "buckme://quick-add"))
        .containerBackground(for: .widget) { background }
    }

    @ViewBuilder private var ledger: some View {
        switch family {
            case .accessoryCircular:
                Gauge(value: entry.budgetProgress) {
                    Text("记一笔")
                } currentValueLabel: {
                    Image(systemName: "plus")
                }
                .gaugeStyle(.accessoryCircular)
                .accessibilityLabel("打开记一笔，本月已花 \(CurrencyFormat.groupedYuan(entry.month))")
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Label("记一笔", systemImage: "plus.circle.fill").font(.headline).widgetAccentable()
                    Text("今日已花 \(CurrencyFormat.groupedYuan(entry.today))").font(.caption.monospacedDigit())
                }
            case .systemMedium: medium
            default: small
        }
    }

    @ViewBuilder private var background: some View {
            if family == .systemSmall {
                BuckMeTheme.heroGradient
                    .overlay(alignment: .bottomTrailing) {
                        BuckMeLogoMark(color: .white.opacity(0.08), size: 106)
                            .offset(x: 15, y: 16).accessibilityHidden(true)
                    }
            } else {
                BuckMeTheme.canvas
            }
    }

    private func brand(_ color: Color) -> some View {
        HStack(spacing: 3) {
            BuckMeLogoMark(color: color, size: 19).accessibilityHidden(true)
            Text(verbatim: "buckme").font(.system(.subheadline, design: .rounded, weight: .black))
        }
        .foregroundStyle(color).widgetAccentable()
    }

    private func today(_ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("今日已花").font(.caption.weight(.semibold)).foregroundStyle(color.opacity(0.82))
            Text(CurrencyFormat.groupedYuan(entry.today))
                .font(.system(.title, design: .rounded, weight: .heavy).monospacedDigit())
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.5)
        }
    }

    private var small: some View {
        let color: Color = showsBackground ? .white : .primary
        return VStack(alignment: .leading, spacing: 3) {
            brand(color)
            Spacer(minLength: 1)
            today(color)
            Spacer(minLength: 1)
            HStack {
                Label(entry.snapshot.vaultGoalName, systemImage: "lock.fill").lineLimit(1)
                Spacer(minLength: 2)
                Text(entry.vaultProgress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            .font(.caption2.bold()).foregroundStyle(color)
            BuckMeHeroMeter(value: entry.vaultProgress, color: color)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var medium: some View {
        let pace = entry.snapshot.safeToSpend(on: entry.date)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                brand(BuckMeTheme.purpleDark)
                Spacer(minLength: 0)
                today(BuckMeTheme.ink)
                Spacer(minLength: 0)
                if entry.snapshot.budgetCents > 0 {
                    Text(pace.remainingBudgetCents >= 0
                         ? "剩\(pace.daysRemaining)天 · 安心花 \(CurrencyFormat.shortYuan(pace.dailySafeCents))/天"
                         : "已超预算 \(CurrencyFormat.shortYuan(-pace.remainingBudgetCents))")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(pace.isAheadOfPace ? BuckMeTheme.danger : BuckMeTheme.purpleDark)
                        .lineLimit(1).minimumScaleFactor(0.65)
                    ProgressView(value: entry.budgetProgress)
                        .tint(entry.month > entry.snapshot.budgetCents ? BuckMeTheme.danger : BuckMeTheme.purple)
                    Text("\(CurrencyFormat.shortYuan(entry.month)) / \(CurrencyFormat.shortYuan(entry.snapshot.budgetCents))")
                        .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                } else {
                    Text("未设预算").font(.caption2.weight(.semibold)).foregroundStyle(BuckMeTheme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            BuckMeHeroCard(padding: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(entry.snapshot.vaultGoalName, systemImage: "lock.fill").font(.caption.bold()).lineLimit(1)
                    Spacer(minLength: 1)
                    Text(CurrencyFormat.groupedYuan(entry.snapshot.macFundCents))
                        .font(.system(.headline, design: .rounded, weight: .heavy).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(entry.snapshot.macFundCents >= entry.vaultGoal ? "金库已满仓" :
                         "目标 \(CurrencyFormat.shortYuan(entry.vaultGoal))")
                        .font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                    BuckMeHeroMeter(value: entry.vaultProgress)
                }
            }
        }
        .foregroundStyle(BuckMeTheme.ink)
    }
}

@main
struct BuckMeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BuckMeWidget", provider: LedgerTimeline()) { entry in
            LedgerWidgetView(entry: entry)
        }
        .configurationDisplayName("buckme 随手记")
        .description("看今天花了多少，点一下就能记账。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}
