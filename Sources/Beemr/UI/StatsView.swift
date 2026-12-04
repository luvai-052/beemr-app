import Charts
import SwiftUI

/// Everything Beemr has moved, and how much time that saved.
struct StatsView: View {
    @Environment(AppModel.self) private var model
    private var stats: StatsStore { model.stats }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Stats").font(.system(size: 28, weight: .medium))
                    if let first = stats.firstDate {
                        Text("Since \(first.formatted(date: .long, time: .omitted)) on this Mac")
                            .foregroundStyle(.secondary)
                    }
                }
                if stats.runs.isEmpty {
                    empty
                } else {
                    timeSaved
                    figures
                    perDay
                    recent
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var empty: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Nothing here yet").font(.system(size: 15, weight: .medium))
                Text("Your first finished upload shows up here, with how long it would have taken on the Drive website.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: The moment: Beemr vs the website, as two bars

    private var timeSaved: some View {
        let web = stats.websiteSeconds
        let beemr = stats.activeSeconds
        let longest = max(web, beemr, 1)
        return Card {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Time saved").font(.system(size: 13)).foregroundStyle(.secondary)
                    Text(Fmt.duration(stats.savedSeconds))
                        .font(.system(size: 44, weight: .medium))
                        .monospacedDigit()
                    if let fun = FunScale.equivalent(stats.savedSeconds) {
                        Text(fun).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    comparisonBar(label: "Drive website, one file at a time", seconds: web, fraction: web / longest, color: Color.secondary.opacity(0.35))
                    comparisonBar(label: "Beemr", seconds: beemr, fraction: beemr / longest, color: Theme.accent)
                }
                Text("Estimated. The website uploads one file at a time, so it's measured at the speed a single Beemr connection reached on your network. Files Beemr skipped as duplicates count too.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func comparisonBar(label: String, seconds: Double, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.system(size: 13))
                Spacer()
                Text(Fmt.duration(seconds)).font(.meta).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 4)
                    .fill(color)
                    .frame(width: max(6, geo.size.width * fraction))
            }
            .frame(height: 12)
        }
    }

    // MARK: Figures

    private var figures: some View {
        HStack(alignment: .top, spacing: Theme.Space.l) {
            Card { Stat(label: "Uploaded", value: Fmt.bytes(stats.totalBytes), note: "\(stats.runs.count) uploads") }
            Card { Stat(label: "Files", value: stats.totalFiles.formatted()) }
            Card { Stat(label: "Duplicates skipped", value: stats.skippedFiles.formatted(), note: Fmt.bytes(stats.skippedBytes) + " not re-sent") }
            Card {
                Stat(label: "Average speed",
                     value: String(format: "%.0f Mbps", stats.averageSpeed * 8 / 1_000_000),
                     note: stats.fastest.map { String(format: "best %.0f Mbps", $0.averageSpeed * 8 / 1_000_000) })
            }
        }
    }

    // MARK: Chart: data per day

    private var perDay: some View {
        let days = stats.daily(days: 30)
        let today = Calendar.current.startOfDay(for: Date())
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Uploaded per day, last 30 days").font(.system(size: 13)).foregroundStyle(.secondary)
            Chart(days, id: \.day) { d in
                BarMark(
                    x: .value("Day", d.day, unit: .day),
                    y: .value("GB", Double(d.bytes) / 1_000_000_000)
                )
                .foregroundStyle(d.day == today ? Theme.accent : Color.secondary.opacity(0.45))
                .cornerRadius(2)
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(Theme.hairline)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text("\(v, specifier: "%.0f") GB").font(.meta) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated)).font(.meta)
                }
            }
            .frame(height: 220)
            .padding(Theme.Space.l)
            .background(.background.secondary, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
        }
    }

    // MARK: Recent uploads

    private var recent: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Recent uploads").font(.system(size: 13)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(stats.runs.suffix(12).reversed()) { r in
                    HStack(spacing: Theme.Space.l) {
                        Text(r.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                            .font(.meta).foregroundStyle(.tertiary).frame(width: 120, alignment: .leading)
                        Text(r.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Fmt.bytes(r.bytes)).font(.meta).frame(width: 80, alignment: .trailing)
                        Text(Fmt.duration(r.activeSeconds)).font(.meta).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                        Text(String(format: "%.0f Mbps", r.averageSpeed * 8 / 1_000_000)).font(.meta).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                        Text("−" + Fmt.duration(r.savedSeconds)).font(.meta).foregroundStyle(Theme.positive).frame(width: 80, alignment: .trailing)
                            .help("Time saved vs the Drive website")
                    }
                    .font(.system(size: 13))
                    .frame(height: 32)
                    Divider().opacity(0.4)
                }
            }
        }
    }
}
