import XCTest
@testable import NabraCore

final class WakeTests: XCTestCase {
    func testCalling() {
        let w = WakeWord(name: "نبرة")
        let cases: [(String, String)] = [
            ("مرحبا نبرة", ""), ("نبرا", ""), ("يا نبره!", ""), ("يانبرة", ""), ("هلا، نبرة، افتح واتساب", "افتح واتساب"),
            ("نبرة شو الطقس اليوم؟", "شو الطقس اليوم"), ("صباح الخير نبرة", ""),
        ]
        for (text, rest) in cases { XCTAssertEqual(w.match(text), rest, text) }
        for t in ["مرحبا", "نظرة سريعة", "حكيت مع نبرة مبارح", "كانت نبرة صوته عالية", "عبرة", ""] { XCTAssertNil(w.match(t), t) }
    }

    func testAnyName() {
        XCTAssertEqual(WakeWord(name: "Jarvis").match("Hey Jarvis, open Maps"), "open Maps")
        XCTAssertEqual(WakeWord(name: "Jarvis").match("jarvi"), "")
        XCTAssertEqual(WakeWord(name: "أبو العبد").match("مرحبا ابو العبد افتح الكاميرا"), "افتح الكاميرا")
        XCTAssertNil(WakeWord(name: "Sam").match("same thing"))
        for bad in ["", "يا", "مرحبا", "لو"] { XCTAssertFalse(WakeWord(name: bad).isUsable, bad) }
        XCTAssertTrue(WakeWord(name: "ليلى").isUsable)
    }

    func testLearnsHowTheNameIsHeard() {
        var w = WakeWord(name: "Jarvis")
        XCTAssertNil(w.match("جارفس افتح واتساب"))
        XCTAssertTrue(w.learn("مرحبا جارفس"))
        XCTAssertEqual(w.match("يا جارفس افتح واتساب"), "افتح واتساب")
        XCTAssertTrue(w.learn("جارفس"))
        XCTAssertEqual(w.aliases.count, 1)
        XCTAssertFalse(w.learn("مرحبا"))
        XCTAssertFalse(w.learn("هاي جملة طويلة ما إلها علاقة"))
    }

    func testAGreetingInTheNameAndAMisheardName() {
        let w = WakeWord(name: "مرحبا روي")
        XCTAssertEqual(w.shortName, "روي")
        XCTAssertEqual(w.match("روي افتح واتساب"), "افتح واتساب")
        XCTAssertEqual(w.match("مرحبا روي"), "")
        XCTAssertEqual(WakeWord(name: "أبو العبد").shortName, "أبو العبد")
        var g = WakeGate(word: w)
        let now = Date(timeIntervalSince1970: 1000)
        func hear(_ t: String) -> WakeGate.Outcome { g.hear(t, at: now, isAsking: false, isBusy: false) }
        XCTAssertEqual(hear("مرحبا رأ"), .greet)
        for t in ["مرحبا سامر", "يا رب", "مرحبا", "مرحبا رأ كيفك"] { XCTAssertEqual(hear(t), .ignore, t) }
        g.open(until: now + 8)
        XCTAssertEqual(hear("مرحبا"), .greet)
        XCTAssertEqual(hear("افتح يوتيوب"), .command("افتح يوتيوب"))
        XCTAssertEqual(g.hear("مرحبا رأ", at: now, isAsking: false, isBusy: true), .ignore)
    }

    func testGate() {
        var g = WakeGate(word: WakeWord(name: "نبرة"))
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(g.hear("افتح واتساب", at: now, isAsking: false, isBusy: false), .ignore)
        XCTAssertEqual(g.hear("مرحبا نبرة", at: now, isAsking: false, isBusy: false), .greet)
        g.open(until: now + 8)
        XCTAssertEqual(g.hear("افتح واتساب", at: now + 5, isAsking: false, isBusy: false), .command("افتح واتساب"))
        XCTAssertEqual(g.hear("افتح واتساب", at: now + 9, isAsking: false, isBusy: false), .ignore)
        XCTAssertEqual(g.hear("شو بدنا نتغدى", at: now, isAsking: false, isBusy: true), .ignore)
        XCTAssertEqual(g.hear("وقف", at: now + 60, isAsking: false, isBusy: true), .command("وقف"))
        XCTAssertEqual(g.hear("وقف", at: now + 60, isAsking: false, isBusy: false), .ignore)
        XCTAssertEqual(g.hear("نعم", at: now + 60, isAsking: true, isBusy: true), .command("نعم"))
    }
}
