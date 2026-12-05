import SwiftUI

/// Browse My Drive and shared drives to pick the destination folder.
struct DrivePickerSheet: View {
    let provider: CloudProvider
    let initial: Destination?
    let onPick: (Destination) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    @ViewState private var roots: [RemoteRoot] = []
    @ViewState private var root: RemoteRoot?
    /// Breadcrumb of folders below the root.
    @ViewState private var trail: [RemoteItem] = []
    @ViewState private var folders: [RemoteItem] = []
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var newFolderName = ""
    @ViewState private var showingNewFolder = false

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { root }, set: { if let r = $0 { open(root: r) } })) {
                Section("Locations") {
                    ForEach(roots) { r in
                        Label(r.name, systemImage: r.isShared ? "person.2" : "internaldrive")
                            .tag(r)
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(width: 220)

            VStack(alignment: .leading, spacing: 0) {
                breadcrumb
                    .padding(.horizontal, Theme.Space.l)
                    .frame(height: 44)
                Divider()
                Group {
                    if loading {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let error {
                        VStack(spacing: Theme.Space.m) {
                            Text(error).foregroundStyle(Theme.negative).multilineTextAlignment(.center)
                            if error == AuthError.noDriveAccess.localizedDescription {
                                Button("Sign in again") {
                                    model.auth.signOut()
                                    model.auth.signIn()
                                    dismiss()
                                }
                                .buttonStyle(.glassProminent).tint(Theme.accent)
                            }
                        }
                        .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if folders.isEmpty {
                        Text("No folders here").foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(folders) { f in
                            Button { trail.append(f); load() } label: {
                                HStack(spacing: Theme.Space.s) {
                                    Image(systemName: "folder").foregroundStyle(.secondary).frame(width: 18)
                                    Text(f.name)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary)
                                }
                                .frame(height: 28)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                        .listStyle(.inset)
                    }
                }
                Divider()
                HStack(spacing: Theme.Space.m) {
                    Button("New folder") { newFolderName = ""; showingNewFolder = true }
                        .buttonStyle(.glass)
                        .disabled(root == nil)
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                    Button("Upload here") { pick() }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(root == nil)
                }
                .padding(Theme.Space.l)
            }
        }
        .frame(width: 760, height: 500)
        .task { await loadRoots() }
        .alert("New folder", isPresented: $showingNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { createFolder() }
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: Theme.Space.xs) {
            if let root {
                Button(root.name) { trail = []; load() }.buttonStyle(.plain)
                    .foregroundStyle(trail.isEmpty ? .primary : .secondary)
                ForEach(Array(trail.enumerated()), id: \.element.id) { i, f in
                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                    Button(f.name) { trail = Array(trail.prefix(i + 1)); load() }
                        .buttonStyle(.plain)
                        .foregroundStyle(i == trail.count - 1 ? .primary : .secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .font(.system(size: 13))
    }

    private func loadRoots() async {
        do {
            roots = try await provider.roots()
            if let initial, let match = roots.first(where: { $0.id == initial.root.id }) {
                root = match
                // Rebuild the trail from the saved destination when possible.
                trail = initial.folder.map { [$0] } ?? []
            } else {
                root = roots.first
            }
            load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func open(root r: RemoteRoot) {
        root = r
        trail = []
        load()
    }

    private func load() {
        guard let root else { return }
        let id = trail.last?.id ?? root.id
        let driveID = root.isShared ? root.id : nil
        loading = true
        error = nil
        Task {
            do {
                let items = try await provider.children(of: id, driveID: driveID)
                folders = items.filter(\.isFolder)
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func createFolder() {
        guard let root, !newFolderName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let parent = trail.last?.id ?? root.id
        Task {
            do {
                let f = try await provider.createFolder(named: newFolderName, in: parent)
                trail.append(f)
                load()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func pick() {
        guard let root else { return }
        let path = [root.name] + trail.map(\.name)
        onPick(Destination(root: root, folder: trail.last, path: path))
        dismiss()
    }
}
