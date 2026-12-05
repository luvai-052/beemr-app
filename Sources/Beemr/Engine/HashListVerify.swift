import AppKit
import Foundation
import Observation

/// Re-checks a copy against its Media Hash Lists (.mhl), any time later and
/// without the card: every listed file is read from the drive and its MD5
/// compared. Reads only; never changes a file.
@MainActor @Observable
final class HashListVerify {
    enum Phase: Equatable { case idle, running, done, failed(String) }

    struct Problem: Identifiable {
        let path: String
        let why: String
        var id: String { path }
    }

    private(set) var phase: Phase = .idle
    private(set) var folder: URL?
    private(set) var total = 0
    private(set) var checked = 0
    private(set) var problems: [Problem] = []
    private(set) var bytesDone: Int64 = 0
    private(set) var bytesTotal: Int64 = 0
    private(set) var logURL: URL?
    private var task: Task<Void, Never>?

    var isRunning: Bool { phase == .running }
    var ok: Int { checked - problems.count }

    struct Item: Sendable { let url: URL; let rel: String; let size: Int64; let md5: String }

    /// One file to check: how big it is (for progress) and how to check it.
    struct Check: Sendable {
        let rel: String
        let bytes: Int64
        let okLine: String
        let run: @Sendable (ByteCounter) -> String?
    }

    /// Checks the copy against its saved hash lists (.mhl). No card needed.
    func start(_ folder: URL) {
        guard !isRunning else { return }
        prepare(folder)
        let log = CopyLog(cardName: "Verify " + folder.lastPathComponent)
        logURL = log.url
        task = Task {
            let items = await Task.detached { Self.load(folder) }.value
            guard !items.isEmpty else {
                phase = .failed("No Beemr hash list (.mhl) in this folder. Pick the folder a card was copied into.")
                log.write("VERIFY: no .mhl files found in \(folder.path)")
                return
            }
            log.write("VERIFY START (against the saved hash lists): \(folder.path)")
            await run(items.map { item in
                Check(rel: item.rel, bytes: item.size, okLine: "OK  md5 \(item.md5)  \(item.rel)") { counter in
                    let fm = FileManager.default
                    guard let a = try? fm.attributesOfItem(atPath: item.url.path) else { return "Missing" }
                    if let size = (a[.size] as? NSNumber)?.int64Value, size != item.size { return "Size changed" }
                    guard let h = OffloadSession.hash(item.url, onBytes: { counter.add($0) }) else { return "Couldn't read" }
                    return h == item.md5 ? nil : "Checksum doesn't match"
                }
            }, log: log)
        }
    }

    /// Checks the copy against the card itself: each card file and each copy
    /// of it in the folder are read and compared with each other and with the
    /// checksum saved when it was copied. Reads only, on both sides.
    func startAgainstCard(_ folder: URL, card: CardHistory.CardCopies, at root: URL) {
        guard !isRunning else { return }
        prepare(folder)
        let log = CopyLog(cardName: "Verify " + folder.lastPathComponent + " against " + card.cardName)
        logURL = log.url
        log.write("VERIFY START (against the card \(card.cardName) at \(root.path)): \(folder.path)")
        let checks = card.files.map { f in
            Check(rel: f.shown.first ?? f.rel,
                  bytes: f.size * Int64(1 + f.copies.count),
                  okLine: "OK  md5 \(f.md5)  \(f.rel) = \(f.shown.joined(separator: ", "))") { counter in
                let fm = FileManager.default
                let cardFile = root.appendingPathComponent(f.rel)
                guard fm.fileExists(atPath: cardFile.path) else { return "Not on the card any more" }
                for c in f.copies where !fm.fileExists(atPath: c) { return "Copy missing" }
                let urls = [cardFile] + f.copies.map { URL(fileURLWithPath: $0) }
                var hashes = [String?](repeating: nil, count: urls.count)
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: urls.count) { i in
                    let h = OffloadSession.hash(urls[i], onBytes: { counter.add($0) })
                    lock.lock(); hashes[i] = h; lock.unlock()
                }
                guard let onCard = hashes[0] else { return "Couldn't read the card file" }
                if hashes.dropFirst().contains(where: { $0 == nil }) { return "Couldn't read the copy" }
                if hashes.dropFirst().contains(where: { $0 != onCard }) { return "Copy doesn't match the card" }
                if onCard != f.md5.lowercased() { return "Card file changed since it was copied" }
                return nil
            }
        }
        task = Task { await run(checks, log: log) }
    }

    private func prepare(_ folder: URL) {
        self.folder = folder
        problems = []; checked = 0; total = 0; bytesDone = 0; bytesTotal = 0
        phase = .running
    }

    private func run(_ items: [Check], log: CopyLog) async {
        total = items.count
        bytesTotal = items.reduce(0) { $0 + $1.bytes }
        log.write("VERIFY: \(items.count) files, \(Fmt.bytes(bytesTotal)) to read. Nothing is copied or changed.")
        let counter = ByteCounter()
        let ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                self?.bytesDone = counter.value
            }
        }
        for item in items {
            if Task.isCancelled { break }
            let job = Task.detached(priority: .userInitiated) { item.run(counter) }
            let why = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            if Task.isCancelled { break }
            checked += 1
            if let why {
                problems.append(Problem(path: item.rel, why: why))
                log.write("PROBLEM (\(why))  \(item.rel)")
            } else {
                log.write(item.okLine)
            }
        }
        ticker.cancel()
        bytesDone = counter.value
        let stopped = Task.isCancelled
        log.write(stopped ? "VERIFY STOPPED after \(checked) of \(total)"
                          : problems.isEmpty ? "VERIFY RESULT: ALL \(total) FILES MATCH" : "VERIFY RESULT: \(problems.count) OF \(total) FILES HAVE PROBLEMS")
        phase = stopped ? .idle : .done
        NSSound(named: problems.isEmpty ? "Glass" : "Basso")?.play()
    }

    /// Back to nothing chosen, for a new folder.
    func reset() {
        guard !isRunning else { return }
        phase = .idle; folder = nil; problems = []; checked = 0; total = 0; logURL = nil
    }

    func stop() { task?.cancel() }

    func openLog() { if let logURL { NSWorkspace.shared.open(logURL) } }

    /// Every file in every .mhl under the folder. A later list wins for the same file.
    nonisolated static func load(_ folder: URL) -> [Item] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        var lists: [(Date, URL)] = []
        for case let u as URL in walker where u.pathExtension.lowercased() == "mhl" {
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            lists.append((d, u))
        }
        var byPath: [String: Item] = [:]
        for (_, list) in lists.sorted(by: { $0.0 < $1.0 }) {
            let base = list.deletingLastPathComponent()
            for e in MHLParser.parse(list) {
                let url = base.appendingPathComponent(e.file)
                let rel = url.standardizedFileURL.path.replacingOccurrences(of: folder.standardizedFileURL.path + "/", with: "")
                byPath[url.standardizedFileURL.path] = Item(url: url, rel: rel, size: e.size, md5: e.md5.lowercased())
            }
        }
        return byPath.values.sorted { $0.rel.localizedStandardCompare($1.rel) == .orderedAscending }
    }
}

/// Reads the <hash> entries with an MD5 from an MHL 1.x file.
final class MHLParser: NSObject, XMLParserDelegate {
    struct Entry { var file = ""; var size: Int64 = 0; var md5 = ""; var modified = ""; var hashDate = "" }
    private var entries: [Entry] = []
    private var current: Entry?
    private var text = ""

    static func parse(_ url: URL) -> [Entry] {
        guard let p = XMLParser(contentsOf: url) else { return [] }
        let d = MHLParser()
        p.delegate = d
        p.parse()
        return d.entries.filter { !$0.file.isEmpty && !$0.md5.isEmpty }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "hash" { current = Entry() }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "file": current?.file = v
        case "size": current?.size = Int64(v) ?? 0
        case "md5": current?.md5 = v
        case "lastmodificationdate": current?.modified = v
        case "hashdate": current?.hashDate = v
        case "hash": if let c = current { entries.append(c) }; current = nil
        default: break
        }
        text = ""
    }
}
