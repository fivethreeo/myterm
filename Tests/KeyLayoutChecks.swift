import Foundation

@main
enum KeyLayoutChecks {
    static func main() throws {
        var levels = KeyLevel.defaults
        let expected: [KeyAction] = [.start, .colon, .tab, .arrows, .home, .end, .control, .alt]
        precondition(levels[0].keys.map(\.action) == expected)
        precondition(levels[0].keys.map(\.displayLabel) == ["Ctrl-A", ":", "tab", "✥", "home", "end", "ctrl", "alt"])
        precondition(levels[0].keys[0].keyStrokes[0].encode() == "\u{01}")
        precondition(levels.dropFirst().allSatisfy(\.keys.isEmpty))

        var state = KeyBarState()
        precondition(state.showsSessionControls)
        precondition(state.tap(7, levels: levels)?.action == .alt)
        state.togglePicker()
        precondition(state.choosingLevel && !state.showsSessionControls)
        precondition(state.tap(6, levels: levels) == nil && state.level == 6 && !state.choosingLevel)
        precondition(!state.showsSessionControls)
        precondition(state.tap(3, levels: levels) == nil)
        state.togglePicker()
        precondition(state.tap(7, levels: levels) == nil && state.choosingLevel)
        state.togglePicker()
        precondition(state.level == 6 && !state.choosingLevel)

        precondition(ArrowDirection.drag(horizontal: 2, vertical: -35) == .up)
        precondition(ArrowDirection.drag(horizontal: 0, vertical: 12) == .down)
        precondition(ArrowDirection.drag(horizontal: -20, vertical: 10) == .left)
        precondition(ArrowDirection.drag(horizontal: 20, vertical: -10) == .right)
        precondition(ArrowDirection.drag(horizontal: 11, vertical: -11) == nil)

        var latch = ModifierLatch()
        latch.tap(.control, at: 1)
        latch.tap(.alt, at: 2)
        latch.tap(.alt, at: 2.2)
        precondition(latch.consume() == [.control, .alt])
        precondition(latch.consume() == .alt)
        latch.tap(.alt, at: 3)
        precondition(latch.consume().isEmpty)
        latch.tap(.control, at: 4)
        latch.tap(.control, at: 5)
        precondition(latch.consume().isEmpty)
        latch.tap(.control, at: 6)
        precondition(latch.consume() == .control)
        latch.tap(.control, at: 6.2)
        precondition(latch.consume() == .control && latch.locked.isEmpty)

        let chord = KeyStroke(action: .text, text: "c", modifiers: [.control, .alt])
        precondition(chord.encode() == "\u{1B}\u{03}")
        precondition(KeyStroke(action: .up).encode(applicationCursor: true) == "\u{1B}OA")
        precondition(KeyStroke(action: .up).encode(with: [.control, .shift], applicationCursor: true) == "\u{1B}[1;6A")
        precondition(KeyStroke(action: .f5, modifiers: [.alt]).encode() == "\u{1B}[15;3~")
        precondition(KeyStroke(action: .tab, modifiers: [.shift]).encode() == "\u{1B}[Z")
        precondition(KeyStroke(action: .tab, modifiers: [.control]).encode() == "\u{1B}[27;5;9~")
        precondition(KeyStroke(action: .text, text: "1", modifiers: [.shift]).encode() == "!")
        precondition(KeyStroke(action: .text, text: "2", modifiers: [.shift, .control]).encode() == "\u{00}")

        let recorded = KeyBinding.recorded([chord, .init(action: .down)], label: "Move")
        precondition(recorded.preview == "Ctrl+Alt+c → Down arrow")
        precondition(recorded.displayLabel == "move")
        precondition(recorded.keyStrokes.map { $0.encode() }.joined() == "\u{1B}\u{03}\u{1B}[B")
        precondition(KeyBinding.recorded([.init(text: "a", modifiers: .control)], label: "").action == .start)
        precondition(KeyBinding.recorded([.init(action: .arrows)], label: "").action == .arrows)

        levels[6].name = "Custom"
        levels[6].keys.append(.init(action: .text, label: "G", text: "git status"))
        levels[6].keys.append(.init(action: .combo, label: "Tmux", strokes: [
            .init(action: .text, text: "a", modifiers: .control), .init(action: .text, text: "c")
        ]))
        levels[0].keys.removeAll()
        let restored = KeyLevel.decode(try JSONEncoder().encode(levels))
        precondition(restored == levels)
        precondition(state.tap(0, levels: restored)?.keyStrokes.first?.encode() == "git status")
        precondition(state.tap(1, levels: restored)?.keyStrokes.map { $0.encode() }.joined() == "\u{01}c")
        precondition(restored[0].keys.isEmpty)
        state.togglePicker()
        precondition(state.tap(0, levels: restored) == nil && state.showsSessionControls)
        levels.removeLast()
        let incomplete = KeyLevel.decode(try JSONEncoder().encode(levels))
        precondition(incomplete == KeyLevel.defaults)
        print("Key layout checks passed.")
    }
}
