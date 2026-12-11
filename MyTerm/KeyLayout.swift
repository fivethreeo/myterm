import Foundation

enum KeyAction: String, Codable, CaseIterable {
    case start = "^A", colon = ":", tab = "Tab", arrows = "✥", home = "Home", end = "End", control = "Ctrl"
    case alt = "Alt", shift = "Shift", combo = "Combo"
    case up = "↑", down = "↓", left = "←", right = "→"
    case escape = "Esc", shiftTab = "⇤", pageUp = "PgUp", pageDown = "PgDn"
    case insert = "Ins", delete = "Del", backspace = "⌫", enter = "↵"
    case interrupt = "^C", eof = "^D", suspend = "^Z"
    case tmuxPrefix = "tmux", vimPrefix = "vim"
    case slash = "/", dash = "-", pipe = "|", tilde = "~", backtick = "`"
    case f1 = "F1", f2 = "F2", f3 = "F3", f4 = "F4", f5 = "F5", f6 = "F6"
    case f7 = "F7", f8 = "F8", f9 = "F9", f10 = "F10", f11 = "F11", f12 = "F12"
    case text = "Text"

    var title: String {
        switch self {
        case .arrows: "Drag for arrows"
        case .up: "Up arrow"
        case .down: "Down arrow"
        case .left: "Left arrow"
        case .right: "Right arrow"
        case .backspace: "Backspace"
        case .enter: "Return"
        case .shiftTab: "Shift-Tab"
        case .start: "Control-A"
        case .interrupt: "Control-C"
        case .eof: "Control-D"
        case .suspend: "Control-Z"
        case .tmuxPrefix: "tmux prefix"
        case .vimPrefix: "Vim prefix"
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
        case .control, .alt, .shift, .combo, .arrows, .up, .down, .left, .right, .home, .end, .text,
             .tmuxPrefix, .vimPrefix: nil
        }
    }

    var modifier: KeyModifiers? {
        switch self {
        case .control: .control
        case .alt: .alt
        case .shift: .shift
        default: nil
        }
    }
}

struct KeyBinding: Codable, Equatable {
    var action: KeyAction
    var label = ""
    var text = ""
    var strokes: [KeyStroke]? = nil
    var returnToFirstLevel: Bool? = nil

    var displayLabel: String {
        if !label.isEmpty { return label.lowercased() }
        if action == .start { return "Ctrl-A" }
        if action == .combo || action == .text {
            return keyStrokes.first.map { $0.displayName.lowercased() } ?? action.rawValue.lowercased()
        }
        return action.rawValue.lowercased()
    }

    func preview(prefixes: KeyPrefixes? = nil) -> String {
        keyStrokes.map { stroke in
            (prefixes?.resolve(stroke.action) ?? stroke).displayName
        }.joined(separator: " → ")
    }

    var keyStrokes: [KeyStroke] {
        if action == .combo { return strokes ?? [] }
        return [.init(action: action, text: text)]
    }

    static func recorded(_ strokes: [KeyStroke], label: String) -> Self {
        if strokes.count == 1, let stroke = strokes.first, stroke.modifiers.isEmpty {
            return .init(action: stroke.action, label: label, text: stroke.text)
        }
        if strokes == [.init(action: .text, text: "a", modifiers: .control)] {
            return .init(action: .start, label: label)
        }
        return .init(action: .combo, label: label, strokes: strokes)
    }
}

struct KeyModifiers: OptionSet, Codable {
    let rawValue: Int
    static let shift = Self(rawValue: 1)
    static let alt = Self(rawValue: 2)
    static let control = Self(rawValue: 4)
}

struct ModifierLatch {
    private(set) var armed: KeyModifiers = []
    private(set) var locked: KeyModifiers = []
    private var lastTap: (modifier: KeyModifiers, time: TimeInterval)?
    var active: KeyModifiers { armed.union(locked) }

    mutating func tap(_ modifier: KeyModifiers, at time: TimeInterval) {
        if locked.contains(modifier) {
            locked.remove(modifier)
            lastTap = nil
        } else if armed.contains(modifier) {
            let doubleTap = lastTap.map { $0.modifier == modifier && (0...0.35).contains(time - $0.time) } ?? false
            armed.remove(modifier)
            if doubleTap { locked.insert(modifier) }
            lastTap = nil
        } else {
            armed.insert(modifier)
            lastTap = (modifier, time)
        }
    }

    mutating func toggleLock(_ modifier: KeyModifiers) {
        armed.remove(modifier)
        if locked.contains(modifier) { locked.remove(modifier) }
        else { locked.insert(modifier) }
        lastTap = nil
    }

    mutating func consume() -> KeyModifiers {
        let current = active
        armed = []
        lastTap = nil
        return current
    }

    mutating func encodeBatches(_ strokes: [KeyStroke], prefixes: KeyPrefixes,
                                applicationCursor: Bool = false) -> [String] {
        guard strokes.contains(where: { $0.action != .text || !$0.text.isEmpty }) else { return [] }
        var firstKey = true
        var afterTmuxPrefix = false
        var batch = ""
        var batches: [String] = []
        for stroke in strokes {
            let followsTmuxPrefix = afterTmuxPrefix
            afterTmuxPrefix = stroke.action == .tmuxPrefix
            if let prefix = prefixes.resolve(stroke.action) {
                batch += prefix.encode(applicationCursor: applicationCursor)
                continue
            }
            let latched = firstKey ? consume() : locked
            firstKey = false
            let encoded = stroke.encode(with: latched, applicationCursor: applicationCursor)
            if followsTmuxPrefix && encoded.hasPrefix(":") {
                // tmux must install the command prompt before it can accept its text.
                batches.append(batch + ":")
                batch = String(encoded.dropFirst())
            } else {
                batch += encoded
            }
        }
        if !batch.isEmpty { batches.append(batch) }
        return batches
    }
}

struct KeyStroke: Codable, Equatable {
    var action: KeyAction = .text
    var text = ""
    var modifiers: KeyModifiers = []

    var displayName: String {
        let prefix: [(KeyModifiers, String)] = [(.control, "Ctrl"), (.alt, "Alt"), (.shift, "Shift")]
        let key = action == .text ? (text == " " ? "Space" : text) : action.title
        return (prefix.compactMap { modifiers.contains($0.0) ? $0.1 : nil } + [key]).joined(separator: "+")
    }

    private static let shifted = Dictionary(uniqueKeysWithValues:
        zip("`1234567890-=[]\\;',./", "~!@#$%^&*()_+{}|:\"<>?"))

    func encode(with latched: KeyModifiers = [], applicationCursor: Bool = false) -> String {
        let modifiers = self.modifiers.union(latched).intersection([.shift, .alt, .control])
        let esc = "\u{1B}"
        let csi = esc + "["
        let parameter = modifiers.rawValue + 1
        let ending: String?
        switch action {
        case .up: ending = "A"
        case .down: ending = "B"
        case .right: ending = "C"
        case .left: ending = "D"
        case .home: ending = "H"
        case .end: ending = "F"
        default: ending = nil
        }
        if let ending {
            if modifiers.isEmpty { return (applicationCursor ? esc + "O" : csi) + ending }
            return csi + "1;\(parameter)" + ending
        }

        if action == .tab || action == .shiftTab {
            let modifiers = action == .shiftTab ? modifiers.union(.shift) : modifiers
            if modifiers.contains(.control) {
                return csi + "27;\(modifiers.rawValue + 1);9~"
            }
            if modifiers.contains(.shift) {
                return (modifiers.contains(.alt) ? esc : "") + csi + "Z"
            }
        }
        if action == .enter && (modifiers.contains(.shift) || modifiers.contains(.control)) {
            return csi + "27;\(parameter);13~"
        }
        if !modifiers.isEmpty, let sequence = action.sequence {
            if sequence.hasPrefix(csi), sequence.hasSuffix("~") {
                return sequence.dropLast() + ";\(parameter)~"
            }
            if [.f1, .f2, .f3, .f4].contains(action) {
                return csi + "1;\(parameter)" + sequence.suffix(1)
            }
        }

        var result = action == .text ? text : (action.sequence ?? "")
        if modifiers.contains(.control), action == .backspace {
            result = "\u{08}"
        } else if action == .text {
            if modifiers.contains(.shift) {
                result = String(result.map { Self.shifted[$0] ?? $0 }).uppercased()
            }
            if modifiers.contains(.control) {
                result = result.unicodeScalars.map { scalar in
                    switch scalar.value {
                    case 32, 50: return "\u{00}"
                    case 51...55: return String(UnicodeScalar(scalar.value - 24)!)
                    case 56, 63: return "\u{7F}"
                    case 64...95, 97...122: return String(UnicodeScalar(scalar.value & 31)!)
                    default: return String(scalar)
                    }
                }.joined()
            }
        }
        guard !result.isEmpty else { return "" }
        return (modifiers.contains(.alt) ? esc : "") + result
    }
}

struct KeyPrefixes {
    var tmux = PrefixKind.tmux.defaultStroke
    var vim = PrefixKind.vim.defaultStroke

    subscript(kind: PrefixKind) -> KeyStroke {
        get { kind == .tmux ? tmux : vim }
        set {
            if kind == .tmux { tmux = newValue } else { vim = newValue }
        }
    }

    func resolve(_ action: KeyAction) -> KeyStroke? {
        switch action {
        case .tmuxPrefix: tmux
        case .vimPrefix: vim
        default: nil
        }
    }
}

enum PrefixKind: String, CaseIterable, Identifiable {
    case tmux, vim

    var id: Self { self }
    var title: String { self == .tmux ? "tmux prefix" : "Vim prefix" }
    var action: KeyAction { self == .tmux ? .tmuxPrefix : .vimPrefix }
    var defaultStroke: KeyStroke {
        self == .tmux ? KeyStroke(text: "b", modifiers: .control) : KeyStroke(action: .escape)
    }

    func restore(_ stored: String) -> KeyStroke {
        if let stroke = try? JSONDecoder().decode(KeyStroke.self, from: Data(stored.utf8)), Self.isValid(stroke) {
            return stroke
        }
        return (self == .tmux ? Self.parseTmuxNotation(stored) : nil) ?? defaultStroke
    }

    static func isValid(_ stroke: KeyStroke) -> Bool {
        if stroke.action == .text {
            guard stroke.text.count == 1,
                  !stroke.text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        }
        return !stroke.encode().isEmpty
    }

    private static let namedKeys: [String: KeyAction] = [
        "escape": .escape, "esc": .escape, "tab": .tab, "enter": .enter,
        "bspace": .backspace, "backspace": .backspace, "up": .up, "down": .down,
        "left": .left, "right": .right, "home": .home, "end": .end
    ].merging(Dictionary(uniqueKeysWithValues: (1...12).compactMap { number in
        let name = "F\(number)"
        return KeyAction(rawValue: name).map { (name.lowercased(), $0) }
    })) { current, _ in current }

    static func parseTmuxNotation(_ notation: String) -> KeyStroke? {
        var key = notation.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        var modifiers: KeyModifiers = []
        while let modifier: KeyModifiers = key.hasPrefix("C-") ? .control : key.hasPrefix("M-") ? .alt : nil {
            guard !modifiers.contains(modifier) else { return nil }
            modifiers.insert(modifier)
            key = key.dropFirst(2)
        }
        let name = key.lowercased()
        var stroke: KeyStroke
        if let action = namedKeys[name] {
            stroke = .init(action: action)
        } else {
            if name == "space" { key = " " }
            guard key.count == 1, !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                return nil
            }
            stroke = .init(text: String(key))
        }
        if modifiers.contains(.control), stroke.encode(with: .control) == stroke.encode() {
            return nil
        }
        stroke.modifiers = modifiers
        return stroke
    }
}

struct KeyLevel: Codable, Equatable {
    var name: String
    var keys: [KeyBinding]

    private static let legacyDefaults: [Self] = [
        .level("Shell", [.start, .colon, .tab, .arrows, .home, .end, .control, .escape, .slash, .dash, .pipe]),
        .level("Move", [.pageUp, .pageDown, .insert, .delete, .backspace, .enter, .escape]),
        .level("Ctrl", [.interrupt, .eof, .suspend, .control, .shiftTab, .enter, .escape]),
        .level("F1–7", [.f1, .f2, .f3, .f4, .f5, .f6, .f7]),
        .level("F8–12", [.f8, .f9, .f10, .f11, .f12, .escape, .tab]),
        .level("Symbols", [.slash, .dash, .pipe, .tilde, .backtick, .backspace, .enter]),
        .level("Extra", [.escape, .tab, .control, .arrows, .home, .end, .enter])
    ]

    private static let bufferCommands = [
        ("next", ":bnext"), ("prev", ":bprevious"), ("first", ":bfirst"),
        ("last", ":blast"), ("list", ":buffers")
    ]
    private static let previousBuffers = commands("Buffers", prefix: .vimPrefix, bufferCommands)
    private static let buffers = commands("Buffers", prefix: .vimPrefix, bufferCommands + [
        ("new", ":enew"), ("saveall", ":wall")
    ])

    static let defaults: [Self] = [
        .level("Shell", [.start, .colon, .tab, .arrows, .home, .end, .control, .alt]),
        .commands("Windows", prefix: .tmuxPrefix, [
            ("next", ":next"), ("prev", ":previous-window"), ("last", ":last-window"),
            ("list", ":choose-tree -w"), ("new", ":new-window")
        ]),
        buffers
    ] + (4...7).map { .level("\($0)", []) }

    private struct SavedLevels: Codable {
        var levels: [KeyLevel]
        var version: Int?
    }

    static func encode(_ levels: [Self]) throws -> Data {
        try JSONEncoder().encode(SavedLevels(levels: levels, version: 2))
    }

    static func decode(_ data: Data) -> [Self] {
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode(SavedLevels.self, from: data), saved.levels.count == defaults.count {
            return (saved.version ?? 1) < 2 ? saved.levels.map(upgradeBuffers) : saved.levels
        }
        guard let levels = try? decoder.decode([Self].self, from: data),
              levels.count == defaults.count
        else { return defaults }
        return levels.enumerated().map { index, level in
            if level == legacyDefaults[index] { return defaults[index] }
            if (index == 1 || index == 2), level == .level("\(index + 1)", []) { return defaults[index] }
            return upgradeBuffers(level)
        }
    }

    private static func upgradeBuffers(_ level: Self) -> Self {
        level == previousBuffers ? buffers : level
    }

    private static func commands(_ name: String, prefix: KeyAction, _ commands: [(String, String)]) -> Self {
        .init(name: name, keys: commands.map { label, command in
            .recorded([.init(action: prefix), .init(text: command), .init(action: .enter)], label: label)
        })
    }

    private static func level(_ name: String, _ actions: [KeyAction]) -> Self {
        .init(name: name, keys: actions.map { KeyBinding(action: $0) })
    }
}

struct KeyBarState {
    static func shouldScroll(horizontal: Double, vertical: Double) -> Bool {
        abs(horizontal) >= 18 && abs(horizontal) >= 1.5 * abs(vertical)
    }

    private(set) var level = 0

    static func selectableLevels(in levels: [KeyLevel]) -> [Int] {
        levels.indices.filter { !levels[$0].keys.isEmpty }
    }

    func showsSessionControls(in levels: [KeyLevel]) -> Bool {
        level == 0 || level == Self.selectableLevels(in: levels).first
    }

    mutating func updateLevels(_ levels: [KeyLevel]) {
        let selectable = Self.selectableLevels(in: levels)
        if level != 0 && !selectable.contains(level) { level = selectable.first ?? 0 }
    }

    mutating func selectLevel(_ slot: Int, in levels: [KeyLevel]) -> Bool {
        guard levels.indices.contains(slot), !levels[slot].keys.isEmpty else { return false }
        level = slot
        return true
    }

    mutating func returnToFirstLevel(after key: KeyBinding) -> Bool {
        guard key.returnToFirstLevel == true, level != 0 else { return false }
        level = 0
        return true
    }

    func key(at slot: Int, in levels: [KeyLevel]) -> KeyBinding? {
        let keys = levels[level].keys
        return keys.indices.contains(slot) ? keys[slot] : nil
    }
}

enum ArrowDirection: String, CaseIterable {
    case up, down, left, right

    var action: KeyAction {
        switch self {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        }
    }

    static func drag(horizontal: Double, vertical: Double) -> Self? {
        guard max(abs(horizontal), abs(vertical)) >= 12 else { return nil }
        if abs(horizontal) > abs(vertical) { return horizontal < 0 ? .left : .right }
        return vertical < 0 ? .up : .down
    }
}

struct ArrowPad {
    private(set) var direction: ArrowDirection?

    mutating func move(horizontal: Double, vertical: Double) -> ArrowDirection? {
        if direction != nil {
            if max(abs(horizontal), abs(vertical)) <= 6 { direction = nil }
            return nil
        }
        direction = ArrowDirection.drag(horizontal: horizontal, vertical: vertical)
        return direction
    }
}
