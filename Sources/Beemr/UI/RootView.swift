import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if !model.auth.isConfigured {
                SetupNeededView()
            } else if model.auth.account == nil {
                SignInView()
            } else if model.draft != nil {
                MainView()
            }
        }
        .animation(Theme.ease, value: model.auth.account)
    }
}

// MARK: Sign in

struct SignInView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                Wordmark()
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    Text("Get a shoot off your drive and into the team folder")
                        .font(.system(size: 32, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Beemr sends several files at once, picks up after a dropped connection, skips what's already in Drive and checks every file when it lands. It brings Drive folders back down the same way, and copies camera cards to your SSD.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 440, alignment: .leading)
                }
                AdvantageCard()
                    .frame(maxWidth: 460, alignment: .leading)
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    if model.auth.isSigningIn {
                        HStack(spacing: Theme.Space.m) {
                            ProgressView().controlSize(.small)
                            Text("Finish signing in in your browser")
                                .foregroundStyle(.secondary)
                            Button("Cancel") { model.auth.cancelSignIn() }
                                .buttonStyle(.glass)
                        }
                        .frame(height: 44)
                    } else {
                        Button { model.auth.signIn() } label: {
                            Label("Sign in with Google", systemImage: "person.crop.circle")
                                .padding(.horizontal, Theme.Space.s)
                                .frame(height: 32)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                        .controlSize(.large)
                    }
                    if let error = model.auth.errorMessage {
                        Text(error).font(.callout).foregroundStyle(Theme.negative)
                    }
                    Text("Works with personal Gmail and Google Workspace accounts. The first time, Google may say the app isn't verified. Choose Advanced, then Go to Beemr.")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: 420, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Theme.Space.xxxl)
            .frame(maxWidth: .infinity, alignment: .leading)

            LanePreview()
                .padding(Theme.Space.xxxl)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.fill)
        }
    }
}

/// The case for Beemr in one glance: a worked example, clearly labelled as one.
/// Numbers: 150 GB on a 300 Mbps line is about 67 minutes at full speed
/// (Beemr's parallel lanes get close to that). One file at a time over a single
/// connection usually reaches a quarter of it, about 4 hours 30 minutes.
private struct AdvantageCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("A 150 GB shoot on a 300 Mbps line")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text("Example")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.fill))
            }
            bar("Drive website, one file at a time", "about 4h 30m", fraction: 1, color: Color.secondary.opacity(0.35))
            bar("Beemr, several files at once", "about 1h 10m", fraction: 0.26, color: Theme.accent)
            HStack(spacing: Theme.Space.l) {
                point("arrow.triangle.2.circlepath", "Resumes after a drop")
                point("square.on.square", "Skips what's there")
                point("checkmark.seal", "Checks every file")
            }
            .padding(.top, Theme.Space.xs)
        }
        .padding(Theme.Space.l)
        .background(.background.secondary, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairline))
    }

    private func bar(_ label: String, _ time: String, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Text(time).font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 3)
                    .fill(color)
                    .frame(width: max(6, geo.size.width * fraction))
            }
            .frame(height: 8)
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.accent)
        }
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
    }
}

/// A still of the transfer screen with plausible data, so a new editor sees
/// what's about to happen before signing in.
private struct LanePreview: View {
    private let rows: [(String, FileKind, Double, String)] = [
        ("A014_C003_1121.mov", .video, 0.72, "18.4 GB"),
        ("Panel_Main_Cam_B.mp4", .video, 0.41, "42.1 GB"),
        ("DSC08812.ARW", .photo, 0.9, "48 MB"),
        ("DSC08813.ARW", .photo, 0.35, "47 MB"),
        ("BROLL_street_04.mp4", .video, 0.58, "2.3 GB"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .firstTextBaseline) {
                Text("61.8 of 142.6 GB").font(.figure)
                Spacer()
                Text("38.2 MB/s").font(.meta).foregroundStyle(.secondary)
            }
            VStack(spacing: Theme.Space.s) {
                ForEach(rows.indices, id: \.self) { i in
                    let r = rows[i]
                    LaneRow(index: i + 1, name: r.0, kind: r.1, fraction: r.2, detail: r.3)
                }
            }
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .allowsHitTesting(false)
    }
}

// MARK: Setup needed (no OAuth client bundled)

struct SetupNeededView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Wordmark()
            Text("This copy of Beemr isn't connected to Google yet")
                .font(.system(size: 24, weight: .medium))
            Text("Whoever set up Beemr for your team needs to add the Google sign-in file. Put google-client.json in ~/Library/Application Support/Beemr, or rebuild the app with it in the Config folder. The setup guide in the project explains both.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: 520, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open the folder") {
                NSWorkspace.shared.open(AppConfig.supportDirectory)
            }
            .buttonStyle(.glass)
        }
        .padding(Theme.Space.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct Wordmark: View {
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            BeemrMark().frame(width: 20, height: 20)
            Text("Beemr").font(.system(size: 17, weight: .semibold))
        }
    }
}

/// The app icon's mark at small size: the amber lane beams up to Drive,
/// the darker one brings files back down.
struct BeemrMark: View {
    var body: some View {
        Canvas { ctx, size in
            let u = size.width / 100
            func lane(y: CGFloat, from x0: CGFloat, to x1: CGFloat, head: CGFloat, color: Color) {
                var p = Path()
                p.addRoundedRect(in: CGRect(x: x0 * u, y: (y - 5) * u, width: (x1 - x0) * u, height: 10 * u),
                                 cornerSize: CGSize(width: 5 * u, height: 5 * u))
                var h = Path()
                let tip = head > 0 ? x1 + head : x0 + head
                let base = head > 0 ? x1 : x0
                h.move(to: CGPoint(x: base * u, y: (y - 11) * u))
                h.addLine(to: CGPoint(x: tip * u, y: y * u))
                h.addLine(to: CGPoint(x: base * u, y: (y + 11) * u))
                h.closeSubpath()
                ctx.fill(p, with: .color(color))
                ctx.fill(h, with: .color(color))
            }
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.rotate(by: .degrees(-45))
            ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
            func pill(y: CGFloat, from x0: CGFloat, to x1: CGFloat) {
                let r = CGRect(x: x0 * u, y: (y - 4) * u, width: (x1 - x0) * u, height: 8 * u)
                ctx.fill(Path(roundedRect: r, cornerRadius: 4 * u), with: .color(.secondary.opacity(0.55)))
            }
            pill(y: 20, from: 34, to: 60)
            lane(y: 36, from: 12, to: 72, head: 18, color: Theme.accent)
            lane(y: 60, from: 28, to: 88, head: -18, color: Theme.accent.opacity(0.55))
            pill(y: 76, from: 42, to: 68)
        }
        .accessibilityHidden(true)
    }
}
