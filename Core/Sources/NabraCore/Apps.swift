import Foundation

public struct InstalledApp: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// Finds an app by the way people say its name, in Arabic or English.
public struct AppCatalog: Sendable {
    private let apps: [InstalledApp]
    public init(_ apps: [InstalledApp]) { self.apps = apps }

    public func find(_ spoken: String) -> InstalledApp? {
        let said = TextFold.words(spoken).filter { !["تطبيق", "برنامج", "app", "the"].contains($0) }.joined(separator: " ")
        guard !said.isEmpty else { return nil }
        if let id = Self.known[said] { return apps.first { $0.id == id } ?? InstalledApp(id: id, name: spoken) }
        func folded(_ a: InstalledApp) -> String { TextFold.words(a.name).joined(separator: " ") }
        if let exact = apps.first(where: { folded($0) == said || $0.id == spoken }) { return exact }
        let close = apps.filter { folded($0).hasPrefix(said + " ") }
        return close.count == 1 ? close[0] : nil
    }

    /// Keys are folded: no hamza, no "ال", ة as ه.
    private static let known: [String: String] = {
        let names: [(String, [String])] = [
            ("com.apple.Preferences", ["اعدادات", "ضبط", "settings"]), ("com.apple.MobileSMS", ["رسائل", "مسجات", "messages"]),
            ("com.apple.mobilephone", ["هاتف", "تلفون", "phone"]), ("com.apple.camera", ["كاميرا", "camera"]),
            ("com.apple.mobileslideshow", ["صور", "photos"]), ("com.apple.mobilesafari", ["سفاري", "safari", "متصفح"]),
            ("com.apple.mobilemail", ["بريد", "ايميل", "mail"]), ("com.apple.mobilenotes", ["ملاحظات", "notes"]),
            ("com.apple.Maps", ["خرائط", "maps", "apple maps"]), ("com.apple.mobiletimer", ["ساعه", "منبه", "clock"]),
            ("com.apple.mobilecal", ["تقويم", "رزنامه", "calendar"]), ("com.apple.reminders", ["تذكيرات", "reminders"]),
            ("com.apple.calculator", ["حاسبه", "اله حاسبه", "calculator"]), ("com.apple.AppStore", ["اب ستور", "متجر", "app store"]),
            ("com.apple.Music", ["موسيقي", "music"]), ("com.apple.MobileAddressBook", ["جهات اتصال", "contacts"]),
            ("com.apple.DocumentsApp", ["ملفات", "files"]), ("com.apple.weather", ["طقس", "weather"]),
            ("net.whatsapp.WhatsApp", ["واتساب", "واتس اب", "واتس", "whatsapp"]), ("com.google.ios.youtube", ["يوتيوب", "youtube"]),
            ("com.burbn.instagram", ["انستغرام", "انستا", "انستقرام", "instagram"]), ("com.facebook.Facebook", ["فيسبوك", "فيس بوك", "facebook"]),
            ("com.facebook.Messenger", ["ماسنجر", "messenger"]), ("com.zhiliaoapp.musically", ["تيك توك", "تيكتوك", "tiktok"]),
            ("ph.telegra.Telegraph", ["تلغرام", "تيليجرام", "تلجرام", "telegram"]), ("com.toyopagroup.picaboo", ["سناب", "سناب شات", "snapchat"]),
            ("com.atebits.Tweetie2", ["تويتر", "اكس", "x", "twitter"]), ("com.google.Maps", ["خرائط غوغل", "جوجل ماب", "غوغل ماب", "google maps"]),
            ("com.google.Gmail", ["جيميل", "gmail"]), ("com.spotify.client", ["سبوتيفاي", "spotify"]), ("com.netflix.Netflix", ["نتفلكس", "netflix"]),
        ]
        return Dictionary(names.flatMap { id, all in all.map { ($0, id) } }, uniquingKeysWith: { a, _ in a })
    }()
}

/// Whole-phone requests simple enough to need no model: they take a moment instead of seconds.
public enum QuickCommand: Equatable, Sendable {
    case open(String), home, back, scroll(down: Bool)

    public static func parse(_ text: String) -> QuickCommand? {
        let w = TextFold.words(text)
        switch w.joined(separator: " ") {
        case "شاشه رئيسيه", "روح عشاشه رئيسيه", "روح للشاشه رئيسيه", "هوم", "home", "go home", "home screen": return .home
        case "ارجع", "رجوع", "ارجع لورا", "back", "go back": return .back
        case "انزل", "انزل لتحت", "نزل", "نزل لتحت", "scroll down", "down": return .scroll(down: true)
        case "اطلع", "اطلع لفوق", "طلع لفوق", "scroll up", "up": return .scroll(down: false)
        default: break
        }
        // Longer sentences usually ask for more than opening.
        guard (2...4).contains(w.count), ["افتح", "افتحلي", "فتح", "شغل", "شغللي", "open", "launch"].contains(w[0]),
              !w.dropFirst().contains(where: { $0 == "و" || $0 == "and" || ($0.hasPrefix("و") && ["ابعت", "اكتب", "ابحث", "شوف", "دور", "ارسل"].contains(String($0.dropFirst()))) })
        else { return nil }
        return .open(w.dropFirst().joined(separator: " "))
    }
}
