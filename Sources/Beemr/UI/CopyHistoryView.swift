import AppKit
import SwiftUI

/// A copy or verify log, kept 15 days in ~/Library/Logs/Beemr/Card copies.
struct LogFile: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }

    var title: String {
        // "2026-12-05 134501 Untitled.log" -> "Untitled"
        let name = url.deletingPathExtension().lastPathComponent
        let parts = name.split(separator: " ", maxSplits: 2)
        return parts.count == 3 ? String(parts[2]) : name
    }

    var date: Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
    }

    /// The last result line in the log, in plain words.
    var result: (text: String, ok: Bool?) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return ("", nil) }
        for line in text.split(separator: "\n").reversed() {
            if line.contains("VERIFY RESULT: ALL") { return ("All files match", true) }
            if line.contains("VERIFY RESULT:") { return ("Problems found", false) }
            if line.contains("VERIFY STOPPED") { return ("Verify stopped", nil) }
            if line.hasSuffix("  SAFE TO FORMAT") { return ("Safe to format", true) }
            if line.contains("COPY SUCCESSFUL") { return ("Copy successful, part of the card", true) }
            if line.contains("STOPPED by you") { return ("Stopped", nil) }
            if line.hasSuffix("  NOT SAFE TO FORMAT") {
                return text.contains("FAILED (") ? ("Some files failed", false) : ("Not finished", nil)
            }
        }
        return ("In progress", nil)
    }

    static func all() -> [LogFile] {
        let items = (try? FileManager.default.contentsOfDirectory(at: CopyLog.folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return items.filter { $0.pathExtension == "log" }.map(LogFile.init).sorted { $0.date > $1.date }
    }
}

/// Copy history on the Cards screen: every copy and verify of the last 15 days.
struct CopyHistoryCard: View {
    @ViewState private var logs: [LogFile] = []
    @ViewState private var viewing: LogFile?
    @ViewState private var showAll = false

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Copy history").font(.system(size: 14, weight: .medium))
                        Text("Every card copy and verify from the last \(CopyLog.keepDays) days, with each file and its checksum.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    QuietButton("Refresh", symbol: "arrow.clockwise") { reload() }
                }
                if logs.isEmpty {
                    Text("Nothing copied yet.").font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                ForEach(showAll ? logs : Array(logs.prefix(6))) { log in
                    let r = log.result
                    Button { viewing = log } label: {
                        HStack(spacing: Theme.Space.m) {
                            Image(systemName: r.ok == true ? "checkmark.circle.fill" : r.ok == false ? "xmark.octagon.fill" : "circle.dashed")
                                .foregroundStyle(r.ok == true ? Theme.positive : r.ok == false ? Theme.negative : .secondary)
                            Text(log.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(r.text).font(.system(size: 12)).foregroundStyle(.secondary)
                            Spacer()
                            Text(log.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6).padding(.horizontal, Theme.Space.s)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if logs.count > 6 {
                    QuietButton(showAll ? "Show fewer" : "Show all \(logs.count)", symbol: showAll ? "chevron.up" : "chevron.down") { showAll.toggle() }
                }
            }
        }
        .onAppear(perform: reload)
        .sheet(item: $viewing) { LogViewer(file: $0) }
    }

    private func reload() { logs = LogFile.all() }
}

/// Shows a log as text inside Beemr.
struct LogViewer: View {
    let file: LogFile
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.title).font(.system(size: 17, weight: .semibold))
                    Text(file.date.formatted(date: .complete, time: .shortened)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                QuietButton("Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent).tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Space.m)
            }
            .background(Theme.fill, in: .rect(cornerRadius: 10))
        }
        .padding(Theme.Space.xl)
        .frame(width: 820, height: 560)
        .onAppear { text = (try? String(contentsOf: file.url, encoding: .utf8)) ?? "Couldn't read this log." }
    }
}
