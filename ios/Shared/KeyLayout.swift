import CoreGraphics
import Foundation

/// Where every key sits, and which key a finger means. There are no gaps between keys: a touch
/// between two keys, or at the very edge, belongs to the nearest one, like on Apple's keyboard.
struct KeyLayout: Equatable {
    enum Page { case letters, numbers, symbols }
    enum Kind: Hashable {
        case character(String)
        case shift, page(Page), globe, emoji, mic, space, enter, delete
    }
    struct Key: Equatable {
        let kind: Kind
        /// The key's cell; the visible key is a little smaller.
        let frame: CGRect
        /// A letter that can start a swiped word and follows shift.
        let isLetter: Bool
    }

    let page: Page
    let size: CGSize
    let rowHeight: CGFloat
    /// The width of one letter key.
    let unit: CGFloat
    let keys: [Key]
    private let rows: [Range<Int>]
    private let lettersTop: CGFloat
    static let side: CGFloat = 3

    init(page: Page, width: CGFloat, rowHeight: CGFloat, numberRow: Bool = true, globe: Bool = false) {
        self.page = page
        self.rowHeight = rowHeight
        let unit = max(1, (width - Self.side * 2) / 11)
        self.unit = unit
        var keys: [Key] = []
        var rows: [Range<Int>] = []
        func add(_ row: [(Kind, CGFloat)], from left: CGFloat, letters: Bool = false) {
            var x = left
            let first = keys.count
            for (kind, width) in row {
                if case .character = kind {
                    keys.append(Key(kind: kind, frame: CGRect(x: x, y: CGFloat(rows.count) * rowHeight, width: width, height: rowHeight), isLetter: letters))
                } else if width > 0 {
                    keys.append(Key(kind: kind, frame: CGRect(x: x, y: CGFloat(rows.count) * rowHeight, width: width, height: rowHeight), isLetter: false))
                }
                x += width
            }
            rows.append(first..<keys.count)
        }
        if numberRow { add(Self.numberRow.map { (.character($0), unit * 1.1) }, from: Self.side) }
        lettersTop = numberRow ? rowHeight : 0

        let characters = page == .letters ? Self.letters : (page == .numbers ? Self.numbers : Self.symbols)
        let isLetters = page == .letters
        for row in characters.prefix(2) { add(row.map { (.character($0), unit) }, from: Self.side, letters: isLetters) }

        // Shift (or the page switch) on the left, delete on the right.
        let wide = unit * 1.29
        let third = characters[2]
        let width3 = isLetters ? unit : (unit * 11 - wide * 2 - unit * 0.6) / CGFloat(third.count)
        let gap = (unit * 11 - wide * 2 - width3 * CGFloat(third.count)) / 2
        let y = CGFloat(rows.count) * rowHeight
        let first = keys.count
        keys.append(Key(kind: isLetters ? .shift : .page(page == .numbers ? .symbols : .numbers),
                        frame: CGRect(x: Self.side, y: y, width: wide, height: rowHeight), isLetter: false))
        for (index, key) in third.enumerated() {
            keys.append(Key(kind: .character(key), frame: CGRect(x: Self.side + wide + gap + CGFloat(index) * width3, y: y,
                                                                width: width3, height: rowHeight), isLetter: isLetters))
        }
        keys.append(Key(kind: .delete, frame: CGRect(x: Self.side + unit * 11 - wide, y: y, width: wide, height: rowHeight), isLetter: false))
        rows.append(first..<keys.count)

        // The microphone stays beside the smiley on every page, also when iOS wants a globe.
        let pageKey = unit * (globe ? 1.12 : 1.28), small = unit * (globe ? 1.08 : 1.22), enter = unit * (globe ? 1.54 : 1.94)
        let space = unit * 11 - pageKey - (globe ? unit * 1.08 : 0) - small * 2 - unit * 2 - enter
        add([(.page(isLetters ? .numbers : .letters), pageKey), (.globe, globe ? unit * 1.08 : 0), (.emoji, small), (.mic, small),
             (.space, space), (.character("."), unit), (.character("@"), unit), (.enter, enter)], from: Self.side)
        self.keys = keys
        self.rows = rows
        size = CGSize(width: width, height: CGFloat(rows.count) * rowHeight)
    }

    /// The key a finger at `point` means.
    func index(at point: CGPoint) -> Int {
        let row = rows[max(0, min(rows.count - 1, Int(floor(point.y / rowHeight))))]
        func gap(_ index: Int) -> CGFloat {
            let frame = keys[index].frame
            return max(frame.minX - point.x, point.x - frame.maxX, 0)
        }
        return row.min { gap($0) < gap($1) } ?? 0
    }

    /// `point` in key widths and rows from the top left letter, for swiping.
    func letterPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - Self.side) / unit, y: (point.y - lettersTop) / rowHeight)
    }

    func point(ofLetter point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * unit + Self.side, y: point.y * rowHeight + lettersTop)
    }

    // MARK: - What the keys say

    /// The number row stays on every page.
    static let numberRow = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]

    /// Apple's Swedish layout.
    static let letters = AutoCorrect.rows.map { $0.map(String.init) }

    static let numbers = [
        ["-", "/", ":", ";", "(", ")", "kr", "&", "@", "\"", "+"],
        ["€", "$", "£", "%", "*", "=", "#", "_", "<", ">", "~"],
        [".", ",", "?", "!", "'"],
    ]

    static let symbols = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "§"],
        ["_", "\\", "|", "~", "<", ">", "€", "$", "£", "¥", "·"],
        [".", ",", "?", "!", "'"],
    ]
}
