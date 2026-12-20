import SwiftUI

/// How fast Claude spend is burning: today by hour with a whole-day projection, the last 30 days,
/// and the per-day amount the rest of the month allows (his ask 2026-12-19: "I want to get feeling
/// if I can engage more powerful models or on the opposite need to tighten the belt").
///
/// The numbers come from `claude_spend_series.py`, which `allowance_probe.py` runs after each
/// spend reading (every 10 min): meter differences where the meter ran, transcript estimates
/// scaled to the meter elsewhere. This view only reads that file.
struct SpendSeries: Decodable, Sendable {
    struct Today: Decodable, Sendable {
        var spentUsd: Double
        var lastHourUsd: Double
        var projectedDayUsd: Double
        var hours: [Double]
        var hourSources: [String]
        var projectedHours: [Double]
        struct Thread: Decodable, Sendable {
            var title: String
            var todayUsd: Double
            var lastHourUsd: Double
        }

        var threadsRaw: [Thread]?
        var threads: [Thread] { threadsRaw ?? [] }
        var hourLabelsRaw: [String]?
        var projectedLabelsRaw: [String]?
        var hourLabels: [String] { hourLabelsRaw ?? [] }
        var projectedLabels: [String] { projectedLabelsRaw ?? [] }

        enum CodingKeys: String, CodingKey {
            case spentUsd, lastHourUsd, projectedDayUsd, hours, hourSources, projectedHours, modelsUsd
            case hourLabelsRaw = "hourLabels"
            case projectedLabelsRaw = "projectedLabels"
            case threadsRaw = "threads"
        }
        var modelsUsd: [String: Double]
    }

    struct Budget: Decodable, Sendable {
        var limitUsd: Double
        var remainingUsd: Double
        var daysLeft: Double
        var perDayUsd: Double
    }

    struct Day: Decodable, Sendable {
        var date: String
        var usd: Double
        var source: String
    }

    var generatedAt: String
    var account: String
    var today: Today
    var budget: Budget?
    var days: [Day]

    static let path = "~/.chief-data/run/state/claude-spend-series.json"

    static func load(path: String = SpendSeries.path) -> SpendSeries? {
        guard let data = FileManager.default.contents(atPath: path.expandingTilde) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(SpendSeries.self, from: data)
    }

    var generatedDate: Date? { OpenUsageISO8601.date(from: generatedAt) }
}

struct ClaudeSpendCharts: View {
    var palette: TanksPalette
    /// The signed-in Claude account; the charts show only when the series belongs to it.
    var activeEmail: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let series = SpendSeries.load(),
               activeEmail.map({ $0.caseInsensitiveCompare(series.account) == .orderedSame }) ?? false {
                SpendChartsContent(series: series, palette: palette, now: context.date)
            }
        }
    }
}

private struct SpendChartsContent: View {
    var series: SpendSeries
    var palette: TanksPalette
    var now: Date

    var body: some View {
        let t = series.today
        let perDay = series.budget?.perDayUsd
        VStack(alignment: .leading, spacing: 3 * S) {
            HStack(spacing: 0) {
                Text("today ").foregroundStyle(palette.dim)
                Text(Fmt.dollars(t.spentUsd)).fontWeight(.semibold)
                Text("  last hour ").foregroundStyle(palette.dim)
                Text(Fmt.dollars(t.lastHourUsd)).fontWeight(.semibold)
                Spacer(minLength: 4 * S)
                Text("day ≈ ").foregroundStyle(palette.dim)
                Text(Fmt.dollars(t.projectedDayUsd)).fontWeight(.semibold)
                    .foregroundStyle(perDay.map { t.projectedDayUsd > $0 ? palette.amber : palette.fg } ?? palette.fg)
            }
            .font(.system(size: 11 * S))
            .hoverTip("Spent since midnight PST, spent in the last 60 minutes, and today's total if the rest of the day runs at the last 7 days' average for each hour.\(staleNote)", tapToggles: false)

            todayChart(t, perDay: perDay)

            if let b = series.budget {
                let over = t.projectedDayUsd > b.perDayUsd
                Text("month max allows \(Fmt.dollars(b.perDayUsd))/day for \(Int(b.daysLeft.rounded())) days")
                    .font(.system(size: 10 * S))
                    .foregroundStyle(over ? palette.amber : palette.green)
                    .hoverTip("\(Fmt.dollars(b.remainingUsd)) left of the \(Fmt.dollars(b.limitUsd)) monthly maximum, spread over the days to the end of the month. The dashed lines mark this pace: \(Fmt.dollars(b.perDayUsd / 24)) per hour, \(Fmt.dollars(b.perDayUsd)) per day.", tapToggles: false)
            }

            monthChart(perDay: perDay)

            if !t.modelsUsd.isEmpty {
                Text("by model: " + t.modelsUsd.sorted { $0.value > $1.value }
                    .map { "\($0.key) \(Fmt.dollars($0.value))" }.joined(separator: " · "))
                    .font(.system(size: 10 * S))
                    .foregroundStyle(palette.dim)
                    .lineLimit(1)
                    .hoverTip("Today's spend by model, estimated from this Mac's transcripts at list price and scaled to the meter.", tapToggles: false)
            }

            // Which threads the money goes to (his yes 2026-12-19). Subagents count against their
            // parent thread.
            if !t.threads.isEmpty {
                VStack(alignment: .leading, spacing: 1 * S) {
                    HStack(spacing: 0) {
                        Text("thread")
                        Spacer(minLength: 4 * S)
                        Text("today").frame(width: 44 * S, alignment: .trailing)
                        Text("last hour").frame(width: 56 * S, alignment: .trailing)
                    }
                    .foregroundStyle(palette.dim2)
                    ForEach(Array(t.threads.prefix(4).enumerated()), id: \.offset) { _, th in
                        HStack(spacing: 0) {
                            Text(th.title).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 4 * S)
                            Text(Fmt.dollars(th.todayUsd)).fontWeight(.semibold)
                                .frame(width: 44 * S, alignment: .trailing)
                            Text(th.lastHourUsd >= 0.5 ? Fmt.dollars(th.lastHourUsd) : "–")
                                .foregroundStyle(th.lastHourUsd > (perDay ?? .infinity) / 24 ? palette.amber : palette.dim)
                                .frame(width: 56 * S, alignment: .trailing)
                        }
                    }
                }
                .font(.system(size: 10 * S))
                .hoverTip("Spend per thread today and in the last-hour bar, estimated from this Mac's transcripts and scaled to the meter. Subagents count against their parent thread. Amber: one thread alone is over the hourly pace the month allows.", tapToggles: false)
            }
        }
        .padding(.top, 6 * S)
        .overlay(alignment: .top) { Rectangle().fill(palette.line).frame(height: 1 * S) }
    }

    private var staleNote: String {
        guard let at = series.generatedDate, now.timeIntervalSince(at) > 25 * 60 else { return "" }
        return " Figures as of \(Fmt.dateTime(at))."
    }

    private func todayChart(_ t: SpendSeries.Today, perDay: Double?) -> some View {
        var bars: [BarChart.Bar] = []
        // Rolling 60-minute bins ending at the latest meter reading, so the last solid bar is the
        // headline's "last hour" (his catch 2026-12-19); the first bin, from midnight, is short.
        for (h, v) in t.hours.enumerated() {
            let est = (t.hourSources.indices.contains(h) ? t.hourSources[h] : "meter") == "estimate"
            let range = t.hourLabels.indices.contains(h) ? t.hourLabels[h] : Self.hourLabel(h)
            let last = h == t.hours.count - 1
            bars.append(.init(value: v, opacity: est ? 0.55 : 1,
                              tip: "\(range): \(Fmt.dollars(v))\(last ? " (last hour)" : "")\(est ? " (estimated)" : "")"))
        }
        let base = t.hours.count
        for (i, v) in t.projectedHours.enumerated() {
            let range = t.projectedLabels.indices.contains(i) ? t.projectedLabels[i] : Self.hourLabel(base + i)
            bars.append(.init(value: v, opacity: 0.2, tip: "\(range): about \(Fmt.dollars(v)) expected"))
        }
        return VStack(spacing: 1 * S) {
            BarChart(bars: bars, color: palette.claude, line: perDay.map { $0 / 24 }, lineColor: palette.amber,
                     height: 34 * S)
            HStack(spacing: 0) {
                ForEach([0, 6, 12, 18], id: \.self) { h in
                    Text(h == 0 ? "0h" : "\(h)").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 8.5 * S))
            .foregroundStyle(palette.dim2)
        }
    }

    private func monthChart(perDay: Double?) -> some View {
        let days = series.days
        let past = days.filter { $0.source != "partial" }
        let avg = past.isEmpty ? 0 : past.map(\.usd).reduce(0, +) / Double(past.count)
        let peak = past.max { $0.usd < $1.usd }
        // One shade for every day (his question 2026-12-19: a brighter metered bar read as a
        // highlight). Today adds a faint cap up to the projected day total.
        let projected = series.today.projectedDayUsd
        let bars = days.map { d in
            d.source == "partial"
                ? BarChart.Bar(value: d.usd, opacity: 1, ghost: max(projected, d.usd),
                               tip: "\(Self.dayLabel(d.date)): \(Fmt.dollars(d.usd)) so far, about \(Fmt.dollars(projected)) by midnight")
                : BarChart.Bar(value: d.usd, opacity: 1,
                               tip: "\(Self.dayLabel(d.date)): \(Fmt.dollars(d.usd))\(d.source == "estimate" ? " (estimated)" : "")")
        }
        return VStack(spacing: 1 * S) {
            BarChart(bars: bars, color: palette.claude, line: perDay, lineColor: palette.amber, height: 34 * S)
            HStack(spacing: 0) {
                Text("\(days.count) days").foregroundStyle(palette.dim2)
                    .hoverTip("Dec 18 onward is metered dollars. Earlier days are estimates from this Mac's transcripts at list price, scaled to the meter; days before Dec 17 ran on the Team plan and were not billed in dollars. The faint cap on today reaches the projected total by midnight.", tapToggles: false)
                Spacer(minLength: 4 * S)
                Text("avg \(Fmt.dollars(avg))/day").foregroundStyle(palette.dim)
                if let peak {
                    Text(" · peak \(Fmt.dollars(peak.usd)) \(Self.dayLabel(peak.date))").foregroundStyle(palette.dim)
                }
            }
            .font(.system(size: 8.5 * S))
            .lineLimit(1)
        }
    }

    static func hourLabel(_ h: Int) -> String { String(format: "%02d:00", h) }

    static func dayLabel(_ iso: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "America/Los_Angeles")
        guard let d = f.date(from: iso) else { return iso }
        f.dateFormat = "MMM d"
        return f.string(from: d)
    }
}

/// Plain vertical bars scaled to the tallest bar (or the reference line, if higher), with an
/// optional dashed horizontal reference line.
struct BarChart: View {
    struct Bar {
        var value: Double
        var opacity: Double
        /// Drawn faintly behind the bar up to this value (today's projected total).
        var ghost: Double? = nil
        var tip: String
    }

    var bars: [Bar]
    var color: Color
    var line: Double?
    var lineColor: Color
    var height: CGFloat

    var body: some View {
        let top = max(bars.map { max($0.value, $0.ghost ?? 0) }.max() ?? 0, line ?? 0, 0.01) * 1.08
        HStack(alignment: .bottom, spacing: 1 * S) {
            ForEach(bars.indices, id: \.self) { i in
                let b = bars[i]
                ZStack(alignment: .bottom) {
                    Rectangle().fill(Color.clear)
                    VStack(spacing: 1 * S) {
                        // The projected rest of the day, stacked on the spent part with a gap and a
                        // dashed outline (his ask 2026-12-19: a 20% wash behind the bar was too faint).
                        if let g = b.ghost, g > b.value {
                            Rectangle()
                                .fill(color.opacity(0.4))
                                .overlay(Rectangle().strokeBorder(color, lineWidth: 1 * S))
                                .frame(height: max(3 * S, height * (g - b.value) / top))
                        }
                        Rectangle()
                            .fill(color.opacity(b.opacity))
                            .frame(height: max(b.value > 0 ? 1 * S : 0, height * b.value / top))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .hoverTip(b.tip, tapToggles: false)
            }
        }
        .frame(height: height)
        .overlay(alignment: .bottom) {
            if let line, line > 0 {
                Path { p in
                    p.move(to: .zero)
                    p.addLine(to: CGPoint(x: 10_000, y: 0))
                }
                .stroke(lineColor, style: StrokeStyle(lineWidth: 1 * S, dash: [3 * S, 2 * S]))
                .frame(height: 1 * S)
                .clipped()
                .offset(y: -height * line / top)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.gray.opacity(0.35)).frame(height: 0.5 * S) }
    }
}
