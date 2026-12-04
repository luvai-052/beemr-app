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
                    if !stats.downloads.isEmpty { downloadFigures }
                    perDay
                    recent
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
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

    // MARK: Combined totals (uploads and downloads)

    private var allWebsite: Double { stats.runs.reduce(0) { $0 + $1.websiteSeconds } }
    private var allActive: Double { stats.runs.reduce(0) { $0 + $1.activeSeconds } }
    private var allSaved: Double { stats.runs.reduce(0) { $0 + $1.savedSeconds } }

    private func plural(_ n: Int, _ word: String) -> String {
        "\(n.formatted()) \(word)\(n == 1 ? "" : "s")"
    }

    private var acrossLine: String {
        var parts: [String] = []
        if !stats.uploads.isEmpty { parts.append(plural(stats.uploads.count, "upload")) }
        if !stats.downloads.isEmpty { parts.append(plural(stats.downloads.count, "download")) }
        return "Across " + parts.joined(separator: " and ")
    }

    // MARK: The moment: Beemr vs the website, as two bars

    private var timeSaved: some View {
        let web = allWebsite
        let beemr = allActive
        let longest = max(web, beemr, 1)
        return Card {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Time saved").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Text(Fmt.duration(allSaved))
                        .font(.system(size: 44, weight: .medium))
                        .monospacedDigit()
                    Text([acrossLine, FunScale.equivalent(allSaved)].compactMap { $0 }.joined(separator: ". "))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    comparisonBar(label: "Drive website, one file at a time", seconds: web, fraction: web / longest, color: Color.secondary.opacity(0.35))
                    comparisonBar(label: "Beemr", seconds: beemr, fraction: beemr / longest, color: Theme.accent)
                }
                Text("Estimated at the speed one Beemr connection reached on your network, since the website moves one file at a time. Skipped duplicates count too.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func comparisonBar(label: String, seconds: Double, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.system(size: 13))
                Spacer()
                Text(Fmt.duration(seconds)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 4)
                    .fill(color)
                    .frame(width: max(6, geo.size.width * fraction))
            }
            .frame(height: 10)
        }
    }

    // MARK: Figures, one quiet section per direction

    private var figures: some View {
        let skipped = stats.skippedFiles
        let skippedNote = skipped == 0
            ? "No duplicates skipped"
            : "\(plural(skipped, "duplicate")) skipped"
        return StatSection(title: "Uploads", symbol: "arrow.up") {
            FigureStrip(cells: [
                .init(label: "Uploaded", value: Fmt.bytes(stats.totalBytes), note: plural(stats.uploads.count, "upload")),
                .init(label: "Files", value: stats.totalFiles.formatted(), note: skippedNote),
                .init(label: "Average speed",
                      value: String(format: "%.0f Mbps", stats.averageSpeed * 8 / 1_000_000),
                      note: stats.fastest.map { String(format: "Best %.0f Mbps", $0.averageSpeed * 8 / 1_000_000) }),
                .init(label: "Time saved", value: Fmt.duration(stats.savedSeconds), note: "vs the Drive website"),
            ])
        }
    }

    private var downloadFigures: some View {
        StatSection(title: "Downloads", symbol: "arrow.down") {
            FigureStrip(cells: [
                .init(label: "Downloaded", value: Fmt.bytes(stats.downloadedBytes), note: plural(stats.downloads.count, "download")),
                .init(label: "Files", value: stats.downloadedFiles.formatted(), note: "Checked against Drive"),
                .init(label: "Average speed",
                      value: String(format: "%.0f Mbps", stats.downloadAverageSpeed * 8 / 1_000_000),
                      note: nil),
                .init(label: "Time saved", value: Fmt.duration(stats.downloadSavedSeconds), note: "vs one file at a time"),
            ])
        }
    }

    // MARK: Chart: data per day, both directions

    private var perDay: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = cal.date(byAdding: .day, value: -29, to: today) ?? today
        var buckets: [Date: (up: Int64, down: Int64)] = [:]
        for r in stats.runs where r.date >= start {
            let d = cal.startOfDay(for: r.date)
            var b = buckets[d] ?? (0, 0)
            if r.isDownload { b.down += r.bytes } else { b.up += r.bytes }
            buckets[d] = b
        }
        let points: [DayPoint] = (0..<30).flatMap { offset -> [DayPoint] in
            guard let day = cal.date(byAdding: .day, value: offset, to: start) else { return [] }
            let b = buckets[day] ?? (0, 0)
            return [DayPoint(day: day, kind: "Uploaded", gb: Double(b.up) / 1_000_000_000),
                    DayPoint(day: day, kind: "Downloaded", gb: Double(b.down) / 1_000_000_000)]
        }
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text("Moved per day, last 30 days").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                legendDot(Theme.accent, "Uploaded")
                legendDot(Theme.kind(.photo), "Downloaded")
            }
            Chart(points) { p in
                BarMark(
                    x: .value("Day", p.day, unit: .day),
                    y: .value("GB", p.gb)
                )
                .foregroundStyle(p.kind == "Uploaded" ? Theme.accent : Theme.kind(.photo))
                .cornerRadius(2)
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(Theme.hairline)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text("\(v, specifier: "%.0f") GB").font(.system(size: 11).monospacedDigit()) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated)).font(.system(size: 11))
                }
            }
            .frame(height: 200)
            .padding(Theme.Space.xl)
            .background(.background.secondary, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
        }
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.leading, Theme.Space.m)
    }

    // MARK: Recent uploads

    private var recent: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Recent").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(stats.runs.suffix(12).reversed()) { r in
                    HStack(spacing: Theme.Space.l) {
                        Image(systemName: r.isDownload ? "arrow.down" : "arrow.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                            .help(r.isDownload ? "Download" : "Upload")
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

private struct DayPoint: Identifiable {
    let day: Date
    let kind: String
    let gb: Double
    var id: String { "\(day.timeIntervalSince1970)-\(kind)" }
}

/// A direction's figures under a small titled rule, so Uploads and Downloads
/// read as two quiet chapters below the combined total.
private struct StatSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Theme.accent.opacity(0.14)))
                Text(title).font(.system(size: 15, weight: .semibold))
                Rectangle().fill(Theme.hairline).frame(height: 1)
                    .padding(.leading, Theme.Space.s)
            }
            content
        }
    }
}

/// Four figures in one panel, split by hairlines. One panel keeps every cell the
/// same height, and notes stay on one line.
private struct FigureStrip: View {
    struct Cell: Identifiable {
        let label: String
        let value: String
        let note: String?
        var id: String { label }
    }
    let cells: [Cell]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.element.id) { i, c in
                if i > 0 {
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                        .padding(.vertical, Theme.Space.xs)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(c.label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(c.value)
                        .font(.system(size: 22, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(c.note ?? " ")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.xl)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Theme.Space.xl)
        .background(.background.secondary, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
    }
}
