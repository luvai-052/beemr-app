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
                    Text("Beemr sends several files at once, picks up after a dropped connection, skips what's already in Drive and checks every file when it lands.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 440, alignment: .leading)
                }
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
            // Mark: three lanes, the middle one carrying the load.
            VStack(alignment: .leading, spacing: 3) {
                Capsule().frame(width: 10, height: 3).foregroundStyle(.secondary)
                Capsule().frame(width: 16, height: 3).foregroundStyle(Theme.accent)
                Capsule().frame(width: 7, height: 3).foregroundStyle(.secondary)
            }
            .frame(width: 18)
            Text("Beemr").font(.system(size: 17, weight: .semibold))
        }
    }
}
