import Foundation

/// Pure initials logic for the avatar fallback: first letter of the first and last word of the name, else of the email's
/// local part ("ada.lovelace@x.com" is "AL"). Emoji and punctuation never count; nothing usable returns "".
enum ProfileInitials {
    static func make(name: String, email: String = "") -> String {
        // A "name" that is really an address (accounts without a display name fall back to the email) reads as an email.
        let fromName = name.contains("@") ? "" : letters(of: name)
        if !fromName.isEmpty { return fromName }
        let email = email.isEmpty ? name : email
        let local = email.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        // A "+tag" suffix is routing, not a name.
        return letters(of: local.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? local)
    }
    private static func letters(of text: String) -> String {
        let words = text.split { !($0.isLetter || $0.isNumber) }.compactMap { word in word.first(where: { $0.isLetter || $0.isNumber }) }
        // "Ada" is "A"; "Ada Lovelace" and "Augusta Ada Lovelace" are both "AL": first and last word.
        guard let first = words.first else { return "" }
        guard words.count > 1, let last = words.last else { return String(first).uppercased() }
        return (String(first) + String(last)).uppercased()
    }
    /// Stable 0..<count bucket for a tint, independent of Swift's per-launch hash seed (FNV-1a).
    static func bucket(for seed: String, count: Int) -> Int {
        var hash: UInt32 = 2166136261
        for byte in seed.lowercased().utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        return Int(hash % UInt32(max(count, 1)))
    }
}
