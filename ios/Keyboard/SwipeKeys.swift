import SwiftUI

/// The gesture starts on one letter and continues over all three letter rows.
struct SwipeLetter: View {
    let key: String
    let label: String
    let unit: CGFloat
    @ObservedObject var typing: Typing
    @GestureState private var down = false

    var body: some View {
        KeyFace(pressed: down) { Text(label).font(.system(size: 22.5)).offset(y: -1) }
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { typing.type(key) }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("letters"))
                .updating($down) { _, state, _ in state = true }
                .onChanged { value in
                    typing.trace(start: key, point: value.location, unit: unit)
                }
                .onEnded { value in
                    typing.finishTrace(start: key, point: value.location, unit: unit)
                })
            .onChange(of: down) { _, pressed in
                if !pressed { typing.cancelTrace(start: key) }
            }
    }
}

struct LetterTrace {
    var start: String
    var keys: String
    var points: [CGPoint] = []
    var distance: CGFloat = 0

    @MainActor mutating func add(_ point: CGPoint, unit: CGFloat) {
        guard unit > 0 else { return }
        if let last = points.last {
            distance += hypot(point.x - last.x, point.y - last.y)
        }
        if points.count == 64 { points.removeFirst() }
        points.append(point)
        let row = Int(floor(point.y / KeyboardView.rowHeight))
        let column = Int(floor(point.x / unit)) - (row == 2 ? 2 : 0)
        guard KeyboardView.letters.indices.contains(row), KeyboardView.letters[row].indices.contains(column) else { return }
        let letter = KeyboardView.letters[row][column]
        if keys.count < 64 && !keys.hasSuffix(letter) { keys += letter }
    }
}
