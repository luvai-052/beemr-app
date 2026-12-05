import Foundation

/// File names that upload fine from a Mac but cause trouble later: Dropbox
/// refuses some, and editors on Windows can't open or sync others.
enum FileNames {
    static let badCharacters = CharacterSet(charactersIn: "\\/:*?\"<>|")

    /// Why this name may cause trouble, or nil when it's fine.
    static func problem(_ name: String) -> String? {
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "has a hidden control character" }
        if name.unicodeScalars.contains(where: badCharacters.contains) { return "has a symbol like : ? * \" < > | or \\" }
        if name != name.trimmingCharacters(in: .whitespaces) { return "starts or ends with a space" }
        if name.hasSuffix(".") { return "ends with a dot" }
        if name.utf8.count > 240 { return "is very long" }
        return nil
    }

    /// The same name made safe: symbols become "-", spaces and dots trimmed,
    /// long names shortened, extension kept.
    static func clean(_ name: String) -> String {
        guard problem(name) != nil else { return name }
        var out = String(String.UnicodeScalarView(name.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || badCharacters.contains($0) ? "-" : $0
        }))
        let ext = (out as NSString).pathExtension
        var stem = ext.isEmpty ? out : (out as NSString).deletingPathExtension
        stem = stem.trimmingCharacters(in: .whitespaces)
        while stem.hasSuffix(".") { stem.removeLast() }
        while stem.utf8.count > 200 { stem.removeLast() }
        if stem.isEmpty { stem = "file" }
        out = ext.isEmpty ? stem : stem + "." + ext.trimmingCharacters(in: .whitespaces)
        return out
    }
}
