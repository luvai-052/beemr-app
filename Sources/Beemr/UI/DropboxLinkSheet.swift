import AppKit
import SwiftUI

/// Upload to a client's shared Dropbox folder: sign in once, paste the link.
struct DropboxLinkSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var link = ""
    @ViewState private var checking = false
    @ViewState private var error: String?
    @ViewState private var found: Destination?

    private var auth: DropboxAuthModel { model.dropboxAuth }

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
            } else if let account = auth.account {
                HStack {
                    Label(account.email, systemImage: "person.crop.circle")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Sign out") { auth.signOut(); found = nil }
                        .buttonStyle(.link).font(.system(size: 12))
                }
                TextField("Paste the Dropbox folder link", text: $link)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(resolve)
                    .onChange(of: link) { _, _ in found = nil; error = nil }
                if let found {
                    PlacePanel(symbol: "shippingbox", title: found.path.last ?? "Dropbox",
                               path: found.displayPath, footnote: "Files upload here, several at a time",
                               changeTitle: "Clear") { link = ""; self.found = nil }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Theme.negative)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("A file request link (dropbox.com/request/…) can't be used by apps. Ask the client to share the folder with your Dropbox email instead.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Sign in to Dropbox once. Beemr only uses it for folders you pick here.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button(auth.isSigningIn ? "Waiting for the browser…" : "Sign in to Dropbox") { auth.signIn() }
                        .buttonStyle(.glassProminent).tint(Theme.accent)
                        .disabled(auth.isSigningIn)
                    if auth.isSigningIn { Button("Cancel") { auth.cancelSignIn() }.buttonStyle(.glass) }
                }
                if let e = auth.errorMessage { Text(e).font(.callout).foregroundStyle(Theme.negative) }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                if auth.account != nil {
                    if found == nil {
                        Button(checking ? "Checking…" : "Find folder", action: resolve)
                            .buttonStyle(.glassProminent).tint(Theme.accent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || checking)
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
                link = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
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
