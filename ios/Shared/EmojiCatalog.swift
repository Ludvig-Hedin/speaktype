import Foundation

/// A keyboard-local index. Each entry is one extended grapheme cluster, including flags,
/// skin tones and joined characters. No network, contacts, keyboard history or locale changes.
enum EmojiCatalog {
    enum Category: String, CaseIterable, Hashable {
        case recent, faces, animals, food, activities, travel, objects, symbols, flags
    }

    private static let recentLimit = 24
    private static let featured = "😂❤️🥹🤣😍😘😊🙏👍🔥🙌🥰😭😅😎😁👏🥳✨🤔👀💯🤩😬😇😴🤷‍♂️🤦‍♂️💪🤝🫶😉💕🎉😮‍💨😢😤🤗🥺😏🤪😋👋😆🤯😳😌😜😐💀😱🥲😑😡😔🫠".map(String.init)

    private struct Entry {
        let symbol: String
        let category: Category
        let keywords: String
    }

    /// Build just the pages for browsing. Defer translation and keyword indexing until search.
    private static let entries: [Entry] = {
        var entries: [Entry] = []
        var seen = Set<String>()
        func add(_ entry: Entry) {
            if seen.insert(entry.symbol).inserted { entries.append(entry) }
        }
        let tones = ["🏻", "🏼", "🏽", "🏾", "🏿"]
        var variants: [Entry] = []
        var category = Category.faces
        for line in groups.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 1 {
                guard let section = Category(rawValue: String(line)) else { preconditionFailure("Unknown emoji section") }
                category = section
                continue
            }
            let keywords = String(parts[1])
            for character in parts[0] {
                let symbol = String(character)
                add(Entry(symbol: symbol, category: category, keywords: keywords))
                // Keep all skin tones in the same section as their unmodified emoji, after the base set.
                if !"👪👯🤼".contains(character), symbol.unicodeScalars.count <= 2,
                   let base = symbol.unicodeScalars.first, base.properties.isEmojiModifierBase,
                   symbol.unicodeScalars.dropFirst().allSatisfy({ $0.value == 0xFE0F }) {
                    for tone in tones {
                        variants.append(Entry(symbol: String(base) + tone, category: category, keywords: keywords))
                    }
                }
            }
        }
        for code in countryCodes.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            let flag = String(String.UnicodeScalarView(code.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }))
            add(Entry(symbol: flag, category: .flags, keywords: code))
        }
        for variant in variants { add(variant) }
        return entries
    }()

    private static let pages: [Category: [String]] = {
        var result: [Category: [String]] = [:]
        for entry in entries { result[entry.category, default: []].append(entry.symbol) }
        return result
    }()

    static func results(category: Category, recent: [String]) -> [String] {
        guard category == .recent else { return pages[category] ?? [] }
        // Fill four rows of seven even on the first visit. Only actual taps are persisted.
        var symbols = bounded(recent)
        var seen = Set(symbols)
        for emoji in featured where seen.insert(emoji).inserted {
            symbols.append(emoji)
            if symbols.count == 28 { break }
        }
        return symbols
    }

    static let all: [String] = {
        let popular = Set(featured)
        return featured + entries.compactMap { popular.contains($0.symbol) ? nil : $0.symbol }
    }()

    private static let available = Set(all)

    /// A keyword points to ranks in the original result order. Match whole groups at once,
    /// including tone variants. Country codes get searchable Swedish and English names here.
    private static let ranks: [String: IndexSet] = {
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element, $0.offset) })
        let swedish = Locale(identifier: "sv")
        let english = Locale(identifier: "en")
        var result: [String: IndexSet] = [:]
        for (keywords, group) in Dictionary(grouping: entries, by: \.keywords) {
            var labels = keywords
            if group.first?.category == .flags && keywords.count == 2 {
                let sv = swedish.localizedString(forRegionCode: keywords) ?? ""
                let en = english.localizedString(forRegionCode: keywords) ?? ""
                labels = "flagga flag " + keywords + " " + sv + " " + en
            }
            let indices = IndexSet(group.compactMap { order[$0.symbol] })
            for word in words(labels) { result[word, default: IndexSet()].formUnion(indices) }
        }
        return result
    }()

    private static let byInitial = Dictionary(grouping: ranks.keys, by: { $0.first })

    private static func matching(_ term: String) -> IndexSet {
        // Prefer exact matches, e.g. "hund" is a dog, not "hundra".
        if let exact = ranks[term] { return exact }
        guard let candidates = byInitial[term.first] else { return [] }
        var result = IndexSet()
        for word in candidates where word.hasPrefix(term) {
            if let hits = ranks[word] { result.formUnion(hits) }
        }
        return result
    }

    /// Recent choices belong to the caller. Ignore unknown or malformed persisted values.
    static func recording(_ emoji: String, in recent: [String]) -> [String] {
        bounded([emoji] + recent)
    }

    static func results(query: String, recent: [String]) -> [String] {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if available.contains(input) { return [input] }
        let terms = words(input)
        let choices = bounded(recent)
        if terms.isEmpty {
            guard !choices.isEmpty else { return all }
            let pinned = Set(choices)
            return choices + all.filter { !pinned.contains($0) }
        }
        // Each term can match a separate keyword, e.g. "tummen upp" or "red heart".
        var matches = matching(terms[0])
        for term in terms.dropFirst() {
            if matches.isEmpty { return [] }
            matches.formIntersection(matching(term))
        }
        let symbols = matches.map { all[$0] }
        guard !choices.isEmpty else { return symbols }
        let pinned = Set(choices)
        let found = Set(symbols)
        return choices.filter(found.contains) + symbols.filter { !pinned.contains($0) }
    }

    private static func bounded(_ symbols: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for symbol in symbols where available.contains(symbol) && seen.insert(symbol).inserted {
            result.append(symbol)
            if result.count == recentLimit { break }
        }
        return result
    }

    private static func words(_ input: String) -> [String] {
        input.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "sv"))
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static let countryCodes = """
    SE NO DK FI IS GB US DE FR ES IT PT CA AU JP KR CN IN UA EU UN
    AC AD AE AF AG AI AL AM AO AQ AR AS AT AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ
    CC CD CF CG CH CI CK CL CM CO CP CR CU CV CW CX CY CZ DG DJ DM DO DZ EA EC EE EG EH ER ET FJ FK FM FO
    GA GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU IC ID IE IL IM IO IQ IR JE JM JO
    KE KG KH KI KM KN KP KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ
    NA NC NE NF NG NI NL NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PW PY QA RE RO RS RU RW
    SA SB SC SD SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TA TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ
    UG UM UY UZ VA VC VE VG VI VN VU WF WS XK YE YT ZA ZM ZW
    """

    // A category heading followed by one row per keyword group. Split emoji by Character.
    private static let groups = """
    faces
    😀😃😄😁😆 glad le ler leende smile smiling grin happy face skratta
    😂🤣😹 skratta skratt gapskratt rolig haha lol laugh laughing tears funny joy glädje tårar
    😅😓 svett svettas nervös sweat nervous relief
    🥹🥲 rörd tårar glad touched happy tears holding back
    😊☺️🙂😇 glad leende le snäll ängel lycklig smile smiling happy angel blush
    🙃🫠 uppochner smälter smält upside down melt melting
    😉 blinka blink flirt wink
    😌 lättad nöjd lugn relief relieved calm
    😍🥰😻 kär kärlek älskar hjärta ögon love loving hearts eyes
    😘😗😙😚💋 puss kyss kärlek kiss love
    😋🤤 gott hungrig mums delicious hungry drool yummy
    😛😝😜🤪 tunga knäpp galen tokig tongue crazy silly wink
    🤨🧐🤓 misstänksam nörd glasögon skeptisk nerd monocle suspicious glasses eyebrow
    😎🥸 cool solglasögon förklädd sunglasses disguise
    🤩🥳 fest fira grattis stjärnor ögon party celebrate birthday stars wow
    😏 flin busig smirk
    😼 flin busig smirk cat katt
    😒😞😔😟😕🫤 besviken ledsen orolig förvirrad sad worried confused disappointed
    🙁☹️😣😖😫😩 ledsen trött missnöjd sad frown tired weary
    🥺😢😭😿 ledsen gråt gråter snälla tårar cry crying tears pleading sad
    😤😠😡🤬😾 arg ilska sur förbannad angry rage mad swearing
    🤯😳😱😨😰 chock rädd wow rodnar skrik shocked mind blown scared scream blush
    🥵🥶 varm kall fryser svettas hot cold freezing
    😶‍🌫️😶🫥 tyst osynlig dimma silent invisible cloud
    😐😑🙄 tråkigt uttråkad trött ögon suck bored boring tired neutral rolling eyes
    😬 pinsamt nervös awkward grimace cringe
    😯😦😧😮😲🫨 förvånad stora ögon överraskad surprise wow shock amazed eyes
    😵😵‍💫🤥 yr svimma lögn dizzy faint lie
    🤗 kram krama hug hugging
    🤔🫡🤫🫢🤭🫣 tänka funderar salut tyst oops fniss gömma think salute quiet shush peek giggle
    🥱😴😪🤐😮‍💨 sömn sova trött gäsp suck tråkigt sleep sleepy tired yawn sigh bored
    🤒🤕🤢🤮🤧😷 sjuk spy kräks äckligt mask förkyld sick ill vomit sneeze mask
    🤑🤠😈👿👹👺🤡 pengar cowboy djävul clown ond money devil evil monster
    💩 bajs skit poop poo shit
    👻💀☠️👽👾🤖🎃 spöke död skalle robot monster alien pumpa ghost dead skull space halloween pumpkin
    😺😸🙀 glad skratt rädd cat smile scared laugh
    symbols
    ❤️♥️ hjärta hjärtan kärlek älskar heart hearts love red röd rött
    🩷 hjärta hjärtan kärlek älskar heart hearts love rosa pink
    🧡 hjärta hjärtan kärlek älskar heart hearts love orange
    💛 hjärta hjärtan kärlek älskar heart hearts love gul gult yellow
    💚 hjärta hjärtan kärlek älskar heart hearts love grön grönt green
    💙 hjärta hjärtan kärlek älskar heart hearts love blå blått blue
    🩵 hjärta hjärtan kärlek älskar heart hearts love ljusblå light blue
    💜 hjärta hjärtan kärlek älskar heart hearts love lila purple
    🤎 hjärta hjärtan kärlek älskar heart hearts love brun brunt brown
    🖤 hjärta hjärtan kärlek älskar heart hearts love svart black
    🩶 hjärta hjärtan kärlek älskar heart hearts love grå grått grey gray
    🤍 hjärta hjärtan kärlek älskar heart hearts love vit vitt white
    💔 krossat hjärta brustet kärlek trasig heart broken love
    ❤️‍🩹 hjärta kärlek plåster heart healing love
    ❤️‍🔥 hjärta kärlek eld heart fire love
    💕💞💓💗💖💘💝💟❣️💌 kärlek hjärta hjärtan älskar brev love hearts letter cupid
    💯 hundra poäng 100 points
    💢💥💫💦💨💬💭🗯️💤🕳️ smäll stjärnor vatten prata sömn boom stars water chat speech dream sleep
    faces
    👋🤚🖐️✋🖖🫱🫲🫳🫴🫷🫸 vinka hej hejdå stopp hand wave hello hi bye stop push
    👌🤌🤏✌️🤞🫰🤟🤘🤙 okej ok perfekt fred seger lycka rock ring hand peace victory fingers crossed luck call
    👈👉👆👇☝️🫵🖕 peka pekar finger upp ner vänster höger du point finger up down left right you middle
    👍 tummen upp tumme ja bra gilla okej hand thumbs up thumbsup like yes good ok +1
    👎 tummen ner tumme nej ogilla hand thumbs down thumbsdown dislike no -1
    ✊👊🤛🤜 näve knytnäve slag fist punch bump
    👏🙌👐🤲 klappa applåd händer hurra bra high five clap applause hands celebrate
    🫶 hjärta händer kärlek hand heart hands love
    🤝 handslag överens deal handshake agreement
    🙏 be tack snälla bön händer high five pray thanks thank you please hands
    ✍️💅🤳💪🦾 skriva naglar selfie stark muskler arm write nails strong muscle flex
    🦵🦿🦶👣🦻👂👃🧠🫀🫁🦷🦴 ben fot öra näsa hjärna tand kropp leg foot ear nose brain tooth bone body
    👀👁️👁️‍🗨️ ögon öga titta ser stora förväntan eyes eye look see waiting
    👅👄🫦 tunga mun läppar tongue mouth lips bite
    👶🧒👦👧 barn bebis pojke flicka baby child boy girl
    🧑👱👨🧔👩🧓👴👵 person man kvinna dam kille tjej gammal woman girl boy old people
    👨‍🦰👩‍🦰🧑‍🦰👨‍🦱👩‍🦱🧑‍🦱👨‍🦳👩‍🦳🧑‍🦳👨‍🦲👩‍🦲🧑‍🦲👱‍♀️👱‍♂️🧔‍♀️🧔‍♂️ hår rödhårig skägg blond skallig hair beard bald redhead
    🙍🙎🙅🙆💁🙋🧏🙇 nej okej fråga hand ledsen buga person no ok raise hand bow question
    🤦🤦‍♀️🤦‍♂️ facepalm suck pinsamt hand panna oj fail
    🤷🤷‍♀️🤷‍♂️ vet inte axlar rycker kanske shrug dunno idk
    🧑‍⚕️👨‍⚕️👩‍⚕️🧑‍🎓👨‍🎓👩‍🎓🧑‍🏫👨‍🏫👩‍🏫🧑‍⚖️👨‍⚖️👩‍⚖️ läkare student lärare domare jobb doctor student teacher judge work
    🧑‍🌾👨‍🌾👩‍🌾🧑‍🍳👨‍🍳👩‍🍳🧑‍🔧👨‍🔧👩‍🔧🧑‍🏭👨‍🏭👩‍🏭 bonde kock mekaniker jobb farmer cook chef mechanic factory work
    🧑‍💼👨‍💼👩‍💼🧑‍🔬👨‍🔬👩‍🔬🧑‍💻👨‍💻👩‍💻🧑‍🎤👨‍🎤👩‍🎤🧑‍🎨👨‍🎨👩‍🎨 jobb kontor forskare dator utvecklare artist work office scientist computer developer singer artist
    🧑‍✈️👨‍✈️👩‍✈️🧑‍🚀👨‍🚀👩‍🚀🧑‍🚒👨‍🚒👩‍🚒👮🕵️💂🥷👷 pilot rymd astronaut brandman polis detektiv vakt ninja byggare police firefighter detective guard builder
    🫅🤴👸👳👲🧕🤵👰🤰🫃🫄🤱👼🎅🤶🧑‍🎄 kung prins prinsessa bröllop gravid bebis tomte jul king prince princess wedding pregnant baby santa christmas
    🦸🦹🧙🧚🧛🧜🧝🧞🧟 hjälte skurk trollkarl älva vampyr zombie hero villain wizard fairy vampire mermaid elf genie
    💆💇🚶🧍🧎🧑‍🦯🧑‍🦼🧑‍🦽🏃💃🕺🕴️👯🧖🧗 gå springa dans dansa festa massage klippa walk run dance party haircut climb
    🧘🛀🛌 yoga bada sova vila bath sleep rest
    🧑‍🤝‍🧑👭👫👬💏💑👩‍❤️‍👩👨‍❤️‍👨👩‍❤️‍👨👩‍❤️‍💋‍👨👨‍❤️‍💋‍👨👩‍❤️‍💋‍👩 par puss kärlek vänner couple kiss love friends
    👪👨‍👩‍👧‍👦👨‍👩‍👧👨‍👩‍👦👩‍👩‍👧‍👦👨‍👨‍👧‍👦👩‍👧👩‍👦👨‍👧👨‍👦🗣️👤👥🫂 familj föräldrar pappa mamma barn kram family parent dad mom child hug people
    animals
    🐶🐕🦮🐕‍🦺🐩🐾 hund valp tass dog puppy paw
    🐱🐈🐈‍⬛ katt kattunge cat kitten
    🐭🐁🐀🐹🐰🐇🐿️🦫🦔🦇 mus råtta hamster kanin ekorre bäver igelkott fladdermus mouse rat bunny rabbit squirrel beaver hedgehog bat
    🐻🐻‍❄️🐨🐼🦥🦦🦨🦘🦡 björn koala panda sengångare utter skunk känguru grävling bear sloth otter kangaroo badger
    🦊🐺🦝🐯🐅🐆🦁 räv varg tiger lejon leopard fox wolf raccoon lion
    🐮🐂🐃🐄🐷🐖🐗🐽🐏🐑🐐🦙 ko tjur gris får get lama cow bull pig sheep goat llama
    🐵🙈🙉🙊🐒🦍🦧 apa gorilla blunda monkey see hear speak no evil
    🐴🐎🦄🦓🦌🦬🐪🐫🐘🦣🦏🦛🦒 häst enhörning zebra elefant giraff ren kamel horse unicorn deer camel elephant mammoth hippo giraffe
    🐔🐓🐣🐤🐥🐦🐧🕊️🦅🦆🦢🦉🦤🪶🦩🦚🦜🪽🐦‍⬛🪿🐦‍🔥 höna kyckling fågel pingvin anka uggla papegoja bird chicken chick penguin duck owl eagle goose phoenix
    🐸🐊🐢🦎🐍🐲🐉🦕🦖 groda krokodil sköldpadda orm drake dinosaurie frog crocodile turtle snake dragon dinosaur
    🐳🐋🐬🦭🐟🐠🐡🦈🐙🐚🪸🪼🦀🦞🦐🦑🦪 val delfin fisk haj bläckfisk krabba räka whale dolphin fish shark octopus shell crab lobster shrimp squid
    🐌🦋🐛🐜🐝🪲🐞🦗🪳🕷️🕸️🦂🦟🪰🪱🦠 insekt snigel fjäril myra bi spindel mygga bug snail butterfly ant bee spider mosquito
    💐🌸💮🪷🏵️🌹🥀🌺🌻🌼🌷🪻 blomma blommor bukett ros tulpan flower bouquet rose sunflower tulip
    🌱🪴🌲🌳🌴🌵🌾🌿☘️🍀🍁🍂🍃🪹🪺🍄🍄‍🟫 växt träd palm kaktus klöver tur löv svamp plant tree cactus leaf clover luck mushroom
    food
    🍇🍈🍉🍊🍋🍋‍🟩🍌🍍🥭🍎🍏🍐🍑🍒🍓🫐🥝🍅🥥 frukt druva melon citron lime banan ananas äpple persika jordgubbe fruit grape lemon banana pineapple apple peach cherry strawberry
    🥑🍆🥔🥕🌽🌶️🫑🥒🥬🥦🧄🧅🥜🫘🌰🫚🫛 grönsak avokado aubergine potatis morot chili gurka lök vegetable avocado eggplant potato carrot pepper cucumber onion
    🍞🥐🥖🫓🥨🥯🥞🧇🧀 bröd frukost pannkaka våffla ost bread croissant breakfast pancake waffle cheese
    🍖🍗🥩🥓 mat kött food meat bacon
    🍔 mat hamburgare burgare burger hamburger food
    🍟 pommes fries mat food
    🌭 korv varmkorv hotdog mat food
    🥪🥙🧆 mat macka sandwich falafel food
    🥚🍳 mat ägg egg food
    🥘🍲🫕🥣🥗 mat sallad soppa food salad soup
    🍿 popcorn film movie
    🧈🧂🥫 smör salt butter can
    🍕 pizza mat food
    🌮🌯 taco burrito mat food
    🍱🍘🍙🍚🍛🍜🍝🍠🍢🍣🍤🍥🥮🍡🥟🥠🥡 mat ris nudlar pasta sushi food rice ramen noodle spaghetti dumpling
    🍦🍧🍨🍩🍪🎂🍰🧁🥧🍫🍬🍭🍮🍯 glass tårta födelsedag kaka choklad godis ice cream donut cookie cake birthday chocolate candy
    ☕ kaffe fika coffee drink
    🫖🍵🧋 te fika tea drink
    🍼🥛🧃🥤🧉🧊🫗💧 mjölk juice vatten dryck milk water ice drink
    🍺🍻 öl skål beer cheers drink
    🍾🍷🍸🍹🥂🥃🍶 vin skål champagne drink cocktail wine cheers
    🥢🍽️🍴🥄🔪🫙🏺 äta kniv bestick mat eat knife fork spoon food
    travel
    🌍🌎🌏🌐🗺️🗾🧭 jord värld karta kompass earth world map compass
    🏔️⛰️🌋🗻🏕️🏖️🏜️🏝️🏞️ berg natur semester strand ö camping mountain nature beach island vacation
    🏟️🏛️🏗️🧱🪨🪵🛖🏘️🏚️🏠🏡🏢🏣🏤🏥🏦🏨🏩🏪🏫🏬🏭🏯🏰💒🗼🗽⛪🕌🛕🕍⛩️🕋 hus hem kontor sjukhus skola hotell kyrka slott house home office hospital school hotel castle church building
    ⛲⛺🌁🌃🏙️🌄🌅🌆🌇🌉♨️🎠🛝🎡🎢💈🎪 stad soluppgång solnedgång tält cirkus city sunrise sunset tent circus
    🚂🚃🚄🚅🚆🚇🚈🚉🚊🚝🚞🚋 tåg tunnelbana spårvagn train subway metro tram
    🚌🚍🚎🚐 buss bus van
    🚑🚒🚓🚔 ambulans polis brandbil ambulance police firetruck
    🚕🚖 taxi
    🚗🚘🚙🛻🚚🚛🚜🏎️ bil lastbil traktor car truck tractor
    🏍️🛵🦽🦼🛺🚲🛴🛹🛼 cykel motorcykel rullstol bike motorcycle ride wheelchair
    🚏🛣️🛤️🛢️⛽🛞🚨🚥🚦🛑🚧⚓🛟⛵🛶🚤🛳️⛴️🛥️🚢 väg stopp båt skepp ankare road traffic stop boat ship anchor
    ✈️🛩️🛫🛬🪂💺🚁🚟🚠🚡🛰️🚀🛸 flyg flygplan resa helikopter raket rymd plane flight travel helicopter rocket space
    objects
    🛎️🧳⌛⏳⌚⏰⏱️⏲️🕰️🕛🕐🕑🕒🕓🕔🕕🕖🕗🕘🕙🕚🕧🕜🕝🕞🕟🕠🕡🕢🕣🕤🕥🕦 tid klocka vänta larm time clock wait alarm
    animals
    🌑🌒🌓🌔🌕🌖🌗🌘🌙🌚🌛🌜🌡️ måne natt moon night
    ☀️🌞 sol sun sunny
    🌝🪐⭐🌟🌠🌌☄️✨ stjärna stjärnor glittra rymd star sparkle space
    ☁️⛅⛈️🌤️🌥️🌦️🌧️🌨️🌩️🌪️🌫️🌬️🌀🌂☂️☔⛱️⚡❄️☃️⛄ väder moln regn snö blixt paraply weather cloud rain snow lightning umbrella
    🌈 regnbåge rainbow pride
    🔥 eld het fire hot flame
    🌊🫧 vatten våg hav bubblor water wave ocean bubbles
    objects
    🎃🎄🎆🎇🧨🎈🎉🎊🎋🎍🎎🎏🎐🎑🧧🎀🎁🎗️ jul nyår fest grattis present firande ballong christmas new year party congratulations gift balloon birthday
    activities
    🎟️🎫🎖️🏆🏅🥇🥈🥉 biljett medalj pris vinnare ticket medal trophy winner
    ⚽⚾🥎🏀🏐🏈🏉🎾🥏🎱🏓🏸🥅🏒🏑🥍🏏🪃 sport boll fotboll basket tennis hockey pingis biljard ball football soccer basketball pool
    🎳 bowling strike
    ⛳🪁🏹🎣🤿🥊🥋🎽🛹🛷⛸️🥌🎿⛷️🏂🏋️🤺🤼🤸🤾🏌️🏇🏊🤽🚣🏄🚴🚵🤹 sport golf fiske boxning skidor simma träna cykel fishing boxing ski swim surf bike gym
    🎯🪀🎮🕹️🎰🎲🧩🧸🪅🪩🪆♠️♥️♦️♣️♟️🃏🀄🎴 lek spela spel tärning kort nalle schack disco game play target dice cards teddy chess
    🎭🖼️🎨🧵🪡🧶🪢 konst teater måla garn art theater paint
    objects
    👓🕶️🥽🥼🦺👔👕👖🧣🧤🧥🧦👗👘🥻🩱🩲🩳👙👚🪭👛👜👝🛍️🎒🩴👞👟🥾🥿👠👡🩰👢🪮👑👒🎩🎓🧢🪖⛑️📿💄💍💎 kläder glasögon väska skor krona hatt ring diamant clothes glasses bag shoes crown hat diamond
    🔇🔈🔉🔊📢📣📯🔔🔕🎼🎵🎶🎙️🎚️🎛️🎤🎧📻🎷🪗🎸🎹🎺🎻🪕🥁🪘🪇🪈 musik ljud mikrofon hörlurar noter gitarr piano trumma music sound microphone headphones guitar drum
    📱📲☎️📞📟📠🔋🪫🔌💻🖥️🖨️⌨️🖱️🖲️💽💾💿📀🧮 telefon dator batteri tangentbord mobil phone computer laptop battery keyboard mouse
    🎥🎞️📽️🎬📺📷📸📹📼🔍🔎🕯️💡🔦🏮🪔 film kamera tv sök ljus idé movie camera video search light idea
    📔📕📖📗📘📙📚📓📒📃📜📄📰🗞️📑🔖🏷️ bok böcker läsa papper nyheter book read paper news
    💰🪙💴💵💶💷💸💳🧾💹 pengar kort dollar euro money cash card
    ✉️📧📨📩📤📥📦📫📪📬📭📮🗳️ post brev mejl paket mail email letter box
    ✏️✒️🖋️🖊️🖌️🖍️📝💼📁📂🗂️📅📆🗒️🗓️📇📈📉📊📋📌📍📎🖇️📏📐✂️🗃️🗄️🗑️ penna skriva datum kalender kontor plats nål sax pencil write date calendar office pin location scissors
    🔒🔓🔏🔐🔑🗝️ lås nyckel lock key
    🔨🪓⛏️⚒️🛠️🗡️⚔️🔫🪃🛡️🪚🔧🪛🔩⚙️🗜️⚖️🦯🔗⛓️‍💥⛓️🪝🧰🧲🪜 verktyg verkstad hammare svärd kedja tools hammer sword chain
    ⚗️🧪🧫🧬🔬🔭📡💉🩸💊🩹🩼🩺🩻 vetenskap medicin sjuk läkare science medicine pill doctor
    🚪🛗🪞🪟🛏️🛋️🪑🚽🪠🚿🛁🪤🪒🧴🧷🧹🧺🧻🪣🧼🪥🧽🧯🛒🚬⚰️🪦⚱️🧿🪬🗿🪧🪪 hus säng toalett dusch tvål shopping house bed toilet shower soap
    symbols
    🏧🚮🚰♿🚹🚺🚻🚼🚾🛂🛃🛄🛅⚠️🚸⛔🚫🚳🚭🚯🚱🚷📵🔞☢️☣️ varning förbjudet stopp warning danger forbidden stop toilet
    ⬆️↗️➡️↘️⬇️↙️⬅️↖️↕️↔️↩️↪️⤴️⤵️🔃🔄🔙🔚🔛🔜🔝 pil upp ner höger vänster arrow up down right left back
    🛐⚛️🕉️✡️☸️☯️✝️☦️☪️☮️🕎🔯🪯♈♉♊♋♌♍♎♏♐♑♒♓⛎ religion fred stjärntecken religion peace zodiac
    🔀🔁🔂▶️⏩⏭️⏯️◀️⏪⏮️🔼⏫🔽⏬⏸️⏹️⏺️⏏️🎦🔅🔆📶🛜📳📴 spela paus framåt play pause next wifi
    ♀️♂️⚧️✖️➕➖➗🟰♾️‼️⁉️❓❔❕❗〰️💱💲⚕️♻️⚜️🔱📛🔰⭕✅☑️✔️❌❎➰➿〽️✳️✴️❇️©️®️™️ fråga utropstecken bock kryss ja nej question exclamation check yes no cross
    #️⃣*️⃣0️⃣1️⃣2️⃣3️⃣4️⃣5️⃣6️⃣7️⃣8️⃣9️⃣🔟🔠🔡🔢🔣🔤 siffror nummer bokstäver symbol number digit letters
    🅰️🆎🅱️🆑🆒🆓ℹ️🆔Ⓜ️🆕🆖🅾️🆗🅿️🆘🆙🆚🈁🈂️🈷️🈶🈯️🉑🉐㊗️㊙️🈺🈵🈴🈲🈸🈹🈳🈚 symbol bokstäver letters japanese
    🔴🟠🟡🟢🔵🟣🟤⚫⚪🟥🟧🟨🟩🟦🟪🟫⬛⬜◼️◻️◾◽▪️▫️🔶🔷🔸🔹🔺🔻💠🔘🔳🔲 cirkel fyrkant färg form circle square color shape
    flags
    🏴󠁧󠁢󠁥󠁮󠁧󠁿 flag flagga England
    🏴󠁧󠁢󠁳󠁣󠁴󠁿 flag flagga Skottland Scotland
    🏴󠁧󠁢󠁷󠁬󠁳󠁿 flag flagga Wales
    🏁🚩🎌🏴🏳️🏳️‍🌈🏳️‍⚧️🏴‍☠️ flagga mål regnbåge pride pirat flag race rainbow pirate
    """
}
