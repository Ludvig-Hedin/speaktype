import Foundation

/// The words the keyboard knows without any help: common Swedish and English, most used first.
/// The hand-written lists are chat words; the two files hold about 70 000 more
/// (see Shared/Words/words-license.txt).
enum Lexicon {
    struct Entry {
        /// "sv" or "en", or nil for a spelling both languages use.
        let language: String?
        /// 0 (rare) to 3 (the most common words).
        let frequency: Double
    }

    static func entry(_ word: String) -> Entry? { words[word] }

    /// Words grouped by their first letter, for completing a word while it is typed.
    static let byInitial: [Character: [String]] = {
        var groups: [Character: [String]] = [:]
        for word in words.keys {
            if let first = word.first { groups[first, default: []].append(word) }
        }
        return groups
    }()

    /// Real words the keyboard accepts but never offers, like Apple's.
    static let neverOffered: Set<String> = ["fuck", "fucking", "fucked", "fucker", "fuckers", "motherfucker",
        "motherfuckers", "motherfucking", "shit", "shitty", "bullshit", "bitch", "bitches", "cunt", "cunts", "dick",
        "dicks", "cock", "cocks", "pussy", "asshole", "assholes", "whore", "whores", "sluts", "nigger",
        "niggers", "nigga", "niggas", "faggot", "faggots", "fag", "fags", "retard", "retards", "retarded", "negro", "negroes", "chink", "chinks", "spic", "spics", "tranny", "rape",
        "raped", "kuk", "kuken", "kukar", "fitta", "fittan", "fittor", "hora", "horan", "horor", "horunge", "knulla",
        "knullar", "knullade", "knullat", "bög", "bögar", "bögjävel", "jävel", "jäveln", "jävlar", "jävla", "neger",
        "negrer", "negern", "negrerna", "blatte", "blattar", "blatten", "knull", "knullad", "horar", "skit", "skiten", "våldta", "våldtagen", "våldtog", "svartskalle", "slampa", "slampor"]

    private static func load(_ language: String) -> [Substring] {
        let name = "words-" + language
        var url = Bundle.main.url(forResource: name, withExtension: "txt")
        #if DEBUG
        // Tests on the Mac have no app bundle.
        url = url ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Words/" + name + ".txt")
        #endif
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n")
    }

    static let words: [String: Entry] = {
        var lexicon: [String: Entry] = [:]
        func add(_ words: String, _ language: String) {
            for (index, token) in words.split(whereSeparator: \.isWhitespace).enumerated() {
                let word = String(token)
                let frequency = 3 / (1 + Double(index) / 85)
                if let old = lexicon[word] {
                    lexicon[word] = Entry(language: old.language == language ? language : nil,
                                          frequency: max(frequency, old.frequency))
                } else {
                    lexicon[word] = Entry(language: language, frequency: frequency)
                }
            }
        }
        add("""
            jag det är att och du i en har på vi för som inte med den kan till av ett om så men var mig dig
            hej tack kommer ska bara bra hur vad när nu ja nej vill göra här då de han hon ha vara bli får
            från eller dom också vet min man din detta idag imorgon ses allt mycket skulle tänker hemma ni
            går händer blir snart helt redan behöver låter gärna varför kväll efter finns upp sen tid igen
            verkligen jobb jobbar alla själv under lite känns kul in oss kanske via ut klart absolut samma
            där vägen väg hem hos innan utan jo hoppas fint gång skriva nog fram varje runt dessa tillsammans
            honom henne låt läget visst tag dem mer väl flera någon sina sånt rätt prata träffas ringa skicka
            kolla möte vecka dag dagar glad roligt gott god morgon natt helg helgen morgondagens toppen super
            perfekt jättemycket precis lätt svårt senare alltid aldrig ibland kom gjort gör ta gå säg säga
            ring hjälper hjälp hjälpa hjälpen skickar åka åker älskar saknar puss kram tackar hallå tja
            förlåt grattis lycka kör funkar fungerar fråga frågor svenska engelska stockholm göteborg kaffe
            lunch middag fredag lördag söndag måndag tisdag onsdag torsdag ikväll eftermiddag igår minuter
            klockan förmiddag tidigt sent först andra sista börja börjar slutar sluta hitta hittat stor liten
            nytt ny nya mår bättre bäst okej fin trevlig resten testa bokar boka åkte kunde tänkte verkar
            byta nästa håller sedan måste fortfarande plats varit berättar säker hinner vänta väntar nämligen
            köpa ord skriver skickade testar världen värld halloj tänkt haft oxå jättebra grymt kl timme
            timmar faktiskt älskling mysigt köper bästa litet skönt jobbet inne ute välkommen meddelande
            telefon tangentbord läsa förstås förbättra svara berätta höra hörs komma efteråt början typ
            bilder bild namn första tala grym riktigt varmt antingen tagit tiden just klar tillbaks tillhör
            hälsningar vän er japp drar välkomna mail halva sekunder svensk två tre fyra fem gilla gillar
            alltså menar tycker frågar ringde lägga sett jul jagar bildar barn duktig rolig vädret
            hans hennes deras vår våra minns mitt mina dina ditt självklart väljer välja pengar jobbat noga
            mvh osv obs dvs iaf resp asap btw fyi tbh idk omg
            """, "sv")
        add("""
            the i you to and a is it that for in are of have on can we this was with be do my your at so will
            not me what how all thanks would just know if about like no yes up good now there go as but get
            from see want when day one time then out think here an am really hello thank hey love more some
            into after been who could should need great did today tomorrow home soon going well right nice
            back also work send let please still much us take sure meeting them too come where free make
            looks happy new only long got fine god men via super later anything next something than people
            world things down over other why first again way doing check last best help better tonight most
            everyone wait already getting tell never same always both awesome actually cool hope okay perfect
            amazing ready hi morning night afternoon evening weekend lunch dinner coffee friday monday
            tuesday wednesday thursday saturday sunday week month year yesterday moment looking forward sorry
            welcome birthday congratulations call text coming message working office friends fun family team
            together english swedish sent writing keyboard swipe test maybe minute minutes off few before
            talk around very feel exactly makes sense because use own start place phone thing look find
            thought absolutely works everything any another meet life easy sounds waiting earlier talking
            made say play were by every luck apple beautiful hours days feeling read company project regards
            date follow remember might keep friend he she him her its their our his does they even senders
            until must without during different enough once seems such
            someone bit
            asap btw fyi tbh idk omg
            """, "en")
        let written = lexicon
        lexicon.reserveCapacity(75_000)
        // Each step down the list is rarer; the difference shrinks the way word use does.
        func frequency(_ rank: Int) -> Double { max(0.02, 2.6 * (1 - log(1 + Double(rank)) / log(42_000))) }
        for language in ["sv", "en"] {
            for (rank, token) in load(language).enumerated() {
                let word = String(token)
                if let chat = written[word] {
                    if frequency(rank) > (lexicon[word]?.frequency ?? 0) {
                        lexicon[word] = Entry(language: chat.language, frequency: frequency(rank))
                    }
                } else if let other = lexicon[word] {
                    // In both lists: it belongs to the language that uses it far more.
                    let new = frequency(rank)
                    let owner = new > other.frequency + 0.5 ? language : (other.frequency > new + 0.5 ? other.language : nil)
                    lexicon[word] = Entry(language: owner, frequency: max(new, other.frequency))
                } else {
                    lexicon[word] = Entry(language: language, frequency: frequency(rank))
                }
            }
        }
        return lexicon
    }()
}
