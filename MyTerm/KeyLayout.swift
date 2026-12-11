import Foundation

enum KeyAction: String, Codable, CaseIterable {
    case start = "^A", colon = ":", tab = "Tab", arrows = "✥", home = "Home", end = "End", control = "Ctrl"
    case escape = "Esc", shiftTab = "⇤", pageUp = "PgUp", pageDown = "PgDn"
    case insert = "Ins", delete = "Del", backspace = "⌫", enter = "↵"
    case interrupt = "^C", eof = "^D", suspend = "^Z"
    case slash = "/", dash = "-", pipe = "|", tilde = "~", backtick = "`"
    case f1 = "F1", f2 = "F2", f3 = "F3", f4 = "F4", f5 = "F5", f6 = "F6"
    case f7 = "F7", f8 = "F8", f9 = "F9", f10 = "F10", f11 = "F11", f12 = "F12"
    case text = "Text"

    var title: String {
        switch self {
        case .arrows: "Drag for arrows"
        case .backspace: "Backspace"
        case .enter: "Return"
        case .shiftTab: "Shift-Tab"
        case .start: "Control-A"
        case .interrupt: "Control-C"
        case .eof: "Control-D"
        case .suspend: "Control-Z"
        default: rawValue
        }
    }

    var sequence: String? {
        switch self {
        case .start: "\u{01}"
        case .escape: "\u{1B}"
        case .tab: "\t"
        case .shiftTab: "\u{1B}[Z"
        case .enter: "\r"
        case .backspace: "\u{7F}"
        case .interrupt: "\u{03}"
        case .eof: "\u{04}"
        case .suspend: "\u{1A}"
        case .insert: "\u{1B}[2~"
        case .delete: "\u{1B}[3~"
        case .pageUp: "\u{1B}[5~"
        case .pageDown: "\u{1B}[6~"
        case .f1: "\u{1B}OP"
        case .f2: "\u{1B}OQ"
        case .f3: "\u{1B}OR"
        case .f4: "\u{1B}OS"
        case .f5: "\u{1B}[15~"
        case .f6: "\u{1B}[17~"
        case .f7: "\u{1B}[18~"
        case .f8: "\u{1B}[19~"
        case .f9: "\u{1B}[20~"
        case .f10: "\u{1B}[21~"
        case .f11: "\u{1B}[23~"
        case .f12: "\u{1B}[24~"
        case .colon, .slash, .dash, .pipe, .tilde, .backtick: rawValue
        case .control, .arrows, .home, .end, .text: nil
        }
    }
}

struct KeyBinding: Codable, Equatable {
    var action: KeyAction
    var label = ""
    var text = ""

    var displayLabel: String { label.isEmpty ? action.rawValue : label }
    var payload: String? { action == .text ? text : action.sequence }
}

struct KeyLevel: Codable, Equatable {
    var name: String
    var keys: [KeyBinding]

    static let defaults: [Self] = [
        .level("Shell", [.start, .colon, .tab, .arrows, .home, .end, .control, .escape, .slash, .dash, .pipe]),
        .level("Move", [.pageUp, .pageDown, .insert, .delete, .backspace, .enter, .escape]),
        .level("Ctrl", [.interrupt, .eof, .suspend, .control, .shiftTab, .enter, .escape]),
        .level("F1–7", [.f1, .f2, .f3, .f4, .f5, .f6, .f7]),
        .level("F8–12", [.f8, .f9, .f10, .f11, .f12, .escape, .tab]),
        .level("Symbols", [.slash, .dash, .pipe, .tilde, .backtick, .backspace, .enter]),
        .level("Extra", [.escape, .tab, .control, .arrows, .home, .end, .enter])
    ]

    static func decode(_ data: Data) -> [Self] {
        guard let levels = try? JSONDecoder().decode([Self].self, from: data),
              levels.count == defaults.count, levels.allSatisfy({ $0.keys.count >= 7 })
        else { return defaults }
        return levels
    }

    private static func level(_ name: String, _ actions: [KeyAction]) -> Self {
        .init(name: name, keys: actions.map { KeyBinding(action: $0) })
    }
}

struct KeyBarState {
    private(set) var level = 0
    private(set) var choosingLevel = false

    mutating func togglePicker() {
        choosingLevel.toggle()
    }

    mutating func tap(_ slot: Int, levels: [KeyLevel]) -> KeyBinding? {
        if choosingLevel {
            guard levels.indices.contains(slot) else { return nil }
            level = slot
            choosingLevel = false
            return nil
        }
        let keys = levels[level].keys
        return keys.indices.contains(slot) ? keys[slot] : nil
    }
}

enum ArrowDirection: String, CaseIterable {
    case up, down, left, right

    static func drag(horizontal: Double, vertical: Double) -> Self? {
        guard max(abs(horizontal), abs(vertical)) >= 12 else { return nil }
        if abs(horizontal) > abs(vertical) { return horizontal < 0 ? .left : .right }
        return vertical < 0 ? .up : .down
    }
}
