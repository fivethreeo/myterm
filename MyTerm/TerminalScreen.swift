import SwiftTerm
import SwiftUI
import UIKit

struct ConnectionAttempt: Identifiable {
    let id = UUID()
    let endpoint: Endpoint
    let credential: Credential
    let fingerprint: String?
}

struct TerminalScreen: UIViewControllerRepresentable {
    let attempt: ConnectionAttempt
    let levels: [KeyLevel]
    let editKeys: () -> Void
    let finished: (Error?) -> Void

    func makeUIViewController(context: Context) -> TerminalController {
        TerminalController(attempt: attempt, levels: levels, editKeys: editKeys, finished: finished)
    }

    func updateUIViewController(_ controller: TerminalController, context: Context) {
        controller.levels = levels
    }

    static func dismantleUIViewController(_ controller: TerminalController, coordinator: ()) {
        controller.stop()
    }
}

private final class KeyScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

private final class AccessoryTerminalView: TerminalView {
    var handleModifiedInput: ((String) -> Bool)?

    override func insertText(_ text: String) {
        if handleModifiedInput?(text) != true { super.insertText(text) }
    }

    override func deleteBackward() {
        if handleModifiedInput?("\u{7F}") != true { super.deleteBackward() }
    }
}

@MainActor
final class TerminalController: UIViewController, TerminalViewDelegate {
    var levels: [KeyLevel] {
        didSet { if oldValue != levels { refreshBar() } }
    }

    private let attempt: ConnectionAttempt
    private let editKeys: () -> Void
    private let finished: (Error?) -> Void
    private let session = SSHSession()
    private let terminal = AccessoryTerminalView(frame: .zero)
    private let keyScroll = KeyScrollView()
    private let bar = UIStackView()
    private let levelButton = UIButton(configuration: .plain())
    private let status = UILabel()
    private var widthConstraint: NSLayoutConstraint!
    private var measuredWidth: CGFloat = 0
    private var measuredScale: CGFloat = 0
    private var task: Task<Void, Never>?
    private var barState = KeyBarState()
    private var modifiers = ModifierLatch()
    private var offsetBeforePicker: CGFloat = 0
    private var arrowDirection: ArrowDirection?
    private weak var arrowButton: UIButton?
    private var arrowRepeat: Task<Void, Never>?
    private var keyboardButton: UIButton!

    init(attempt: ConnectionAttempt, levels: [KeyLevel], editKeys: @escaping () -> Void,
         finished: @escaping (Error?) -> Void) {
        self.attempt = attempt
        self.levels = levels
        self.editKeys = editKeys
        self.finished = finished
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        terminal.nativeBackgroundColor = .black
        terminal.nativeForegroundColor = .white
        terminal.keyboardAppearance = .dark
        terminal.enableRectangularAreaChecksum = false
        terminal.terminalDelegate = self
        terminal.contentInsetAdjustmentBehavior = .never
        terminal.handleModifiedInput = { [weak self] text in
            guard let self, !text.isEmpty, !modifiers.active.isEmpty else { return false }
            let action: KeyAction = text == "\n" ? .enter : text == "\u{7F}" ? .backspace : .text
            sendStrokes([.init(action: action, text: text)])
            return true
        }

        let accessory = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        accessory.autoresizingMask = .flexibleWidth
        accessory.backgroundColor = UIColor(white: 0.13, alpha: 1)
        keyScroll.translatesAutoresizingMaskIntoConstraints = false
        keyScroll.delaysContentTouches = false
        keyScroll.isDirectionalLockEnabled = true
        keyScroll.showsVerticalScrollIndicator = false
        keyScroll.contentInsetAdjustmentBehavior = .never
        bar.translatesAutoresizingMaskIntoConstraints = false
        levelButton.translatesAutoresizingMaskIntoConstraints = false
        levelButton.configuration?.baseForegroundColor = .white
        levelButton.configuration?.contentInsets = .zero
        levelButton.backgroundColor = UIColor(white: 0.19, alpha: 1)
        levelButton.addTarget(self, action: #selector(toggleLevels), for: .touchUpInside)
        accessory.addSubview(keyScroll)
        accessory.addSubview(levelButton)
        keyScroll.addSubview(bar)
        let safeKeys = accessory.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            keyScroll.leadingAnchor.constraint(equalTo: safeKeys.leadingAnchor),
            keyScroll.trailingAnchor.constraint(equalTo: levelButton.leadingAnchor),
            keyScroll.topAnchor.constraint(equalTo: accessory.topAnchor),
            keyScroll.bottomAnchor.constraint(equalTo: accessory.bottomAnchor),
            levelButton.trailingAnchor.constraint(equalTo: safeKeys.trailingAnchor),
            levelButton.topAnchor.constraint(equalTo: accessory.topAnchor),
            levelButton.bottomAnchor.constraint(equalTo: accessory.bottomAnchor),
            levelButton.widthAnchor.constraint(equalTo: safeKeys.widthAnchor, multiplier: 1.0 / 8),
            bar.leadingAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.trailingAnchor),
            bar.topAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.topAnchor),
            bar.bottomAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.bottomAnchor),
            bar.heightAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.heightAnchor)
        ])
        terminal.inputAccessoryView = accessory
        refreshBar()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardHidden),
                                               name: UIResponder.keyboardDidHideNotification, object: nil)

        status.text = "Connecting…"
        status.textColor = UIColor(white: 0.82, alpha: 1)
        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let keys = headerButton("slider.horizontal.3", label: "Customize keys") { [weak self] in
            self?.terminal.resignFirstResponder()
            self?.editKeys()
        }
        keyboardButton = headerButton("keyboard", label: "Toggle keyboard") { [weak self] in
            guard let self else { return }
            if terminal.isFirstResponder {
                terminal.resignFirstResponder()
            } else {
                terminal.becomeFirstResponder()
            }
        }
        keyboardButton.isEnabled = false
        let close = headerButton("xmark", label: "Disconnect") { [weak self] in
            self?.stop()
            self?.finished(nil)
        }
        let header = UIStackView(arrangedSubviews: [status, keys, keyboardButton, close])
        header.alignment = .center
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins.leading = 8
        terminal.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        view.addSubview(terminal)
        let safe = view.safeAreaLayoutGuide
        widthConstraint = terminal.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            header.topAnchor.constraint(equalTo: safe.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 34),
            terminal.topAnchor.constraint(equalTo: header.bottomAnchor),
            terminal.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            terminal.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            widthConstraint
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let available = view.safeAreaLayoutGuide.layoutFrame.width
        let scale = view.window?.contentScaleFactor ?? traitCollection.displayScale
        guard available > 0, scale > 0, available != measuredWidth || scale != measuredScale else { return }
        measuredWidth = available
        measuredScale = scale
        // SwiftTerm rounds each cell to a screen pixel. Fit the rounded grid, not the font's nominal width.
        let cellPixels = max(1, floor(available * scale / 90))
        let advance = cellPixels / scale
        var low: CGFloat = 1
        var high: CGFloat = 30
        for _ in 0..<18 {
            let size = (low + high) / 2
            let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
            if ("W" as NSString).size(withAttributes: [.font: font]).width <= advance {
                low = size
            } else {
                high = size
            }
        }
        widthConstraint.constant = min(available, (advance * 90).nextUp)
        terminal.font = .monospacedSystemFont(ofSize: low, weight: .regular)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard task == nil else { return }
        view.layoutIfNeeded()
        terminal.layoutIfNeeded()
        let dimensions = terminal.terminalDimensions
        session.resize(.init(cols: dimensions.cols, rows: dimensions.rows))
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await session.run(endpoint: attempt.endpoint, credential: attempt.credential,
                                      fingerprint: attempt.fingerprint, ready: {
                    self.status.text = "\(self.attempt.endpoint.username)@\(self.attempt.endpoint.host)"
                    self.keyboardButton.isEnabled = true
                    if self.presentedViewController == nil { self.terminal.becomeFirstResponder() }
                }, output: { self.terminal.feed(byteArray: $0) })
                if !Task.isCancelled { finished(nil) }
            } catch {
                if !Task.isCancelled { finished(error) }
            }
        }
    }

    func stop() {
        task?.cancel()
        stopArrows()
        session.stop()
        terminal.resignFirstResponder()
    }

    private func headerButton(_ symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)), for: .normal)
        button.tintColor = .white
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        return button
    }

    private func refreshBar(offset: CGFloat? = nil) {
        let offset = offset ?? keyScroll.contentOffset.x
        stopArrows()
        for item in bar.arrangedSubviews { item.removeFromSuperview() }
        levelButton.configuration?.image = UIImage(systemName: barState.choosingLevel ? "xmark" : "square.stack")
        levelButton.accessibilityLabel = barState.choosingLevel ? "Cancel level selection" : "Choose key level"
        levelButton.accessibilityValue = levels[barState.level].name
        keyScroll.isScrollEnabled = !barState.choosingLevel
        let count = barState.choosingLevel ? levels.count : levels[barState.level].keys.count
        for slot in 0..<count {
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = .init(top: 0, leading: 1, bottom: 0, trailing: 1)
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
                return attributes
            }
            let button = UIButton(configuration: configuration)
            button.tag = slot
            if barState.choosingLevel {
                button.configuration?.title = levels[slot].name.isEmpty ? "\(slot + 1)" : levels[slot].name.lowercased()
                button.accessibilityLabel = "Level \(slot + 1): \(levels[slot].name)"
                let selected = slot == barState.level
                button.configuration?.baseForegroundColor = selected ? .systemYellow : .white
                if selected { button.accessibilityTraits.insert(.selected) }
            } else {
                let key = levels[barState.level].keys[slot]
                button.configuration?.title = key.displayLabel
                button.configuration?.baseForegroundColor = .white
                button.accessibilityLabel = key.label.isEmpty ? key.action.title : "\(key.label), \(key.action.title)"
                if let modifier = key.action.modifier {
                    styleModifier(button, modifier: modifier)
                    button.accessibilityHint = "Tap for the next key. Double-tap to lock."
                    button.accessibilityCustomActions = [
                        UIAccessibilityCustomAction(name: "Toggle lock") { [weak self] _ in
                            guard let self else { return false }
                            self.modifiers.toggleLock(modifier)
                            self.refreshModifiers()
                            return true
                        }
                    ]
                } else if key.action == .arrows {
                    styleArrow(button, direction: nil)
                    let drag = UIPanGestureRecognizer(target: self, action: #selector(dragArrows))
                    button.addGestureRecognizer(drag)
                    keyScroll.panGestureRecognizer.require(toFail: drag)
                    button.accessibilityCustomActions = ArrowDirection.allCases.map { direction in
                        UIAccessibilityCustomAction(name: direction.rawValue.capitalized) { [weak self] _ in
                            self?.sendArrow(direction)
                            return self != nil
                        }
                    }
                }
            }
            button.titleLabel?.numberOfLines = 1
            button.addTarget(self, action: #selector(tapKey), for: .touchUpInside)
            bar.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.widthAnchor, multiplier: 1.0 / 7).isActive = true
        }
        if count < 7 {
            let spacer = UIView()
            bar.addArrangedSubview(spacer)
            spacer.widthAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.widthAnchor,
                                          multiplier: Double(7 - count) / 7).isActive = true
        }
        keyScroll.layoutIfNeeded()
        let maximum = max(0, keyScroll.contentSize.width - keyScroll.bounds.width)
        keyScroll.setContentOffset(CGPoint(x: min(maximum, max(0, offset)), y: 0), animated: false)
    }

    @objc private func toggleLevels() {
        if !barState.choosingLevel { offsetBeforePicker = keyScroll.contentOffset.x }
        barState.togglePicker()
        refreshBar(offset: barState.choosingLevel ? 0 : offsetBeforePicker)
    }

    @objc private func tapKey(_ sender: UIButton) {
        let wasChoosing = barState.choosingLevel
        guard let key = barState.tap(sender.tag, levels: levels) else {
            if wasChoosing {
                refreshBar(offset: 0)
                keyScroll.flashScrollIndicators()
            }
            return
        }
        if let modifier = key.action.modifier {
            modifiers.tap(modifier, at: ProcessInfo.processInfo.systemUptime)
            refreshModifiers()
        } else if key.action != .arrows {
            sendStrokes(key.keyStrokes)
        }
    }

    private func refreshModifiers() {
        guard !barState.choosingLevel else { return }
        let keys = levels[barState.level].keys
        for case let button as UIButton in bar.arrangedSubviews {
            if let modifier = keys[button.tag].action.modifier { styleModifier(button, modifier: modifier) }
        }
    }

    private func styleModifier(_ button: UIButton, modifier: KeyModifiers) {
        let active = modifiers.active.contains(modifier)
        let locked = modifiers.locked.contains(modifier)
        button.configuration?.baseForegroundColor = active && !locked ? .systemYellow : .white
        button.backgroundColor = locked ? UIColor(red: 0.30, green: 0.23, blue: 0.08, alpha: 1) : .clear
        button.accessibilityValue = locked ? "Locked" : active ? "Next key" : "Off"
    }

    private func sendStrokes(_ strokes: [KeyStroke]) {
        guard !strokes.isEmpty, strokes.contains(where: { $0.action != .text || !$0.text.isEmpty }) else { return }
        let latched = modifiers.consume()
        let cursor = terminal.terminalInputStateSnapshot()?.applicationCursor ?? false
        let payload = strokes.enumerated().map { index, stroke in
            stroke.encode(with: index == 0 ? latched : modifiers.locked, applicationCursor: cursor)
        }.joined()
        if !payload.isEmpty { terminal.send(txt: payload) }
        refreshModifiers()
    }

    @objc private func dragArrows(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began, .changed, .ended:
            let offset = gesture.translation(in: bar)
            let direction = ArrowDirection.drag(horizontal: Double(offset.x), vertical: Double(offset.y))
            if direction != arrowDirection {
                stopArrows()
                if let direction {
                    arrowDirection = direction
                    arrowButton = gesture.view as? UIButton
                    if let arrowButton { styleArrow(arrowButton, direction: direction) }
                    sendArrow(direction)
                    if gesture.state != .ended {
                        arrowRepeat = Task { [weak self] in
                            try? await Task.sleep(for: .milliseconds(300))
                            while !Task.isCancelled {
                                self?.sendArrow(direction)
                                try? await Task.sleep(for: .milliseconds(90))
                            }
                        }
                    }
                }
            }
            if gesture.state == .ended { stopArrows() }
        default: stopArrows()
        }
    }

    private func sendArrow(_ direction: ArrowDirection) {
        if !modifiers.active.isEmpty {
            sendStrokes([.init(action: direction.action)])
            return
        }
        switch direction {
        case .left: terminal.sendKeyLeft()
        case .right: terminal.sendKeyRight()
        case .up: terminal.sendKeyUp()
        case .down: terminal.sendKeyDown()
        }
    }

    private func stopArrows() {
        arrowRepeat?.cancel()
        arrowRepeat = nil
        arrowDirection = nil
        if let arrowButton { styleArrow(arrowButton, direction: nil) }
        arrowButton = nil
    }

    private func styleArrow(_ button: UIButton, direction: ArrowDirection?) {
        let key = levels[barState.level].keys
        let label = key.indices.contains(button.tag) ? key[button.tag].label.lowercased() : ""
        let icon = direction.map { "arrow.\($0.rawValue)" } ?? "arrow.up.and.down.and.arrow.left.and.right"
        let showIcon = direction != nil || label.isEmpty
        button.configuration?.title = showIcon ? nil : label
        button.configuration?.image = showIcon ? UIImage(systemName: icon) : nil
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: direction == nil ? 20 : 29, weight: .semibold
        )
    }

    @objc private func keyboardHidden() { stopArrows() }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { session.send(data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        session.resize(.init(cols: newCols, rows: newRows))
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
