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
        Calendar.current.isDate(snapshot.updatedAt, equalTo: date, toGranularity: .month) ? snapshot.monthExpenseCents : 0
    }
    var budgetProgress: Double { min(1, max(0, Double(month) / Double(max(1, snapshot.budgetCents)))) }
    var nextMilestone: Int64 {
        [Int64(100_000), 500_000, 1_500_000, 2_500_000].first { $0 > snapshot.macFundCents } ?? 2_500_000
    }
    var vaultProgress: Double { min(1, max(0, Double(snapshot.macFundCents) / Double(nextMilestone))) }
}

private struct LedgerTimeline: TimelineProvider {
    func placeholder(in context: Context) -> LedgerEntry {
        let now = Date()
        return LedgerEntry(date: now, snapshot: BuckMeWidgetSnapshot(
            todayExpenseCents: 1_850, monthExpenseCents: 89_000, budgetCents: 300_000,
            macFundCents: 125_000, moodRaw: "hopeful", updatedAt: now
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

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                Gauge(value: entry.budgetProgress) {
                    Text("记一笔")
                } currentValueLabel: {
                    Image(systemName: "plus")
                }
                .gaugeStyle(.accessoryCircular)
                .accessibilityLabel("打开记一笔，本月已花 \(CurrencyFormat.yuan(entry.month))")
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Label("记一笔", systemImage: "plus.circle.fill").font(.headline).widgetAccentable()
                    Text("今日已花 \(CurrencyFormat.yuan(entry.today))").font(.caption.monospacedDigit())
                }
            case .systemMedium: medium
            default: small
            }
        }
        .widgetURL(URL(string: "buckme://quick-add"))
        .containerBackground(for: .widget) { BuckMeTheme.canvas }
    }

    private var brand: some View {
        HStack(spacing: 4) {
            BuckMeLogoMark(size: 20)
            Text(verbatim: "buckme").font(.subheadline.weight(.black))
        }
        .foregroundStyle(BuckMeTheme.purple).widgetAccentable()
    }

    private var today: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("今日已花").font(.caption).foregroundStyle(BuckMeTheme.muted)
            Text(CurrencyFormat.yuan(entry.today))
                .font(.system(.title2, design: .rounded, weight: .bold).monospacedDigit())
                .foregroundStyle(BuckMeTheme.ink).lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            brand
            Spacer(minLength: 1)
            today
            Spacer(minLength: 1)
            HStack {
                Text("Mac 金库")
                Spacer(minLength: 2)
                Text(entry.vaultProgress, format: .percent.precision(.fractionLength(0)))
            }
            .font(.caption2.weight(.medium)).foregroundStyle(BuckMeTheme.ink)
            ProgressView(value: entry.vaultProgress).tint(BuckMeTheme.purple)
        }
    }

    private var medium: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack { brand; Spacer(minLength: 0); Text("活期").font(.caption2) }
                Spacer(minLength: 0)
                today
                Spacer(minLength: 0)
                Text("本月预算").font(.caption2.weight(.semibold))
                ProgressView(value: entry.budgetProgress)
                    .tint(entry.month > entry.snapshot.budgetCents ? BuckMeTheme.danger : BuckMeTheme.purple)
                Text("\(CurrencyFormat.yuan(entry.month)) / \(CurrencyFormat.yuan(entry.snapshot.budgetCents))")
                    .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Label("Mac 金库", systemImage: "lock.fill").font(.caption.bold()).foregroundStyle(BuckMeTheme.purple)
                Spacer(minLength: 0)
                Text(CurrencyFormat.yuan(entry.snapshot.macFundCents))
                    .font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                Text(entry.snapshot.macFundCents >= entry.nextMilestone ? "里程碑已达成" : "下个里程碑")
                    .font(.caption2).foregroundStyle(BuckMeTheme.muted)
                Text(CurrencyFormat.compactMilestone(entry.nextMilestone)).font(.subheadline.bold())
                ProgressView(value: entry.vaultProgress).tint(BuckMeTheme.purple)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
