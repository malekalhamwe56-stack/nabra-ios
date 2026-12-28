import Foundation

public enum SafetyVerdict: Equatable, Sendable {
    case allow
    case confirm(String)
    /// The person has to do this step with their own hand.
    case handOff(String)
}

/// Runs outside the model and reads the real control, so a page that tricks the model still has to get past this.
public struct SafetyPolicy: Sendable {
    private let language: AppLanguage
    public init(language: AppLanguage) { self.language = language }

    private static let payment: Set<String> = [
        "pay", "payment", "checkout", "purchase", "buy", "transfer", "withdraw", "donate", "wallet",
        "ادفع", "دفع", "شراء", "اشتر", "اشتري", "تحويل", "حول", "سحب", "تبرع",
    ]
    private static let consequential: Set<String> = [
        "send", "post", "publish", "delete", "remove", "submit", "confirm", "accept", "agree", "share", "reply",
        "order", "book", "subscribe", "unsubscribe", "erase", "reset", "install", "logout", "block", "call", "tweet", "allow", "turn", "forget", "signout", "sign", "uninstall", "airdrop", "unlock",
        "ارسال", "ارسل", "نشر", "انشر", "حذف", "احذف", "ازاله", "تاكيد", "اكد", "قبول", "موافق", "اوافق", "مشاركه",
        "شارك", "رد", "طلب", "اطلب", "حجز", "احجز", "اشتراك", "اشترك", "مسح", "تثبيت", "حظر", "اتصال", "اتصل", "سماح", "اسمح", "خروج", "ايقاف", "نسيان", "ازل",
    ]

    public func review(_ action: AgentAction, goal: String) -> SafetyVerdict {
        let l = language
        switch action {
        case .tap(let e):
            let words = Set(TextFold.words(e.label))
            let name = String(e.label.prefix(60))
            if !words.isDisjoint(with: Self.payment) {
                return .handOff(l.pick("هي خطوة دفع أو تحويل: \(name). اضغطها إنت بإيدك.", "This is a payment step: \(name). Please press it yourself."))
            }
            if e.role == .submit || e.label.isEmpty || !words.isDisjoint(with: Self.consequential) {
                return .confirm(l.pick("بدي أضغط على «\(name.isEmpty ? "زر بدون اسم" : name)». بكمل؟",
                                       "I'm about to press “\(name.isEmpty ? "an unnamed button" : name)”. Go ahead?"))
            }
            return .allow
        case .type(let e, let text, let submit):
            if e.isSecure { return .handOff(l.pick("هاد حقل سرّي. اكتبه إنت بإيدك.", "This is a private field. Please fill it in yourself.")) }
            if Self.looksLikeCard(text) { return .handOff(l.pick("ما بكتب أرقام بطاقات. اكتبها إنت بإيدك.", "I don't type card numbers. Please enter it yourself.")) }
            // Searching is harmless. Submitting any other form is not.
            guard submit, e.role != .search else { return .allow }
            return .confirm(l.pick("بدي أرسل «\(text.prefix(80))». بكمل؟", "I'm about to submit “\(text.prefix(80))”. Go ahead?"))
        case .open(let url):
            // An address with extra data can leak what the agent knows. Fine only if the user gave it.
            let plain = (url.query ?? "").isEmpty && (url.fragment ?? "").isEmpty && url.path.count < 80 && url.user == nil
            if plain || goal.contains(url.absoluteString) { return .allow }
            return .confirm(l.pick("بدي أفتح رابط فيه بيانات إضافية على \(url.host ?? ""). بكمل؟",
                                   "I'm about to open a link with extra data on \(url.host ?? ""). Go ahead?"))
        default:
            return .allow
        }
    }

    /// 13 to 19 digits that pass the Luhn check, in Western or Arabic numerals.
    static func looksLikeCard(_ text: String) -> Bool {
        guard text.allSatisfy({ $0.isWholeNumber || $0 == " " || $0 == "-" }) else { return false }
        let d = text.compactMap(\.wholeNumberValue)
        guard (13...19).contains(d.count) else { return false }
        let sum = d.reversed().enumerated().reduce(0) { acc, p in
            guard p.offset % 2 == 1 else { return acc + p.element }
            let n = p.element * 2
            return acc + (n > 9 ? n - 9 : n)
        }
        return sum % 10 == 0
    }
}
