import SwiftUI

/// "How it works": one short visual flow per thing Beemr does.
///
/// RELEASE RULE: every time a feature ships or changes, update `Guide.flows`
/// (and `Guide.version`) in the same commit. See RELEASING.md.
enum Guide {
    static let version = "v0.8.0"

    struct Step: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    struct Flow: Identifiable {
        let title: String
        let symbol: String
        let summary: String
        let steps: [Step]
        var id: String { title }
    }

    static let flows: [Flow] = [
        Flow(title: "Upload a shoot", symbol: "arrow.up", summary: "SSD or card to a Drive folder, several files at once.", steps: [
            Step(symbol: "externaldrive", title: "Plug in", detail: "Your SSD or card reader"),
            Step(symbol: "folder.badge.plus", title: "Drop a folder", detail: "Or click Upload and choose"),
            Step(symbol: "folder", title: "Pick the Drive folder", detail: "My Drive or a shared drive"),
            Step(symbol: "checklist", title: "Check and continue", detail: "Files already in Drive are skipped"),
            Step(symbol: "checkmark.seal", title: "Start upload", detail: "Every file is checked when it lands"),
        ]),
        Flow(title: "Download a folder", symbol: "arrow.down", summary: "A Drive or Dropbox link to real files on your SSD. No zips.", steps: [
            Step(symbol: "link", title: "Copy the link", detail: "The Drive or Dropbox folder you were sent"),
            Step(symbol: "doc.on.clipboard", title: "Click Download", detail: "The link fills in. Dropbox asks you to sign in once"),
            Step(symbol: "externaldrive", title: "Choose where it goes", detail: "For example your editing SSD"),
            Step(symbol: "checkmark.seal", title: "Start download", detail: "Big videos come down in pieces at once"),
        ]),
        Flow(title: "Copy a camera card", symbol: "sdcard", summary: "Card to your SSD, checked file by file. Nothing on the card is deleted.", steps: [
            Step(symbol: "sdcard", title: "1. Pick the card", detail: "Cards, then Copy a card. Click the card, or choose a folder"),
            Step(symbol: "folder", title: "2. Choose where it goes", detail: "Videos and Photos folders. Green means it fits"),
            Step(symbol: "slider.horizontal.3", title: "3. Check the settings", detail: "Camera media only, backup drive, part of the card. Press Looks right, for every card"),
            Step(symbol: "checkmark.seal", title: "4. Copy", detail: "One button. Each file is read back and compared with the card"),
            Step(symbol: "eject", title: "Safe to format, then Eject", detail: "Only when the whole card is verified. Part of a card says Copy successful"),
        ]),
        Flow(title: "Verify a copy", symbol: "checkmark.seal", summary: "Check a copy is still perfect, before you format or archive.", steps: [
            Step(symbol: "folder", title: "1. Pick the copied folder", detail: "Cards, then Verify a copy"),
            Step(symbol: "sdcard", title: "2. Check against", detail: "The card itself (most thorough), or the saved hash list when the card is gone"),
            Step(symbol: "checkmark.seal", title: "3. Verify", detail: "Reads only. All match, or a list of what doesn't. History keeps the log"),
        ]),
        Flow(title: "A client's Dropbox folder", symbol: "shippingbox", summary: "Rarely needed. For a client who shares a Dropbox folder with you.", steps: [
            Step(symbol: "envelope.open", title: "Accept their invite", detail: "They share the folder with Can edit"),
            Step(symbol: "person.crop.circle", title: "Open your account menu", detail: "Top right, then Upload to a Dropbox folder"),
            Step(symbol: "link", title: "Paste the folder link", detail: "Sign in to Dropbox the first time"),
            Step(symbol: "arrow.up", title: "Upload as usual", detail: "Checked file by file, like Drive"),
        ]),
        Flow(title: "Run it later", symbol: "clock", summary: "Start a big upload overnight when the line is quiet.", steps: [
            Step(symbol: "checklist", title: "Check and continue", detail: "Set up the upload as usual"),
            Step(symbol: "clock", title: "Start later", detail: "Tonight at 1 AM, or pick a time"),
            Step(symbol: "powerplug", title: "Leave the Mac on", detail: "Plugged in, lid open"),
        ]),
    ]
}

struct GuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        Text("How it works").font(.system(size: 28, weight: .medium))
                        Text("Everything Beemr does, a few steps each. Updated with every release (\(Guide.version)).")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { Tour.shared.start() } label: {
                        Label("Take the tour", systemImage: "sparkle.magnifyingglass")
                            .padding(.horizontal, Theme.Space.s)
                            .frame(height: 32)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                }
                ForEach(Guide.flows) { flow in
                    FlowCard(flow: flow)
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct FlowCard: View {
    let flow: Guide.Flow

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: flow.symbol)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Theme.accent.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(flow.title).font(.system(size: 15, weight: .semibold))
                        Text(flow.summary).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(flow.steps.enumerated()), id: \.element.id) { i, step in
                        if i > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 20, height: 40)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: step.symbol)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(i == flow.steps.count - 1 ? Theme.accent : .primary)
                                    .frame(width: 40, height: 40)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline))
                                Text("\(i + 1)")
                                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                                    .foregroundStyle(Theme.onAccent)
                                    .frame(width: 15, height: 15)
                                    .background(Circle().fill(Theme.accent))
                                    .offset(x: 5, y: -5)
                            }
                            Text(step.title).font(.system(size: 12, weight: .semibold))
                            Text(step.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}
