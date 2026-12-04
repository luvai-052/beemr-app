import AppKit
import SwiftUI

/// Upload to a client's shared Dropbox folder: sign in once, paste the link.
struct DropboxLinkSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var checking = false
    @ViewState private var error: String?
    @ViewState private var found: Destination?

    private var auth: DropboxAuthModel { model.dropboxAuth }
    private var link: String { model.dropboxLinkText }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Upload to a Dropbox folder").font(.system(size: 17, weight: .semibold))
                    Text("For a folder a client shared with your Dropbox, with edit access.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            if !auth.isConfigured {
                Text("This copy of Beemr isn't set up for Dropbox yet. See DROPBOX.md in the project.")
                    .foregroundStyle(.secondary)
            } else {
                steps
                TextField("Paste the Dropbox folder link", text: Binding(get: { model.dropboxLinkText }, set: { model.dropboxLinkText = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(primary)
                    .onChange(of: model.dropboxLinkText) { _, _ in found = nil; error = nil }
                if let found {
                    PlacePanel(symbol: "shippingbox", title: found.path.last ?? "Dropbox",
                               path: found.displayPath, footnote: "Files upload here, several at a time",
                               changeTitle: "Clear") { model.dropboxLinkText = ""; self.found = nil }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Theme.negative)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let e = auth.errorMessage { Text(e).font(.callout).foregroundStyle(Theme.negative) }
                if let account = auth.account {
                    HStack {
                        Label("Dropbox: \(account.email)", systemImage: "person.crop.circle")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Sign out") { auth.signOut(); found = nil }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                if auth.isConfigured {
                    if found == nil {
                        Button(primaryTitle, action: primary)
                            .buttonStyle(.glassProminent).tint(Theme.accent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || checking || auth.isSigningIn)
                    } else {
                        Button("Use this folder") {
                            model.destination = found
                            dismiss()
                        }
                        .buttonStyle(.glassProminent).tint(Theme.accent)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 520)
        .onAppear {
            if link.isEmpty, let clip = NSPasteboard.general.string(forType: .string), clip.contains("dropbox.com/") {
                model.dropboxLinkText = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // Signed in from here: carry straight on and find the folder.
        .onChange(of: auth.account) { _, new in
            if new != nil, !link.isEmpty, found == nil { resolve() }
        }
    }

    /// Three numbered steps so it's clear what happens, with the current one lit.
    private var steps: some View {
        let signedIn = auth.account != nil
        return VStack(alignment: .leading, spacing: 6) {
            step(1, "Paste the folder link the client shared", done: !link.isEmpty)
            step(2, signedIn ? "Signed in to Dropbox" : "Sign in to Dropbox (once, in your browser)", done: signedIn)
            step(3, "Beemr finds the folder, then upload as usual", done: found != nil)
        }
        .font(.system(size: 12))
    }

    private func step(_ n: Int, _ text: String, done: Bool) -> some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                .foregroundStyle(done ? Theme.positive : .secondary)
            Text(text).foregroundStyle(done ? .primary : .secondary)
        }
    }

    private var primaryTitle: String {
        if auth.isSigningIn { return "Waiting for the browser…" }
        if checking { return "Checking…" }
        return auth.account == nil ? "Sign in to Dropbox and continue" : "Find folder"
    }

    private func primary() {
        if auth.account == nil { auth.signIn() } else { resolve() }
    }

    private func resolve() {
        guard let dropbox = model.dropbox, !link.isEmpty else { return }
        if link.contains("dropbox.com/request/") {
            error = "That's a file request link. Apps can't upload to those. Ask the client to share the folder with your Dropbox email with \u{201C}Can edit\u{201D}."
            return
        }
        checking = true
        error = nil
        let text = link
        Task {
            defer { checking = false }
            do { found = try await dropbox.resolveSharedFolder(link: text) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// Settings › Dropbox: who is signed in, and a way out.
struct DropboxSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let auth = model.dropboxAuth
        Form {
            Section {
                if !auth.isConfigured {
                    Text("Not set up in this copy of Beemr. See DROPBOX.md.").foregroundStyle(.secondary)
                } else if let a = auth.account {
                    LabeledContent("Signed in as", value: a.email)
                    Button("Sign out of Dropbox") { auth.signOut() }
                } else {
                    Button(auth.isSigningIn ? "Waiting for the browser…" : "Sign in to Dropbox") { auth.signIn() }
                        .disabled(auth.isSigningIn)
                }
            } footer: {
                Text("Only used when an upload goes to a client's shared Dropbox folder.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 200)
    }
}
