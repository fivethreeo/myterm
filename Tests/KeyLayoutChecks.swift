import Foundation

@main
enum KeyLayoutChecks {
    static func main() throws {
        var levels = KeyLevel.defaults
        let expected: [KeyAction] = [.start, .colon, .tab, .arrows, .home, .end, .control]
        precondition(Array(levels[0].keys.prefix(7)).map(\.action) == expected)
        precondition(levels[0].keys[0].payload == "\u{01}")

        var state = KeyBarState()
        precondition(state.tap(7, levels: levels)?.action == .escape)
        state.togglePicker()
        precondition(state.choosingLevel)
        precondition(state.tap(6, levels: levels) == nil && state.level == 6 && !state.choosingLevel)
        precondition(state.tap(3, levels: levels)?.action == .arrows)
        state.togglePicker()
        precondition(state.tap(7, levels: levels) == nil && state.choosingLevel)
        state.togglePicker()
        precondition(state.level == 6 && !state.choosingLevel)

        precondition(ArrowDirection.drag(horizontal: 2, vertical: -35) == .up)
        precondition(ArrowDirection.drag(horizontal: 0, vertical: 12) == .down)
        precondition(ArrowDirection.drag(horizontal: -20, vertical: 10) == .left)
        precondition(ArrowDirection.drag(horizontal: 20, vertical: -10) == .right)
        precondition(ArrowDirection.drag(horizontal: 11, vertical: -11) == nil)

        levels[6].name = "Custom"
        levels[6].keys[0] = .init(action: .text, label: "G", text: "git status")
        levels[6].keys.append(.init(action: .escape))
        let restored = KeyLevel.decode(try JSONEncoder().encode(levels))
        precondition(restored == levels)
        precondition(state.tap(0, levels: restored)?.payload == "git status")
        precondition(state.tap(7, levels: restored)?.action == .escape)
        levels[6].keys.removeLast()
        levels[6].keys.removeLast()
        let incomplete = KeyLevel.decode(try JSONEncoder().encode(levels))
        precondition(incomplete == KeyLevel.defaults)
        print("Key layout checks passed.")
    }
}
