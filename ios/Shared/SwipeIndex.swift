import Foundation

/// The finger's path, as evenly spaced points so a slow and a fast swipe look the same.
struct SwipeStroke {
    static let samples = 24
    /// A row is taller than a key is wide; distances are measured in key widths.
    static let rowPitch: Float = 1.5

    let xs: [Float]
    let ys: [Float]
    let length: Float

    init?(_ points: [CGPoint]) {
        let path = points.map { (x: Float($0.x), y: Float($0.y) * Self.rowPitch) }
        guard path.count >= 2 else { return nil }
        var xs: [Float] = [], ys: [Float] = []
        length = Self.resample(path, into: &xs, &ys)
        guard length > 0.5 else { return nil }
        self.xs = xs
        self.ys = ys
    }

    /// Fills `xs` and `ys` with `samples` points at equal steps along the path; returns its length.
    @discardableResult
    static func resample(_ path: [(x: Float, y: Float)], into xs: inout [Float], _ ys: inout [Float]) -> Float {
        xs.removeAll(keepingCapacity: true)
        ys.removeAll(keepingCapacity: true)
        var total: Float = 0
        for index in 1..<path.count {
            total += hypotf(path[index].x - path[index - 1].x, path[index].y - path[index - 1].y)
        }
        let step = total / Float(samples - 1)
        xs.append(path[0].x)
        ys.append(path[0].y)
        var walked: Float = 0
        var next = step
        for index in 1..<path.count where step > 0 {
            let a = path[index - 1], b = path[index]
            let part = hypotf(b.x - a.x, b.y - a.y)
            while part > 0, next <= walked + part, xs.count < samples - 1 {
                let t = (next - walked) / part
                xs.append(a.x + (b.x - a.x) * t)
                ys.append(a.y + (b.y - a.y) * t)
                next += step
            }
            walked += part
        }
        while xs.count < samples {
            xs.append(path[path.count - 1].x)
            ys.append(path[path.count - 1].y)
        }
        return total
    }
}

/// Words by the keys their swipe starts and ends on. A stroke is compared with the straight
/// lines between a word's letters, so it never has to touch every key exactly.
struct SwipeIndex {
    private struct Word {
        let text: String
        let offset: Int32
        let count: UInt8
        let length: Float
    }

    static let lexicon: SwipeIndex = {
        var index = SwipeIndex()
        for word in Lexicon.words.keys { index.add(word) }
        return index
    }()

    private static let ids = Dictionary(uniqueKeysWithValues: AutoCorrect.alphabet.enumerated().map { ($1, UInt8($0)) })
    private static let centers: [(x: Float, y: Float)] = AutoCorrect.alphabet.map { key in
        let at = AutoCorrect.position[key]!
        return (Float(at.x) + 0.5, (Float(at.y) + 0.5) * SwipeStroke.rowPitch)
    }
    private static let keyCount = AutoCorrect.alphabet.count
    /// How far from a word's first and last key the finger may land and lift.
    private static let reach: Float = 1.45

    private var keys: [UInt8] = []
    private var words: [Word] = []
    private var buckets: [[Int32]] = Array(repeating: [], count: keyCount * keyCount)

    /// False when the word has characters that are not on the letter keys.
    @discardableResult
    mutating func add(_ word: String) -> Bool {
        let start = keys.count
        var length: Float = 0
        for character in word {
            // "é" is swiped over e.
            guard let id = Self.ids[character] ?? Self.plain(character) else {
                keys.removeLast(keys.count - start)
                return false
            }
            if keys.count > start {
                let last = keys[keys.count - 1]
                if last == id { continue }
                let a = Self.centers[Int(last)], b = Self.centers[Int(id)]
                length += hypotf(a.x - b.x, a.y - b.y)
            }
            keys.append(id)
        }
        let count = keys.count - start
        // A single key can't be swiped, but it is still a word.
        guard count >= 2, count < 64 else { keys.removeLast(count); return count == 1 }
        buckets[Int(keys[start]) * Self.keyCount + Int(keys[keys.count - 1])].append(Int32(words.count))
        words.append(Word(text: word, offset: Int32(start), count: UInt8(count), length: length))
        return true
    }

    private static func plain(_ character: Character) -> UInt8? {
        String(character).folding(options: .diacriticInsensitive, locale: nil).first.flatMap { ids[$0] }
    }

    private static func near(_ x: Float, _ y: Float) -> [Int] {
        centers.indices.filter { hypotf(centers[$0].x - x, centers[$0].y - y) <= reach }
    }

    /// Reports every word whose shape is close to the stroke, with the mean distance in key widths.
    func matches(_ stroke: SwipeStroke, found: (String, Double) -> Void) {
        let last = SwipeStroke.samples - 1
        let starts = Self.near(stroke.xs[0], stroke.ys[0])
        let ends = Self.near(stroke.xs[last], stroke.ys[last])
        var path: [(x: Float, y: Float)] = []
        var xs: [Float] = [], ys: [Float] = []
        for start in starts {
            for end in ends {
                for position in buckets[start * Self.keyCount + end] {
                    let word = words[Int(position)]
                    // Cut corners make a stroke shorter; overshooting makes it a little longer.
                    guard word.length < stroke.length * 1.5 + 1, word.length > stroke.length * 0.62 - 1 else { continue }
                    path.removeAll(keepingCapacity: true)
                    for key in keys[Int(word.offset)..<(Int(word.offset) + Int(word.count))] { path.append(Self.centers[Int(key)]) }
                    SwipeStroke.resample(path, into: &xs, &ys)
                    var sum: Float = 0
                    for index in 0...last { sum += hypotf(xs[index] - stroke.xs[index], ys[index] - stroke.ys[index]) }
                    // Where the finger lands and lifts says the most.
                    sum += hypotf(xs[0] - stroke.xs[0], ys[0] - stroke.ys[0]) * 5
                    sum += hypotf(xs[last] - stroke.xs[last], ys[last] - stroke.ys[last]) * 5
                    let mean = sum / Float(SwipeStroke.samples + 10)
                    let gap = abs(word.length - stroke.length) / max(stroke.length, 1)
                    if mean < 1 { found(word.text, Double(mean + gap * 0.25)) }
                }
            }
        }
    }
}
