import AppKit
import SwiftUI

/// Step 3: the live run, and the summary when it's done.
struct TransferView: View {
    @Environment(AppModel.self) private var model
    let session: UploadSession

    private var isFinished: Bool { session.phase == .finished }
    private var isQueued: Bool { session.phase == .queued }
    private var pausedReason: String? {
        if case .paused(let why) = session.phase { return why ?? "Paused" }
        return nil
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                    header
                    if isFinished { summary; offloadSlate } else if !isQueued { lanes }
                    if !session.failed.isEmpty { failures }
                    recent
                }
                .padding(Theme.Space.xxl)
                .padding(.bottom, 96)
                .frame(maxWidth: 1040, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            transport
                .padding(.bottom, Theme.Space.xl)
        }
    }

    // MARK: Header: the key figure and one progress bar

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(isFinished ? landedLabel : isQueued ? queuedLabel : (pausedReason ?? "Beaming \(session.parallel) file\(session.parallel == 1 ? "" : "s") at once"))
                        .font(.system(size: 13))
                        .foregroundStyle(pausedReason != nil && !isFinished ? Theme.accent : .secondary)
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        Text(Fmt.bytes(session.sentBytes)).font(.system(size: 40, weight: .medium)).monospacedDigit()
                        Text("of \(Fmt.bytes(session.totalBytes))").font(.system(size: 17)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !isFinished && !isQueued {
                    VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                        Text("Time left").font(.system(size: 13)).foregroundStyle(.secondary)
                        Text(session.phase == .uploading ? shortTimeLeft(session.eta) : "Paused")
                            .font(.system(size: 28, weight: .regular))
                            .contentTransition(.numericText())
                    }
                }
            }
            Track(fraction: session.progress, color: isFinished && session.failed.isEmpty ? Theme.positive : Theme.accent, height: 6)
            HStack(spacing: Theme.Space.xl) {
                Text("\(session.doneCount) of \(session.live.included) files").monospacedDigit()
                if !isFinished && !isQueued {
                    Text(Fmt.speed(session.bytesPerSecond))
                    Text("\(session.parallel) parallel")
                }
            }
            .font(.meta)
            .foregroundStyle(.secondary)
            if let note = session.networkNote, !isFinished {
                NoteBanner(text: note)
            }
        }
    }

    // MARK: Lanes: the moment of the screen

    private var lanes: some View {
        let active = session.active.sorted { ($0.lane ?? 0) < ($1.lane ?? 0) }
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text("On the wire").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                Text("Lanes open and close on their own to fit your connection")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            VStack(spacing: Theme.Space.s) {
                if active.isEmpty {
                    Text(pausedReason != nil ? "Lanes are resting while paused" : "Warming up the lanes")
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 72)
                }
                ForEach(Array(active.enumerated()), id: \.element.id) { i, item in
                    LaneRow(
                        index: i + 1,
                        name: item.file.relativePath,
                        kind: item.file.kind,
                        fraction: item.file.size == 0 ? 1 : Double(item.sent) / Double(item.file.size),
                        detail: "\(Fmt.bytes(item.sent)) / \(Fmt.bytes(item.file.size))")
                }
            }
            .padding(Theme.Space.l)
            .background(.background.secondary, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
            .animation(Theme.ease, value: active.map(\.id))
        }
    }

    // MARK: Finished summary

    private var summary: some View {
        let duration = (session.finishedAt ?? Date()).timeIntervalSince(session.startedAt ?? Date())
        let verified = session.items.lazy.filter { $0.verified == true }.count
        return Card {
            HStack(alignment: .top, spacing: Theme.Space.xl) {
                Stat(label: "Files", value: "\(session.doneCount)")
                Stat(label: "Took", value: Fmt.duration(duration))
                Stat(label: "Average speed", value: duration > 0 ? Fmt.speed(Double(session.sentBytes) / duration) : "–")
                Stat(label: "Checksums matched", value: "\(verified)", note: "of \(session.doneCount) uploaded")
            }
        }
    }

    // MARK: Failures

    private var failures: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text("\(session.failed.count) files didn't upload").font(.system(size: 15, weight: .medium))
                Spacer()
                Button("Retry these") { session.retryFailed() }.buttonStyle(.glass)
                    .disabled(session.phase == .uploading)
            }
            VStack(spacing: 0) {
                ForEach(session.failed.prefix(50)) { item in
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.negative).frame(width: 16)
                        Text(item.file.relativePath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if case .failed(let why) = item.status {
                            Text(why).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .font(.system(size: 13))
                    .frame(height: 28)
                }
            }
        }
    }

    // MARK: Recently finished, with the checksum tag

    private var recent: some View {
        let done = session.live.recent
        return Group {
            if !done.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text(isFinished ? "Last files" : "Just finished").font(.system(size: 13)).foregroundStyle(.secondary)
                    ForEach(done) { item in
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: item.file.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                            Text(item.file.relativePath).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            ChecksumTag(verified: item.verified)
                            Text(Fmt.bytes(item.file.size)).font(.meta).foregroundStyle(.tertiary)
                                .frame(width: 72, alignment: .trailing)
                        }
                        .font(.system(size: 13))
                        .frame(height: 28)
                    }
                }
            }
        }
    }

    // MARK: Floating transport bar (Liquid Glass)

    private var transport: some View {
        GlassEffectContainer(spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                if isFinished {
                    Button { openInDrive() } label: {
                        Label("Open in \(session.place)", systemImage: "arrow.up.right.square").padding(.horizontal, Theme.Space.xs)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    if session.place == "Drive" {
                        Button { copyLink() } label: { Label("Copy link for editors", systemImage: "link") }
                            .buttonStyle(.glass)
                            .help("Copies the Drive folder link. Editors paste it into Beemr's Download screen to get the whole folder fast.")
                    }
                    Button { model.selection = .newUpload } label: { Label("New upload", systemImage: "plus") }
                        .buttonStyle(.glass)
                } else if isQueued {
                    Button { model.moveUp(session) } label: { Label("Move up", systemImage: "arrow.up") }
                        .buttonStyle(.glass)
                        .disabled(model.position(of: session) == 1)
                    Button(role: .destructive) { model.remove(session) } label: { Label("Remove", systemImage: "xmark") }
                        .buttonStyle(.glass)
                } else {
                    if session.phase == .uploading {
                        Button { session.pause() } label: { Label("Pause", systemImage: "pause.fill").padding(.horizontal, Theme.Space.xs) }
                            .buttonStyle(.glassProminent)
                            .tint(Theme.accent)
                    } else {
                        Button { session.resume() } label: { Label("Resume", systemImage: "play.fill").padding(.horizontal, Theme.Space.xs) }
                            .buttonStyle(.glassProminent)
                            .tint(Theme.accent)
                    }
                    Button { openInDrive() } label: { Label("Open in \(session.place)", systemImage: "arrow.up.right.square") }
                        .buttonStyle(.glass)
                    Button(role: .destructive) { model.remove(session) } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(.glass)
                        .help("Stops the run. Partial uploads are kept and continue if you upload the same folder again.")
                }
            }
            .controlSize(.large)
            .labelStyle(.titleAndIcon)
        }
    }

    private var landedLabel: String {
        session.failed.isEmpty ? "Landed. Every file is in \(session.place)" : "Landed, with \(session.failed.count) to retry"
    }

    private var queuedLabel: String {
        if let n = model.position(of: session), n > 1 { return "In the queue, #\(n)" }
        return "Next up, after \(model.runningJob?.title ?? "the current upload")"
    }

    /// The finished run's footer line, written like the slate on an offload report.
    private var offloadSlate: some View {
        Text("Offload report · \(session.title) · \((session.finishedAt ?? Date()).formatted(date: .abbreviated, time: .shortened)) · Beemr by Luvai D.")
            .font(.meta)
            .foregroundStyle(.tertiary)
            .textSelection(.enabled)
    }

    private func openInDrive() {
        if let url = session.folderURL() { NSWorkspace.shared.open(url) }
    }

    private func copyLink() {
        guard let url = session.folderURL() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}
