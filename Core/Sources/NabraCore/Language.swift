import Foundation

public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case ar, en
    public func pick(_ ar: String, _ en: String) -> String { self == .ar ? ar : en }
}

/// Folds Arabic spelling variants so "إرسال", "ارسال" and "الإرسال" match.
public enum TextFold {
    public static func words(_ text: String) -> [String] {
        var out = ""
        for u in text.lowercased().unicodeScalars {
            switch u {
            case "أ", "إ", "آ", "ٱ": out.append("ا")
            case "ى": out.append("ي")
            case "ة": out.append("ه")
            case "\u{0640}", "\u{064B}"..."\u{0652}", "\u{0670}": continue
            default: out.unicodeScalars.append(CharacterSet.alphanumerics.contains(u) ? u : " ")
            }
        }
        return out.split(separator: " ").map { w in
            w.hasPrefix("ال") && w.count > 4 ? String(w.dropFirst(2)) : String(w)
        }
    }

    /// Western digits only, whatever numerals were used.
    public static func digits(_ text: String) -> String {
        text.compactMap { $0.wholeNumberValue }.filter { $0 < 10 }.map(String.init).joined()
    }
}

/// Commands handled on the phone, instantly, without waiting for a model.
public enum VoiceCommand: Equatable, Sendable {
    case stop, yes, no
    case instruction(String)

    private static let stopWords: Set<String> = ["وقف", "اوقف", "توقف", "قف", "ستوب", "stop", "cancel", "بس", "خلص"]
    private static let yesWords: Set<String> = ["نعم", "اي", "ايه", "ايوه", "ايوا", "اه", "اكيد", "موافق", "تمام", "ماشي", "تم", "خلصت", "كمل", "yes", "yeah", "yep", "ok", "okay", "confirm", "done", "sure"]
    private static let noWords: Set<String> = ["لا", "لاء", "لأ", "مو", "ما", "بلاش", "الغي", "no", "nope", "dont", "don", "not"]

    public static func parse(_ text: String) -> VoiceCommand {
        let w = TextFold.words(text)
        // Short utterances only: "stop" is a command, "find a bus stop nearby" is not.
        if (1...2).contains(w.count), stopWords.contains(w[0]) { return .stop }
        if (1...3).contains(w.count) {
            // A "no" anywhere wins, so "اي لا" is never approval.
            if w.contains(where: noWords.contains) { return .no }
            if yesWords.contains(w[0]), w.allSatisfy({ yesWords.contains($0) }) { return .yes }
        }
        return .instruction(text)
    }
}
