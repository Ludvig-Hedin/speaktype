import XCTest
@testable import HumCore

@MainActor
private final class Recorder: KeyPressHandler {
    var field: UUID? = UUID()
    var isUpper = false
    var canSwipe = true
    var canMoveCursor = true
    var text = ""
    var log: [String] = []
    var clicks = 0
    var finished = 0
    weak var presses: KeyPresses?
    var held = false
    var once = false

    func click() { clicks += 1 }
    func type(_ key: String, literal: Bool) {
        text += !literal && isUpper && presses?.layout.page == .letters ? key.uppercased() : key
        if once, !held { isUpper = false; once = false }
    }
    func space() { text += " " }
    func enter() { text += "\n" }
    func delete(word: Bool) {
        if word { log.append("word") }
        if !text.isEmpty { text.removeLast() }
    }
    func shiftDown() { held = true; once = true; isUpper = true; log.append("shift") }
    func shiftUp(used: Bool) { held = false; if used { isUpper = false; once = false }; log.append(used ? "shift used" : "shift up") }
    func show(_ page: KeyLayout.Page) {
        presses?.layout = KeyLayout(page: page, width: 402, rowHeight: 54)
        log.append("\(page)")
    }
    func tap(_ kind: KeyLayout.Kind) { log.append("\(kind)") }
    func swipe(_ points: [CGPoint], first: String, upper: Bool) { log.append("swipe \(first)") }
    func moveCursor(by offset: Int) { log.append("move \(offset)") }
    func update(_ press: KeyPresses.Press) {}
    func finish(_ press: KeyPresses.Press, linger: TimeInterval) { finished += 1 }
}

@MainActor
final class KeyPressTests: XCTestCase {
    private func make() -> (KeyPresses, Recorder) {
        let presses = KeyPresses(layout: KeyLayout(page: .letters, width: 402, rowHeight: 54))
        let recorder = Recorder()
        presses.handler = recorder
        recorder.presses = presses
        return (presses, recorder)
    }

    private func center(_ kind: KeyLayout.Kind, _ presses: KeyPresses) -> CGPoint {
        let frame = presses.layout.keys.first { $0.kind == kind }!.frame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    func testEveryPointBelongsToAKey() {
        for page in [KeyLayout.Page.letters, .numbers, .symbols] {
            for width: CGFloat in [320, 375, 402, 440, 874] {
                for globe in [false, true] {
                    let layout = KeyLayout(page: page, width: width, rowHeight: 54, globe: globe)
                    XCTAssertEqual(layout.size.height, 270)
                    for (index, key) in layout.keys.enumerated() {
                        XCTAssertEqual(layout.index(at: CGPoint(x: key.frame.midX, y: key.frame.midY)), index)
                        XCTAssertGreaterThan(key.frame.width, 20)
                        XCTAssertLessThanOrEqual(key.frame.maxX, width - 2.9)
                    }
                }
            }
        }
        let layout = KeyLayout(page: .letters, width: 402, rowHeight: 54)
        func kind(_ x: CGFloat, _ y: CGFloat) -> KeyLayout.Kind { layout.keys[layout.index(at: CGPoint(x: x, y: y))].kind }
        XCTAssertEqual(kind(0, 80), .character("q"), "the very edge")
        XCTAssertEqual(kind(402, 80), .character("å"))
        XCTAssertEqual(kind(-4, 130), .character("a"))
        XCTAssertEqual(kind(3 + layout.unit * 1.9, 190), .character("z"), "the gap beside z")
        XCTAssertEqual(kind(3 + layout.unit * 1.4, 190), .shift, "the gap beside shift")
        XCTAssertEqual(kind(210, -5), .character("6"))
        XCTAssertEqual(kind(200, 400), .space)
    }

    func testLettersMatchTheAutocorrectMap() {
        let layout = KeyLayout(page: .letters, width: 402, rowHeight: 54)
        for key in layout.keys where key.isLetter {
            guard case .character(let text) = key.kind, let at = AutoCorrect.position[Character(text)] else { return XCTFail() }
            let point = layout.letterPoint(CGPoint(x: key.frame.midX, y: key.frame.midY))
            XCTAssertEqual(point.x, at.x + 0.5, accuracy: 0.01)
            XCTAssertEqual(point.y, at.y + 0.5, accuracy: 0.01)
        }
    }

    /// Two thumbs typing fast: fingers overlap and lift in any order, and drift a little.
    func testFastOverlappingTapsKeepTheirOrder() {
        let (presses, recorder) = make()
        var random = SeededRandom(state: 5)
        let words = "jag tänker att vi ses imorgon klockan åtta hallå mamma "
        var expected = ""
        var time = 0.0
        var down: [(id: Int, point: CGPoint)] = []
        var id = 0
        for _ in 0..<60 {
            for character in words {
                let kind: KeyLayout.Kind = character == " " ? .space : .character(String(character))
                var point = center(kind, presses)
                point.x += CGFloat(random.gaussian()) * 4
                point.y += CGFloat(random.gaussian()) * 5
                id += 1
                time += 0.05
                presses.began(id, at: point, time: time)
                down.append((id, point))
                expected.append(character)
                while down.count > Int.random(in: 0...2, using: &random) {
                    let lift = down.remove(at: Int.random(in: 0..<down.count, using: &random))
                    time += 0.01
                    let drift = CGPoint(x: lift.point.x + CGFloat(random.gaussian()) * 5, y: lift.point.y + CGFloat(random.gaussian()) * 6)
                    presses.ended(lift.id, at: drift, time: time)
                }
            }
        }
        for lift in down { presses.ended(lift.id, at: lift.point, time: time + 0.05) }
        XCTAssertEqual(recorder.text, expected)
        XCTAssertEqual(recorder.log, [])
        XCTAssertTrue(presses.active.isEmpty)
        XCTAssertEqual(recorder.finished, id)
        XCTAssertEqual(recorder.clicks, id)
    }

    func testSameKeyTwiceWithTwoFingers() {
        let (presses, recorder) = make()
        let l = center(.character("l"), presses)
        presses.began(1, at: l, time: 0)
        presses.began(2, at: l, time: 0.04)
        presses.ended(1, at: l, time: 0.06)
        presses.ended(2, at: l, time: 0.09)
        XCTAssertEqual(recorder.text, "ll")
    }

    func testShiftActsOnTouchAndWorksHeld() {
        let (presses, recorder) = make()
        let shift = center(.shift, presses), a = center(.character("a"), presses), b = center(.character("b"), presses)
        // Quick and overlapping: shift lifts after the letter came down.
        presses.began(1, at: shift, time: 0)
        presses.began(2, at: a, time: 0.05)
        presses.ended(1, at: shift, time: 0.07)
        presses.ended(2, at: a, time: 0.1)
        XCTAssertEqual(recorder.text, "A")
        // Held for two letters.
        presses.began(3, at: shift, time: 1)
        for (id, point) in [(4, a), (5, b)] {
            presses.began(id, at: point, time: 1.2)
            presses.ended(id, at: point, time: 1.3)
        }
        presses.ended(3, at: shift, time: 1.5)
        presses.began(6, at: a, time: 2)
        presses.ended(6, at: a, time: 2.1)
        XCTAssertEqual(recorder.text, "AABa")
        // Slid from shift to a letter.
        presses.began(7, at: shift, time: 3)
        presses.moved(7, to: b)
        presses.ended(7, at: b, time: 3.2)
        XCTAssertEqual(recorder.text, "AABaB")
        XCTAssertFalse(recorder.isUpper)
    }

    func testACapitalStaysACapitalWhenShiftLiftsFirst() {
        let (presses, recorder) = make()
        let shift = center(.shift, presses), o = center(.character("o"), presses), k = center(.character("k"), presses)
        presses.began(1, at: shift, time: 0)
        presses.began(2, at: o, time: 0.2)
        presses.ended(2, at: o, time: 0.3)
        presses.began(3, at: k, time: 0.4)
        presses.ended(1, at: shift, time: 0.45)
        presses.ended(3, at: k, time: 0.5)
        XCTAssertEqual(recorder.text, "OK")
        // Shift was on already, at the start of a sentence, and turns off when it lifts.
        presses.began(4, at: o, time: 1)
        recorder.isUpper = true
        presses.ended(4, at: o, time: 1.1)
        recorder.isUpper = true
        presses.began(5, at: k, time: 2)
        recorder.isUpper = false
        presses.ended(5, at: k, time: 2.1)
        XCTAssertEqual(recorder.text, "OKOK")
    }

    func testALetterStopsAHeldDelete() {
        let (presses, recorder) = make()
        recorder.text = "xxxx"
        presses.began(1, at: center(.delete, presses), time: 0)
        XCTAssertNotNil(presses.hold(1))
        let a = center(.character("a"), presses)
        presses.began(2, at: a, time: 0.6)
        XCTAssertNil(presses.hold(1))
        presses.ended(2, at: a, time: 0.7)
        presses.ended(1, at: center(.delete, presses), time: 0.8)
        XCTAssertEqual(recorder.text, "xxa")
        XCTAssertEqual(recorder.finished, 2)
    }

    func testASkidIsATapAlsoWhenTheNextFingerLands() {
        let (presses, recorder) = make()
        let a = center(.character("a"), presses), n = center(.character("n"), presses)
        presses.began(1, at: a, time: 0)
        presses.moved(1, to: CGPoint(x: a.x + presses.layout.unit * 1.2, y: a.y + 3))
        presses.began(2, at: n, time: 0.08)
        presses.ended(1, at: a, time: 0.1)
        presses.ended(2, at: n, time: 0.14)
        XCTAssertEqual(recorder.text, "an")
        XCTAssertEqual(recorder.log, [])
    }

    func testSlideFrom123TypesOneSignAndGoesBack() {
        let (presses, recorder) = make()
        presses.began(1, at: center(.page(.numbers), presses), time: 0)
        XCTAssertEqual(presses.layout.page, .numbers)
        let sign = center(.character("?"), presses)
        presses.moved(1, to: sign)
        presses.ended(1, at: sign, time: 0.4)
        XCTAssertEqual(recorder.text, "?")
        XCTAssertEqual(presses.layout.page, .letters)
        // A plain tap stays on the new page.
        let page = center(.page(.numbers), presses)
        presses.began(2, at: page, time: 1)
        presses.ended(2, at: page, time: 1.1)
        XCTAssertEqual(presses.layout.page, .numbers)
        // Held while the other thumb types a sign, then back.
        let abc = center(.page(.letters), presses)
        presses.began(3, at: abc, time: 2)
        let a = center(.character("a"), presses)
        presses.began(4, at: a, time: 2.1)
        presses.ended(4, at: a, time: 2.2)
        presses.ended(3, at: abc, time: 2.3)
        XCTAssertEqual(recorder.text, "?a")
        XCTAssertEqual(presses.layout.page, .numbers)
    }

    func testSkiddingTapIsNotASwipeButASwipeIs() {
        let (presses, recorder) = make()
        let a = center(.character("a"), presses), s = CGPoint(x: a.x + presses.layout.unit * 1.2, y: a.y + 3)
        presses.began(1, at: a, time: 0)
        presses.moved(1, to: s)
        presses.ended(1, at: s, time: 0.07)
        XCTAssertEqual(recorder.text, "a")
        XCTAssertEqual(recorder.log, [])
        let g = center(.character("g"), presses)
        presses.began(2, at: a, time: 1)
        for step in 1...10 { presses.moved(2, to: CGPoint(x: a.x + (g.x - a.x) * CGFloat(step) / 10, y: a.y)) }
        presses.ended(2, at: g, time: 1.4)
        XCTAssertEqual(recorder.log, ["swipe a"])
        XCTAssertEqual(recorder.text, "a")
    }

    func testSlideToTheRightKeyWhereSwipingIsOff() {
        let (presses, recorder) = make()
        recorder.canSwipe = false
        presses.began(1, at: center(.character("e"), presses), time: 0)
        let r = center(.character("r"), presses)
        presses.moved(1, to: r)
        presses.ended(1, at: r, time: 0.5)
        XCTAssertEqual(recorder.text, "r")
    }

    func testHoldShowsAccentsAndDeleteSpeedsUp() {
        let (presses, recorder) = make()
        let e = center(.character("e"), presses)
        XCTAssertEqual(presses.began(1, at: e, time: 0), 0.35)
        XCTAssertNil(presses.hold(1))
        let options = presses.active[0].options!
        let accent = options.labels.firstIndex(of: "é")!
        let point = CGPoint(x: options.origin + (CGFloat(accent) + 0.5) * options.width, y: e.y - 40)
        presses.moved(1, to: point)
        presses.ended(1, at: point, time: 1)
        XCTAssertEqual(recorder.text, "é")

        recorder.text = String(repeating: "x", count: 60)
        XCTAssertEqual(presses.began(2, at: center(.delete, presses), time: 2), 0.45)
        XCTAssertEqual(recorder.text.count, 59, "deletes at once")
        for _ in 0..<20 { XCTAssertEqual(presses.hold(2), 0.09) }
        XCTAssertEqual(recorder.log, [])
        XCTAssertEqual(presses.hold(2), 0.24)
        XCTAssertEqual(recorder.log, ["word"])
        presses.ended(2, at: .zero, time: 4)
        XCTAssertNil(presses.hold(2), "never keeps deleting after the finger lifts")
    }

    func testHoldingSpaceMovesTheCursorAndTypesNothing() {
        let (presses, recorder) = make()
        let space = center(.space, presses)
        presses.began(1, at: space, time: 0)
        XCTAssertNil(presses.hold(1))
        presses.moved(1, to: CGPoint(x: space.x - 25, y: space.y))
        presses.ended(1, at: CGPoint(x: space.x - 25, y: space.y), time: 1)
        XCTAssertEqual(recorder.log, ["move -2"])
        XCTAssertEqual(recorder.text, "")
        // A quick space that slips off the key still counts.
        presses.began(2, at: space, time: 2)
        presses.ended(2, at: CGPoint(x: space.x + 20, y: space.y - 30), time: 2.08)
        XCTAssertEqual(recorder.text, " ")
    }

    func testReturnThenLetterKeepsItsOrder() {
        let (presses, recorder) = make()
        let enter = center(.enter, presses), h = center(.character("h"), presses)
        presses.began(1, at: enter, time: 0)
        presses.began(2, at: h, time: 0.05)
        presses.ended(2, at: h, time: 0.08)
        presses.ended(1, at: enter, time: 0.1)
        XCTAssertEqual(recorder.text, "\nh")
    }

    func testNothingLandsInAnotherField() {
        let (presses, recorder) = make()
        let a = center(.character("a"), presses)
        presses.began(1, at: a, time: 0)
        recorder.field = UUID()
        presses.ended(1, at: a, time: 0.1)
        presses.began(2, at: a, time: 1)
        presses.cancelled(2)
        presses.began(3, at: a, time: 2)
        presses.cancelAll()
        XCTAssertEqual(recorder.text, "")
        XCTAssertTrue(presses.active.isEmpty)
        XCTAssertEqual(recorder.finished, 3)
    }

    func testEmojiKeyWaitsForTheLift() {
        let (presses, recorder) = make()
        let emoji = center(.emoji, presses)
        presses.began(1, at: emoji, time: 0)
        XCTAssertEqual(recorder.log, [])
        presses.ended(1, at: emoji, time: 0.1)
        XCTAssertEqual(recorder.log, ["emoji"])
        presses.began(2, at: emoji, time: 1)
        presses.ended(2, at: CGPoint(x: emoji.x, y: 20), time: 1.1)
        XCTAssertEqual(recorder.log, ["emoji"])
    }
}
