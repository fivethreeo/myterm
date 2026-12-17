import ActivityKit
import Crypto
import SwiftTerm
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import UniformTypeIdentifiers

struct ConnectionAttempt: Identifiable {
    let id = UUID()
    let endpoint: Endpoint
    let credential: Credential
    let fingerprint: String?
    let selectedKeyID: UUID?
}

struct TerminalScreen: UIViewControllerRepresentable {
    let attempt: ConnectionAttempt
    let levels: [KeyLevel]
    let prefixes: KeyPrefixes
    let editKeys: () -> Void
    let finished: (Error?) -> Void

    func makeUIViewController(context: Context) -> TerminalController {
        TerminalController(attempt: attempt, levels: levels, prefixes: prefixes, editKeys: editKeys, finished: finished)
    }

    func updateUIViewController(_ controller: TerminalController, context: Context) {
        controller.levels = levels
        controller.prefixes = prefixes
    }

    static func dismantleUIViewController(_ controller: TerminalController, coordinator: ()) {
        controller.stop()
    }
}

private final class KeyScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

private final class KeyScrollGate: UIGestureRecognizer {
    private weak var touch: UITouch?
    private var start: CGPoint = .zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, let first = touches.first else { return }
        touch = first
        start = first.location(in: nil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        let current = touch.location(in: nil)
        if KeyBarState.shouldScroll(horizontal: Double(current.x - start.x),
                                    vertical: Double(current.y - start.y)) {
            // Failing releases the scroll view's own pan recognizer.
            state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch, touches.contains(touch) { state = .recognized }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        touch = nil
    }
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
final class TerminalController: UIViewController, TerminalViewDelegate, UIGestureRecognizerDelegate {
    var prefixes: KeyPrefixes
    var levels: [KeyLevel] {
        didSet {
            guard oldValue != levels, isViewLoaded else { return }
            dismissLevels()
            let previousLevel = barState.level
            barState.updateLevels(levels)
            if arrowSwipeLocked && !levels.contains(where: { $0.keys.contains { $0.action == .arrows } }) {
                setArrowSwipeLock(false)
            }
            refreshBar(offset: barState.level == previousLevel ? nil : 0)
        }
    }

    private let attempt: ConnectionAttempt
    private let editKeys: () -> Void
    private let finished: (Error?) -> Void
    private let session = SSHSession()
    private var connectionActivity: Activity<SSHActivityAttributes>?
    private let terminal = AccessoryTerminalView(frame: .zero)
    private let swipeSurface = UIView()
    private let arrowFeedback = UISelectionFeedbackGenerator()
    private let keyScroll = KeyScrollView()
    private let bar = UIStackView()
    private let levelOverlay = UIControl()
    private let levelPicker = UIStackView()
    private let comboOverlay = UIView()
    private let comboLabel = UILabel()
    private var comboDismissal: Task<Void, Never>?
    private var widthConstraint: NSLayoutConstraint!
    private var measuredWidth: CGFloat = 0
    private var measuredScale: CGFloat = 0
    private var task: Task<Void, Never>?
    private var keySetup: Task<Void, Never>?
    private var downloadObservation: TerminalOscObservation?
    private var barState = KeyBarState()
    private var modifiers = ModifierLatch()
    private var arrowPad = ArrowPad()
    private var arrowSwipeLocked = false
    private weak var activeArrowGesture: UIPanGestureRecognizer?
    private weak var arrowButton: UIButton?
    private var arrowRepeat: Task<Void, Never>?

    init(attempt: ConnectionAttempt, levels: [KeyLevel], prefixes: KeyPrefixes, editKeys: @escaping () -> Void,
         finished: @escaping (Error?) -> Void) {
        self.attempt = attempt
        self.levels = levels
        self.prefixes = prefixes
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
        downloadObservation = terminal.observeOscEvents(codes: [RemoteDownloadRequest.oscCode]) { [weak self] event in
            guard let request = RemoteDownloadRequest(payload: event.payload) else { return }
            Task { @MainActor [weak self] in self?.offerDownload(request) }
        }
        terminal.contentInsetAdjustmentBehavior = .never
        terminal.handleModifiedInput = { [weak self] text in
            guard let self, !text.isEmpty, !modifiers.active.isEmpty else { return false }
            let action: KeyAction = text == "\n" ? .enter : text == "\u{7F}" ? .backspace : .text
            sendStrokes([.init(action: action, text: text)])
            return true
        }

        let accessoryHeight: CGFloat = 44
        let accessory = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: accessoryHeight))
        accessory.autoresizingMask = .flexibleWidth
        accessory.backgroundColor = UIColor(white: 0.13, alpha: 1)
        keyScroll.translatesAutoresizingMaskIntoConstraints = false
        keyScroll.delaysContentTouches = false
        keyScroll.isDirectionalLockEnabled = true
        keyScroll.showsVerticalScrollIndicator = false
        keyScroll.contentInsetAdjustmentBehavior = .never
        bar.translatesAutoresizingMaskIntoConstraints = false
        let levelSwipe = UISwipeGestureRecognizer(target: self, action: #selector(showLevels))
        levelSwipe.direction = .up
        levelSwipe.delegate = self
        accessory.addGestureRecognizer(levelSwipe)
        keyScroll.panGestureRecognizer.require(toFail: levelSwipe)
        let scrollGate = KeyScrollGate(target: nil, action: nil)
        scrollGate.cancelsTouchesInView = false
        scrollGate.delaysTouchesEnded = false
        keyScroll.addGestureRecognizer(scrollGate)
        keyScroll.panGestureRecognizer.require(toFail: scrollGate)
        accessory.addSubview(keyScroll)
        keyScroll.addSubview(bar)
        let safeKeys = accessory.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            keyScroll.leadingAnchor.constraint(equalTo: safeKeys.leadingAnchor),
            keyScroll.trailingAnchor.constraint(equalTo: safeKeys.trailingAnchor),
            keyScroll.topAnchor.constraint(equalTo: accessory.topAnchor),
            keyScroll.bottomAnchor.constraint(equalTo: accessory.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.trailingAnchor),
            bar.topAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.topAnchor),
            bar.bottomAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.bottomAnchor),
            bar.heightAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.heightAnchor)
        ])
        terminal.inputAccessoryView = accessory
        barState.updateLevels(levels)
        refreshBar()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardHidden),
                                               name: UIResponder.keyboardDidHideNotification, object: nil)

        terminal.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(terminal)
        swipeSurface.translatesAutoresizingMaskIntoConstraints = false
        swipeSurface.isHidden = true
        swipeSurface.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragArrows)))
        swipeSurface.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focusTerminal)))
        view.addSubview(swipeSurface)
        levelOverlay.translatesAutoresizingMaskIntoConstraints = false
        levelOverlay.isHidden = true
        levelOverlay.isAccessibilityElement = false
        levelOverlay.accessibilityViewIsModal = true
        levelOverlay.addTarget(self, action: #selector(dismissLevels), for: .touchUpInside)
        view.addSubview(levelOverlay)
        levelPicker.translatesAutoresizingMaskIntoConstraints = false
        levelPicker.backgroundColor = UIColor(white: 0.19, alpha: 1)
        levelOverlay.addSubview(levelPicker)
        comboOverlay.translatesAutoresizingMaskIntoConstraints = false
        comboOverlay.isHidden = true
        comboOverlay.isUserInteractionEnabled = false
        comboOverlay.backgroundColor = UIColor(white: 0.14, alpha: 0.96)
        comboOverlay.layer.cornerRadius = 8
        comboLabel.translatesAutoresizingMaskIntoConstraints = false
        comboLabel.font = .preferredFont(forTextStyle: .footnote)
        comboLabel.adjustsFontForContentSizeCategory = true
        comboLabel.textColor = .white
        comboLabel.numberOfLines = 3
        comboLabel.lineBreakMode = .byTruncatingTail
        comboOverlay.addSubview(comboLabel)
        view.addSubview(comboOverlay)
        let safe = view.safeAreaLayoutGuide
        widthConstraint = terminal.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            terminal.topAnchor.constraint(equalTo: safe.topAnchor),
            terminal.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            terminal.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            swipeSurface.topAnchor.constraint(equalTo: terminal.topAnchor),
            swipeSurface.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            swipeSurface.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            swipeSurface.bottomAnchor.constraint(equalTo: terminal.bottomAnchor),
            levelOverlay.topAnchor.constraint(equalTo: swipeSurface.topAnchor),
            levelOverlay.leadingAnchor.constraint(equalTo: swipeSurface.leadingAnchor),
            levelOverlay.trailingAnchor.constraint(equalTo: swipeSurface.trailingAnchor),
            levelOverlay.bottomAnchor.constraint(equalTo: swipeSurface.bottomAnchor),
            levelPicker.leadingAnchor.constraint(equalTo: levelOverlay.leadingAnchor),
            levelPicker.trailingAnchor.constraint(lessThanOrEqualTo: levelOverlay.trailingAnchor),
            levelPicker.bottomAnchor.constraint(equalTo: levelOverlay.bottomAnchor),
            levelPicker.heightAnchor.constraint(equalToConstant: accessoryHeight),
            comboOverlay.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            comboOverlay.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            comboOverlay.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -8),
            comboLabel.leadingAnchor.constraint(equalTo: comboOverlay.leadingAnchor, constant: 10),
            comboLabel.trailingAnchor.constraint(equalTo: comboOverlay.trailingAnchor, constant: -10),
            comboLabel.topAnchor.constraint(equalTo: comboOverlay.topAnchor, constant: 6),
            comboLabel.bottomAnchor.constraint(equalTo: comboOverlay.bottomAnchor, constant: -6),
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
            defer { endConnectionActivity() }
            do {
                try await session.run(endpoint: attempt.endpoint, credential: attempt.credential,
                                      fingerprint: attempt.fingerprint, ready: {
                    self.startConnectionActivity()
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
        downloadObservation = nil
        endConnectionActivity()
        keySetup?.cancel()
        comboDismissal?.cancel()
        stopArrows()
        session.stop()
        terminal.resignFirstResponder()
    }

    private func startConnectionActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let endpoint = attempt.endpoint
        let attributes = SSHActivityAttributes(address: "\(endpoint.username)@\(endpoint.address)")
        connectionActivity = try? Activity.request(
            attributes: attributes,
            content: ActivityContent(state: SSHActivityAttributes.ContentState(), staleDate: nil),
            pushType: nil
        )
    }

    private func endConnectionActivity() {
        guard let activity = connectionActivity else { return }
        connectionActivity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func appendSessionControl(_ symbol: String, label: String, action: @escaping () -> Void) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.preferredSymbolConfigurationForImage = .init(pointSize: 14)
        configuration.contentInsets = .zero
        configuration.baseForegroundColor = .white
        let button = UIButton(configuration: configuration)
        button.tag = -1
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        appendBarButton(button)
    }

    private func appendBarButton(_ button: UIButton) {
        if !KeyBarState.selectableLevels(in: levels).isEmpty {
            button.accessibilityCustomActions = (button.accessibilityCustomActions ?? []) + [
                UIAccessibilityCustomAction(name: "Choose key level") { [weak self] _ in
                    guard let self else { return false }
                    self.showLevels()
                    return true
                }
            ]
        }
        bar.addArrangedSubview(button)
        button.widthAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.widthAnchor, multiplier: 1.0 / 8).isActive = true
    }

    private func refreshBar(offset: CGFloat? = nil) {
        let offset = offset ?? keyScroll.contentOffset.x
        stopArrows()
        for item in bar.arrangedSubviews { item.removeFromSuperview() }
        for (slot, key) in levels[barState.level].keys.enumerated() {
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
                let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapArrowPad))
                doubleTap.numberOfTapsRequired = 2
                button.addGestureRecognizer(doubleTap)
                button.accessibilityHint = "Drag for arrows. Double-tap to toggle swipe arrows."
                button.accessibilityCustomActions = ArrowDirection.allCases.map { direction in
                    UIAccessibilityCustomAction(name: direction.rawValue.capitalized) { [weak self] _ in
                        self?.sendArrow(direction)
                        return self != nil
                    }
                }
                button.accessibilityCustomActions?.append(
                    UIAccessibilityCustomAction(name: "Toggle swipe arrows") { [weak self] _ in
                        guard let self else { return false }
                        self.setArrowSwipeLock(!self.arrowSwipeLocked)
                        return true
                    }
                )
            }
            button.titleLabel?.numberOfLines = 1
            button.addTarget(self, action: #selector(tapKey), for: .touchUpInside)
            appendBarButton(button)
        }
        if barState.showsSessionControls(in: levels) {
            appendSessionControl("slider.horizontal.3", label: "Customize keys") { [weak self] in
                self?.terminal.resignFirstResponder()
                self?.editKeys()
            }
            appendSessionControl("key", label: "Generate SSH key") { [weak self] in
                self?.confirmKeyGeneration()
            }
            appendSessionControl("plus.circle", label: "Add public key") { [weak self] in
                self?.withConnectionPublicKey { [weak self] key, name in
                    self?.confirmPublicKey(key, name: name)
                }
            }
            appendSessionControl("square.and.arrow.up", label: "Export public key") { [weak self] in
                self?.withConnectionPublicKey { [weak self] key, _ in self?.sharePublicKey(key) }
            }
            appendSessionControl("keyboard.chevron.compact.down", label: "Hide keyboard") { [weak self] in
                self?.terminal.resignFirstResponder()
            }
            appendSessionControl("xmark", label: "Disconnect") { [weak self] in
                self?.stop()
                self?.finished(nil)
            }
        }
        let remainingSlots = 8 - bar.arrangedSubviews.count
        if remainingSlots > 0 {
            let spacer = UIView()
            bar.addArrangedSubview(spacer)
            spacer.widthAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.widthAnchor,
                                          multiplier: Double(remainingSlots) / 8).isActive = true
        }
        keyScroll.layoutIfNeeded()
        let maximum = max(0, keyScroll.contentSize.width - keyScroll.bounds.width)
        keyScroll.setContentOffset(CGPoint(x: min(maximum, max(0, offset)), y: 0), animated: false)
    }

    private func confirmKeyGeneration() {
        guard keySetup == nil, presentedViewController == nil else { return }
        terminal.resignFirstResponder()
        let defaultName = "\(attempt.endpoint.username)@\(attempt.endpoint.address)"
        let alert = UIAlertController(
            title: "Generate SSH key?",
            message: "MyTerm will generate an Ed25519 key on this server, remove its temporary files, and save it in this iPhone’s Keychain. It can be reused on other hosts.",
            preferredStyle: .alert
        )
        alert.addTextField {
            $0.placeholder = "Key name"
            $0.text = defaultName
        }
        for placeholder in ["Passphrase (optional)", "Confirm passphrase"] {
            alert.addTextField {
                $0.placeholder = placeholder
                $0.isSecureTextEntry = true
                $0.autocorrectionType = .no
                $0.autocapitalizationType = .none
            }
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.focusTerminal() })
        alert.addAction(UIAlertAction(title: "Generate", style: .default) { [weak self, weak alert] _ in
            guard let self, let fields = alert?.textFields, fields.count == 3 else { return }
            let name = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let passphrase = fields[1].text ?? ""
            guard passphrase == (fields[2].text ?? "") else {
                showKeySetupResult("Passphrases don’t match", message: "No key was generated.")
                return
            }
            generateSavedKey(name: name.isEmpty ? defaultName : name, passphrase: passphrase)
        })
        present(alert, animated: true)
    }

    private func generateSavedKey(name: String, passphrase: String) {
        keySetup = Task { [weak self] in
            guard let self else { return }
            defer { keySetup = nil }
            do {
                let identity = try await session.generateKey()
                guard !Task.isCancelled else { return }
                let key = try await SavedSSHKey.save(identity, name: name, passphrase: passphrase)
                confirmPublicKey(identity.publicKey.rawRepresentation, name: key.name)
            } catch {
                guard !Task.isCancelled else { return }
                showKeySetupResult("SSH key not saved", message: error.localizedDescription)
            }
        }
    }

    private func withConnectionPublicKey(_ action: @escaping (Data, String) -> Void) {
        guard keySetup == nil, presentedViewController == nil else { return }
        terminal.resignFirstResponder()
        keySetup = Task { [weak self] in
            guard let self else { return }
            defer { keySetup = nil }
            do {
                let credential = attempt.credential
                var name = "the key used for this connection"
                let publicKey: Data?
                if case .password = credential, let id = attempt.selectedKeyID {
                    guard let key = try SavedSSHKey.list().first(where: { $0.id == id }) else {
                        throw SessionError.keychain
                    }
                    name = key.name
                    publicKey = try key.publicKeyData()
                } else {
                    publicKey = try await Task.detached {
                        try credential.signingKey()?.publicKey.rawRepresentation
                    }.value
                }
                guard !Task.isCancelled else { return }
                if let publicKey {
                    action(publicKey, name)
                } else {
                    showKeySetupResult("No key selected", message: "Generate a key here, or select a saved key for this host before reconnecting.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                showKeySetupResult("Could not read SSH key", message: "The session’s key could not be read.")
            }
        }
    }

    private func sharePublicKey(_ publicKey: Data) {
        let line = RemoteKeyCommands.publicKeyLine(publicKey)
        let share = UIActivityViewController(activityItems: [line], applicationActivities: nil)
        if let popover = share.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        share.completionWithItemsHandler = { [weak self] _, _, _, _ in
            Task { @MainActor in self?.focusTerminal() }
        }
        present(share, animated: true)
    }

    private func confirmPublicKey(_ publicKey: Data, name: String) {
        let alert = UIAlertController(
            title: "Add public key?",
            message: "Add the public key for \(name) to ~/.ssh/authorized_keys for \(attempt.endpoint.username) on \(attempt.endpoint.address)?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Not now", style: .cancel) { [weak self] _ in self?.focusTerminal() })
        alert.addAction(UIAlertAction(title: "Authorize", style: .default) { [weak self] _ in
            self?.authorizeSavedKey(publicKey)
        })
        present(alert, animated: true)
    }

    private func authorizeSavedKey(_ publicKey: Data) {
        keySetup = Task { [weak self] in
            guard let self else { return }
            defer { keySetup = nil }
            do {
                let installed = try await session.authorizePublicKey(publicKey)
                guard !Task.isCancelled else { return }
                showKeySetupResult(installed ? "SSH key authorized" : "SSH key already listed",
                                   message: "Keep your current login method available until you verify that this key works on reconnect.")
            } catch {
                guard !Task.isCancelled else { return }
                showKeySetupResult("Authorization not confirmed", message: error.localizedDescription)
            }
        }
    }

    private func showKeySetupResult(_ title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.focusTerminal() })
        present(alert, animated: true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // A gesture that starts on the arrow pad belongs to the pad, even when it goes up.
        gestureRecognizer is UISwipeGestureRecognizer
            && otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer.view is UIButton
    }

    @objc private func showLevels() {
        guard levelOverlay.isHidden else { return }
        let slots = KeyBarState.selectableLevels(in: levels)
        guard !slots.isEmpty else { return }
        stopArrows()
        for item in levelPicker.arrangedSubviews { item.removeFromSuperview() }
        var selectedButton: UIButton?
        for slot in slots {
            let name = levels[slot].name
            let selected = slot == barState.level
            var configuration = UIButton.Configuration.plain()
            configuration.title = name.isEmpty ? "\(slot + 1)" : name.lowercased()
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.contentInsets = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
            configuration.baseForegroundColor = selected ? .systemYellow : .white
            let button = UIButton(configuration: configuration)
            button.contentHorizontalAlignment = .leading
            button.titleLabel?.numberOfLines = 1
            button.tag = slot
            button.accessibilityLabel = name.isEmpty ? "Level \(slot + 1)" : "Level \(slot + 1): \(name)"
            if selected {
                button.accessibilityTraits.insert(.selected)
                selectedButton = button
            }
            button.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "Dismiss level chooser") { [weak self] _ in
                    guard let self else { return false }
                    self.dismissLevels()
                    return true
                }
            ]
            button.addTarget(self, action: #selector(selectLevel), for: .touchUpInside)
            levelPicker.addArrangedSubview(button)
            let minimumWidth = button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
            minimumWidth.priority = .defaultHigh
            minimumWidth.isActive = true
        }
        levelOverlay.isHidden = false
        UIAccessibility.post(notification: .layoutChanged, argument: selectedButton)
    }

    @objc private func dismissLevels() {
        guard !levelOverlay.isHidden else { return }
        levelOverlay.isHidden = true
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    @objc private func selectLevel(_ sender: UIButton) {
        let previousLevel = barState.level
        guard barState.selectLevel(sender.tag, in: levels) else { return }
        dismissLevels()
        if barState.level != previousLevel {
            refreshBarForLevelChange()
        }
    }

    private func refreshBarForLevelChange() {
        refreshBar(offset: 0)
        keyScroll.flashScrollIndicators()
    }

    @objc private func focusTerminal() {
        terminal.becomeFirstResponder()
    }

    @objc private func doubleTapArrowPad() {
        setArrowSwipeLock(!arrowSwipeLocked)
    }

    private func setArrowSwipeLock(_ locked: Bool) {
        arrowSwipeLocked = locked
        stopArrows()
        swipeSurface.isHidden = !locked
        let keys = levels[barState.level].keys
        for case let button as UIButton in bar.arrangedSubviews
            where keys.indices.contains(button.tag) && keys[button.tag].action == .arrows {
            styleArrow(button, direction: nil)
        }
    }

    @objc private func tapKey(_ sender: UIButton) {
        guard let key = barState.key(at: sender.tag, in: levels) else { return }
        if let modifier = key.action.modifier {
            modifiers.tap(modifier, at: ProcessInfo.processInfo.systemUptime)
            refreshModifiers()
        } else if key.action != .arrows {
            sendStrokes(key.keyStrokes)
            if key.action == .combo { showCombo(key.preview(prefixes: prefixes)) }
            if barState.returnToFirstLevel(after: key) {
                dismissLevels()
                refreshBarForLevelChange()
            }
        }
    }

    private func showCombo(_ preview: String) {
        guard !preview.isEmpty else { return }
        comboDismissal?.cancel()
        comboLabel.text = preview
        comboOverlay.isHidden = false
        comboDismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.comboOverlay.isHidden = true
        }
    }

    private func refreshModifiers() {
        let keys = levels[barState.level].keys
        for case let button as UIButton in bar.arrangedSubviews where keys.indices.contains(button.tag) {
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
        let cursor = terminal.terminalInputStateSnapshot()?.applicationCursor ?? false
        let batches = modifiers.encodeBatches(strokes, prefixes: prefixes, applicationCursor: cursor)
        if batches.count > 1 {
            session.send(batches)
        } else if let payload = batches.first {
            terminal.send(txt: payload)
        }
        refreshModifiers()
    }

    @objc private func dragArrows(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began {
            guard activeArrowGesture == nil else { return }
            activeArrowGesture = gesture
            arrowButton = gesture.view as? UIButton
            arrowFeedback.prepare()
        }
        guard activeArrowGesture === gesture else { return }
        switch gesture.state {
        case .began, .changed, .ended:
            let offset = gesture.translation(in: view)
            let previous = arrowPad.direction
            let step = arrowPad.move(horizontal: Double(offset.x), vertical: Double(offset.y))
            if previous != arrowPad.direction, let arrowButton {
                styleArrow(arrowButton, direction: arrowPad.direction)
            }
            if let step { sendArrow(step) }
            if gesture.state == .ended {
                stopArrows()
            } else if let direction = arrowPad.direction,
                      direction == ArrowDirection.drag(horizontal: Double(offset.x), vertical: Double(offset.y)) {
                startArrowRepeat(direction)
            } else {
                stopArrowRepeat()
            }
        default: stopArrows()
        }
    }

    private func startArrowRepeat(_ direction: ArrowDirection) {
        guard arrowRepeat == nil else { return }
        arrowRepeat = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            while !Task.isCancelled {
                self?.sendArrow(direction)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func stopArrowRepeat() {
        arrowRepeat?.cancel()
        arrowRepeat = nil
    }

    private func sendArrow(_ direction: ArrowDirection) {
        arrowFeedback.selectionChanged()
        arrowFeedback.prepare()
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
        stopArrowRepeat()
        activeArrowGesture = nil
        arrowPad = ArrowPad()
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
        button.configuration?.baseForegroundColor = arrowSwipeLocked ? .systemYellow : .white
        button.accessibilityValue = arrowSwipeLocked ? "Swipe arrows locked" : "Swipe arrows off"
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: direction == nil ? 20 : 29, weight: .semibold
        )
    }

    @objc private func keyboardHidden() {
        dismissLevels()
        stopArrows()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { session.send(data) }
    func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
    }

    func clipboardRead(source: TerminalView) -> Data? {
        guard viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              presentedViewController == nil else { return nil }
        let alert = UIAlertController(
            title: "Send clipboard text?",
            message: "Send the current iPhone clipboard text to \(attempt.endpoint.address)?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Don't Send", style: .cancel))
        alert.addAction(UIAlertAction(title: "Send Once", style: .default) { [weak self] _ in
            guard let self, let text = UIPasteboard.general.string else { return }
            let payload = Data(text.utf8).base64EncodedString()
            self.session.send(["\u{1B}]52;c;\(payload)\u{1B}\\"])
        })
        present(alert, animated: true)
        // SwiftTerm's callback is synchronous; send the reply after approval instead.
        return nil
    }

    private func offerDownload(_ request: RemoteDownloadRequest) {
        guard task?.isCancelled == false,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              presentedViewController == nil else { return }
        terminal.resignFirstResponder()
        let host = "\(attempt.endpoint.username)@\(attempt.endpoint.address)"
        let sheet = RemoteDownloadView(request: request, host: host) { [session] destination in
            try await session.download(request, to: destination)
        }
        present(UIHostingController(rootView: sheet), animated: true)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        session.resize(.init(cols: newCols, rows: newRows))
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private final class StagedDownload {
    let url: URL
    private let folder: URL

    init(filename: String) throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("myterm-download-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(filename, isDirectory: false)
        guard manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            try? manager.removeItem(at: folder)
            throw CocoaError(.fileWriteUnknown)
        }
        self.folder = folder
        self.url = url
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

private struct RemoteDownloadView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?
    @State private var file: StagedDownload?
    @State private var failure: String?

    let request: RemoteDownloadRequest
    let host: String
    let download: (URL) async throws -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Remote file") {
                    Text(host)
                    Text(request.path)
                }
                Section {
                    if let file {
                        ShareLink(item: file.url) { Label("Share or Save to Files", systemImage: "square.and.arrow.up") }
                    } else if let task {
                        ProgressView("Downloading…")
                        Button("Cancel Download") { task.cancel() }
                    } else {
                        Button("Download", action: start)
                    }
                    if let failure { Text(failure) }
                }
            }
            .navigationTitle("Download File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .onDisappear { task?.cancel() }
    }

    private func start() {
        guard task == nil else { return }
        failure = nil
        task = Task {
            defer { task = nil }
            do {
                let staged = try StagedDownload(filename: request.filename)
                try await download(staged.url)
                try Task.checkCancellation()
                file = staged
            } catch {
                failure = Task.isCancelled ? "Download canceled." : error.localizedDescription
            }
        }
    }
}
