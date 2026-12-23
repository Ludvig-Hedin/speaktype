import XCTest
@testable import speaktype

final class SpelledWordsTests: XCTestCase {
    private func check(_ heard: String, _ expected: String, dictionary: [String] = [],
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(SpelledWords.apply(to: heard, dictionary: dictionary), expected, file: file, line: line)
    }

    func testSpelledWordReplacesTheHeardWord() {
        check("Maybe the name is Patty, P-A-T-I.", "Maybe the name is Pati.")
        check("My friend Patty, P-A-T-I, called me.", "My friend Pati called me.")
        check("Her name is Patty. P-A-T-I. She called.", "Her name is Pati. She called.")
        check("Her name is Patty. P-A-T-I and she called.", "Her name is Pati and she called.")
        check("Is her name Patty? P-A-T-I.", "Is her name Pati?")
        check("Ask Patty (P-A-T-I) about it.", "Ask Pati about it.")
        check("Patty's, P-A-T-I, car is red.", "Pati's car is red.")
        check("Patty, P-A-T-I", "Pati")
        check("a desert, D-E-S-S-E-R-T, please", "a dessert please")
    }

    /// The shapes people really dictate, with the words GPT Transcribe wrote.
    func testRealDictations() {
        check("något som Bevel has, B-E-V-E-L. It has a nice view", "något som Bevel has. It has a nice view")
        check("min tråd angående Biscap, B-I-Z-C-A-P, Biscap, om att lägga till", "min tråd angående Bizcap om att lägga till")
        check("nu heter den HUM, H-U-M. Kan du", "nu heter den HUM. Kan du")
        check("Hitta min humma, H-U-M, och sen", "Hitta min hum och sen")
        check("Lauren Tan, T-A-N, hon som jobbar", "Lauren Tan, hon som jobbar")
        check("typ Revion, R-E-V-I-O-N. De är", "typ Revion. De är")
        check("alltså Gemini Neon, N-E-O-N. Och då", "alltså Gemini Neon. Och då")
        check("som den här Faro, F-E-R-R-O-W, den här demosidan", "som den här Ferrow, den här demosidan")
    }

    func testOtherWaysToWriteTheLetters() {
        for letters in ["P A T I", "P, A, T, I", "P. A. T. I", "P.A.T.I", "P - A - T - I", "p-a-t-i", "P–A–T–I",
                        "p, a, t, i", "p a t i"] {
            check("Say hi to Patty, \(letters) and Anna.", "Say hi to Pati and Anna.")
        }
        check("Say hi to Patty, P A T I I think.", "Say hi to Pati I think.")
        check("The name is Hum H U M I think.", "The name is Hum I think.")
        check("Kolla på faro, f a r o i morgon.", "Kolla på faro i morgon.")
        check("Kolla på Faro, f, a, r, o, i morgon.", "Kolla på Faro, i morgon.")
        check("Ring Patty, p a t t i i morgon.", "Ring Patti i morgon.")
        check("Ring Levi, l e v i.", "Ring Levi.")
        check("Ring Anna, a n n a.", "Ring Anna.")
        check("Call Hanna, h a n n a a bit later.", "Call Hanna a bit later.")
        check("Ring Karin, c, a, r, i, n, a.", "Ring Carina.")
        check("Ring Erik, e r i k a, och Anna.", "Ring Erika och Anna.")
        check("Ring Erik, e r i k a och Anna.", "Ring Erika och Anna.")
        check("Ring Sarah, s, a, r, a, i morgon.", "Ring Sara, i morgon.")
        check("Ring Levi, l e v i och Anna.", "Ring Levi och Anna.")
        // Word for word what Whisper wrote for spoken test audio.
        check("Kan du kolla på den här sajten, faro, f, e, r, r, o, w, och göra något liknande.",
              "Kan du kolla på den här sajten, ferrow, och göra något liknande.")
        check("a dashboard like BizCap, B, I, Z, C, A, P, with fewer colors.", "a dashboard like BizCap with fewer colors.")
        check("Ring Åsa, Å-S-S-A.", "Ring Åssa.")
    }

    func testWordsAboutSpellingDisappearToo() {
        check("Her name is Patty, spelled P-A-T-I, and", "Her name is Pati and")
        check("Her name is Patty. It's spelled P-A-T-I. Call", "Her name is Pati. Call")
        check("Hon heter Patty, det stavas P-A-T-I.", "Hon heter Pati.")
        check("The company is called B-I-Z-C-A-P.", "The company is called Bizcap.")
        check("Det heter F-N-X-T nu.", "Det heter FNXT nu.")
    }

    func testSeveralWordsAndRepeats() {
        check("the app Biz Cap, B-I-Z-C-A-P, is", "the app BizCap is")
        check("use Open AI, O-P-E-N-A-I.", "use OpenAI.")
        check("Anna and E-V-A", "Anna and E-V-A")
        check("Patty, and it's spelled P-A-T-I.", "Pati.")
        check("Ring Lauren Tann, L-A-U-R-E-N T-A-N, idag.", "Ring Lauren Tan, idag.")
        check("It is P-A-T-I, Patty, who called.", "It is Pati, who called.")
        check("I met Patty yesterday. Her name is Patty, P-A-T-I. Patty is nice.",
              "I met Pati yesterday. Her name is Pati. Pati is nice.")
        check("Anna, Patty, P-A-T-I, Johan and Eva", "Anna, Pati, Johan and Eva")
        check("Patty, P-A-T-I, and Kaya, K-I-A.", "Pati and Kia.")
    }

    func testDictionaryDecidesTheCapitals() {
        check("open bizz cap, B-I-Z-C-A-P.", "open BizCap.", dictionary: ["BizCap"])
        check("det heter H-U-M nu", "det heter Hum nu", dictionary: ["Hum"])
    }

    func testOtherLettersStay() {
        for text in [
            "tobias@ev.studio, E-W då", "instead-new.e-v.se", "Choose between options A, B, C and D.",
            "in the U-S-A", "He moved to the U-S-A.", "an A-B test", "run A-B-testing", "the G-P-T-4 model",
            "about A-B-C", "call C-A-R-L", "stavas med C-K", "spelled with P-H", "EG från Fonoa, EG E stavas",
            "Plan A. B. C. D.", "see https://x-y.com/a-b-c", "x-axis and y-axis", "e-mail me", "T-shirt", "J-O and I",
            "no letters here at all", "",
        ] { check(text, text) }
    }

    func testOrdinaryWordsNextToAbbreviationsStay() {
        for text in [
            "The I-O-S is better than Android.", "The I O S is better than Android.", "Does the U-S-A use this?",
            "Vi fixade S-E-O, sen gick vi hem.", "Open the app, A-P-I, and docs.", "Everything is set, S-E-O, ads and so on.",
            "Look at what, W-A-S-M, does.", "Write the code, C-O-R-S, again.", "We use Hubble, H-T-M-L, and more.",
            "My name is J. R. R. Tolkien.", "Punkterna heter A, C, D.", "Sizes are small, S, M, L.", "Sizes are small, s, m, l, xl.",
            "Pick a, b, c, d or e.", "Punkterna är a, b, c, d och e.", "Vitamins A, B, C, D and E.", "Variables x, y, z, w are set.",
            "Vokalerna är a, e, i, o, u, y.", "The vowels are a, e, i, o and u.",
            "Patty, P as in Peter, A, T, I.",
        ] { check(text, text) }
    }

    func testComparedWordsBothStay() {
        check("It's not Catherine, it's K-A-T-H-R-Y-N.", "It's not Catherine, it's Kathryn.")
        check("Det är inte Karin, det är C-A-R-I-N.", "Det är inte Karin, det är Carin.")
        check("Inte Patty, P-A-T-T-Y, utan P-A-T-I.", "Inte Patty utan Pati.")
        check("Is it Patty, P-A-T-T-Y, or P-A-T-I?", "Is it Patty or Pati?")
        check("Patty is spelled P-A-T-I, not P-A-T-T-Y.", "Pati, not Patty.")
        check("Change Catherine to K-A-T-H-R-Y-N.", "Change Catherine to Kathryn.")
        check("Byt Karin till C-A-R-I-N.", "Byt Karin till Carin.")
        check("Vi bytte från Superbase till S-U-P-A-B-A-S-E.", "Vi bytte från Superbase till Supabase.")
        check("We moved from Clerc to C-L-E-R-K last week.", "We moved from Clerc to Clerk last week.")
        check("It wasn't Eric, it was E-R-I-K.", "It wasn't Eric, it was Erik.")
        check("It isn’t Eric, it's E-R-I-K.", "It isn’t Eric, it's Erik.")
        check("People misspell receive as R-E-C-I-E-V-E.", "People misspell receive as R-E-C-I-E-V-E.")
        check("I like cats. C-A-T-S is the name.", "I like cats. Cats is the name.")
        check("I met Patty and P-A-T-I.", "I met Patty and Pati.")
    }

    func testNamesThatAreAlsoWordsStayElsewhere() {
        check("I met Will, W-I-L-L-E. Will you come?", "I met Wille. Will you come?")
        check("I met May, M-A-E. In May we travel.", "I met Mae. In May we travel.")
    }

    func testNothingIsLeftBehind() {
        check("Eric Smith and Erik Jones, that's E-R-I-K.", "Eric Smith and Erik Jones.")
        check("Say hi to “Patty,” P-A-T-I. Then go.", "Say hi to “Pati”. Then go.")
        check("Say hi to \"Patty\", \"P-A-T-I\". Then go.", "Say hi to \"Pati\". Then go.")
        check("That's what Patty is, P-A-T-I, right.", "That's what Pati is, right.")
        check("Ask 'Patty,' P-A-T-I, now.", "Ask 'Pati' now.")
        check("Her name is Patty, spelled as P-A-T-I.", "Her name is Pati.")
        check("Call Jeff, G-E-O-F-F.", "Call Geoff.")
    }

    func testLongTextIsQuick() {
        let text = String(repeating: "Say hi to Patty, P-A-T-I, and A-B-C or X, Y, Z. ", count: 400)
        let started = Date()
        XCTAssertFalse(SpelledWords.apply(to: text).contains("P-A-T-I"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}
