import SwiftUI

/// Step 2: what will upload, and what to do with files already in Drive.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    let session: UploadSession
    @ViewState private var skipDuplicates = true
    @ViewState private var skipConflicts = false
    @ViewState private var showDuplicateList = false
    @ViewState private var pickingTime = false
    @ViewState private var pickedTime = Date().addingTimeInterval(3600)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Ready to upload").font(.system(size: 28, weight: .medium))
                    Text("\(model.source?.lastPathComponent ?? "Folder") to \(session.destination?.displayPath ?? "Drive")")
                        .foregroundStyle(.secondary)
                }

                Card {
                    VStack(alignment: .leading, spacing: Theme.Space.l) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                            Text(Fmt.bytes(session.totalBytes)).font(.figure)
                            Text("in \(session.included.count) files").foregroundStyle(.secondary)
                        }
                        KindBar(segments: segments)
                        if session.skippedLocal > 0 {
                            Text("\(session.skippedLocal) system files left out")
                                .font(.meta).foregroundStyle(.tertiary)
                        }
                    }
                }

                if !session.duplicates.isEmpty { duplicatesCard }
                if !session.conflicts.isEmpty { conflictsCard }

                HStack(spacing: Theme.Space.m) {
                    Button {
                        model.enqueueDraft()
                    } label: {
                        Text(session.included.isEmpty ? "Nothing to upload" : (model.queueIsBusy ? "Add to queue" : "Start upload"))
                            .padding(.horizontal, Theme.Space.s)
                            .frame(height: 32)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.included.isEmpty)

                    Menu {
                        Button("Tonight at \(Self.nextOneAM.formatted(date: .omitted, time: .shortened))") {
                            model.enqueueDraft(at: Self.nextOneAM)
                        }
                        Button("In 1 hour") { model.enqueueDraft(at: Date().addingTimeInterval(3600)) }
                        Divider()
                        Button("Pick a time…") { pickingTime = true }
                    } label: {
                        Label("Start later", systemImage: "clock")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .fixedSize()
                    .disabled(session.included.isEmpty)
                    .help("Queue this upload to start at a set time, for example overnight")
                    .popover(isPresented: $pickingTime, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: Theme.Space.m) {
                            Text("Start this upload at").font(.system(size: 13, weight: .medium))
                            DatePicker("", selection: $pickedTime, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                                .labelsHidden()
                                .datePickerStyle(.field)
                            Text("Keep the Mac plugged in with the lid open. Beemr stops it from going to sleep while it waits.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Spacer()
                                Button("Cancel") { pickingTime = false }
                                Button("Schedule") {
                                    pickingTime = false
                                    model.enqueueDraft(at: pickedTime)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Theme.accent)
                            }
                        }
                        .padding(Theme.Space.l)
                        .frame(width: 280)
                    }

                    Button("Back") { model.startOver() }
                        .buttonStyle(.glass)
                        .controlSize(.large)

                    if model.queueIsBusy {
                        Text("Starts when \(model.runningJob?.title ?? "the current upload") finishes")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    /// The next 1:00 AM from now.
    static var nextOneAM: Date {
        let cal = Calendar.current
        return cal.nextDate(after: Date(), matching: DateComponents(hour: 1, minute: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(3600)
    }

    private var segments: [(FileKind, Int64, Int)] {
        FileKind.allCases.compactMap { kind in
            let items = session.included.filter { $0.file.kind == kind }
            return items.isEmpty ? nil : (kind, items.reduce(0) { $0 + $1.file.size }, items.count)
        }
    }

    private var duplicatesCard: some View {
        let dupes = session.duplicates
        let bytes = dupes.reduce(Int64(0)) { $0 + $1.file.size }
        let confirmed = dupes.filter { if case .duplicate(_, true) = $0.match { true } else { false } }.count
        return Card {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text("\(dupes.count) files are already in \(session.place)")
                            .font(.system(size: 15, weight: .medium))
                        Text("\(Fmt.bytes(bytes)). Same name and size\(confirmed > 0 ? ", and \(confirmed) matched by checksum" : "").")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $skipDuplicates) {
                        Text("Skip them").tag(true)
                        Text("Upload again").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: skipDuplicates) { _, skip in session.setDuplicates(skip: skip) }
                }
                DisclosureGroup(isExpanded: $showDuplicateList) {
                    VStack(spacing: 0) {
                        ForEach(dupes.prefix(200)) { item in
                            HStack(spacing: Theme.Space.s) {
                                Image(systemName: item.file.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                                Text(item.file.relativePath).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if case .duplicate(_, let checksum) = item.match {
                                    ChecksumTag(verified: checksum ? true : nil)
                                }
                                Text(Fmt.bytes(item.file.size)).font(.meta).foregroundStyle(.tertiary)
                                    .frame(width: 72, alignment: .trailing)
                            }
                            .font(.system(size: 13))
                            .frame(height: 28)
                        }
                        if dupes.count > 200 {
                            Text("and \(dupes.count - 200) more").font(.meta).foregroundStyle(.tertiary).frame(height: 28)
                        }
                    }
                    .padding(.top, Theme.Space.s)
                } label: {
                    Text("Show files").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var conflictsCard: some View {
        let items = session.conflicts
        return Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("\(items.count) files share a name with different contents")
                        .font(.system(size: 15, weight: .medium))
                    Text("\(session.place) keeps both copies side by side. Usually these are re-exports or renamed clips.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(items.prefix(3).map(\.file.name).joined(separator: ", ") + (items.count > 3 ? "…" : ""))
                        .font(.meta).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer()
                Picker("", selection: $skipConflicts) {
                    Text("Upload as copies").tag(false)
                    Text("Skip").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: skipConflicts) { _, skip in session.setConflicts(skip: skip) }
            }
        }
    }
}
