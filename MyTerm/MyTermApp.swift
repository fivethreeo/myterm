import ActivityKit
import Crypto
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct MyTermApp: App {
    var body: some Scene {
        WindowGroup { ConnectionView() }
    }
}

private struct ConnectionView: View {
    private enum Auth: String {
        case password = "Password"
        case key = "Private key"
        case savedKey = "Saved key"
    }

    private enum Notice: Identifiable {
        case trust(ConnectionAttempt, String)
        case forget(Endpoint)
        case forgetSavedKey(UUID)
        case removeHost(UUID)
        case error(String)

        var id: String {
            switch self {
            case .trust: "trust"
            case .forget: "forget"
            case .forgetSavedKey: "forgetSavedKey"
            case .removeHost: "removeHost"
            case .error: "error"
            }
        }
    }

    @AppStorage("host") private var host = ""
    @AppStorage("username") private var username = ""
    @AppStorage("port") private var port = "22"
    @AppStorage("keyLevels") private var savedLevels = Data()
    @AppStorage("tmuxPrefix") private var tmuxPrefix = "C-b"
    @AppStorage("vimPrefix") private var vimPrefix = ""
    @AppStorage("sshHosts") private var savedHosts = Data()
    @AppStorage("selectedSSHHost") private var savedHostID = ""
    @State private var auth = Auth.password
    @State private var password = ""
    @State private var passphrase = ""
    @State private var savedPassphrase = ""
    @State private var savingImportedKey = false
    @State private var key: (name: String, contents: String)?
    @State private var savedKeys: [SavedSSHKey] = []
    @State private var selectedKeyID: UUID?
    @State private var selectedPublicKey: String?
    @State private var selectedHostID: UUID?
    @State private var profileName = ""
    @State private var loadedInitialHost = false
    @State private var attempt: ConnectionAttempt?
    @State private var notice: Notice?
    @State private var showImporter = false
    @State private var showKeyEditor = false

    private var prefixes: KeyPrefixes {
        .init(tmux: PrefixKind.tmux.restore(tmuxPrefix), vim: PrefixKind.vim.restore(vimPrefix))
    }

    private var profiles: [SSHHostProfile] {
        (try? JSONDecoder().decode([SSHHostProfile].self, from: savedHosts)) ?? []
    }

    private var selectedSavedKey: SavedSSHKey? {
        savedKeys.first { $0.id == selectedKeyID }
    }

    private var endpoint: Endpoint? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.contains(where: \.isWhitespace), !username.isEmpty,
              let port = Int(port), (1...65535).contains(port) else { return nil }
        let unbracketed = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        guard !unbracketed.isEmpty else { return nil }
        return Endpoint(host: unbracketed, port: port, username: username)
    }

    var body: some View {
        Group {
            if let attempt {
                TerminalScreen(attempt: attempt, levels: KeyLevel.decode(savedLevels),
                               prefixes: prefixes,
                               editKeys: { showKeyEditor = true },
                               finished: { finish(attempt, error: $0) })
                    .id(attempt.id)
                    .ignoresSafeArea()
                    .preferredColorScheme(.dark)
            } else {
                connectionForm
            }
        }
        .onChange(of: savedHosts, initial: true) { _, _ in syncShareSettings() }
        .onChange(of: savedHostID) { _, _ in syncShareSettings() }
        .sheet(isPresented: $showKeyEditor) {
            KeyEditor(levels: KeyLevel.decode(savedLevels), prefixes: prefixes) { levels, prefixes in
                if let data = try? KeyLevel.encode(levels) { savedLevels = data }
                if let data = try? JSONEncoder().encode(prefixes.tmux) { tmuxPrefix = String(decoding: data, as: UTF8.self) }
                if let data = try? JSONEncoder().encode(prefixes.vim) { vimPrefix = String(decoding: data, as: UTF8.self) }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], onCompletion: importKey)
        .alert(item: $notice) { notice in
            switch notice {
            case .trust(let attempt, let fingerprint):
                Alert(title: Text("Verify host key"),
                      message: Text("Compare this fingerprint for \(attempt.endpoint.address) with one from your server administrator.\n\n\(fingerprint)"),
                      primaryButton: .default(Text("Trust & Connect")) {
                          UserDefaults.standard.set(fingerprint, forKey: attempt.endpoint.pinKey)
                          syncShareSettings()
                          self.attempt = .init(endpoint: attempt.endpoint, credential: attempt.credential,
                                               fingerprint: fingerprint, selectedKeyID: attempt.selectedKeyID)
                      },
                      secondaryButton: .cancel())
            case .forget(let endpoint):
                Alert(title: Text("Forget trusted key?"),
                      message: Text("Verify the new fingerprint before trusting \(endpoint.address) again."),
                      primaryButton: .destructive(Text("Forget")) {
                          UserDefaults.standard.removeObject(forKey: endpoint.pinKey)
                          syncShareSettings()
                      },
                      secondaryButton: .cancel())
            case .forgetSavedKey(let id):
                Alert(title: Text("Forget saved SSH key?"),
                      message: Text("This removes the private key from this iPhone for every profile that uses it. It does not remove public keys from servers."),
                      primaryButton: .destructive(Text("Forget")) {
                          do {
                              try SavedSSHKey.remove(id)
                              storeProfiles(profiles.map { profile in
                                  var profile = profile
                                  if profile.keyID == id { profile.keyID = nil }
                                  return profile
                              })
                              refreshSavedKeys()
                          } catch {
                              self.notice = .error(error.localizedDescription)
                          }
                      },
                      secondaryButton: .cancel())
            case .removeHost(let id):
                Alert(title: Text("Remove saved host?"),
                      message: Text("This removes the profile, not its keys or the server’s trusted fingerprint."),
                      primaryButton: .destructive(Text("Remove")) {
                          storeProfiles(profiles.filter { $0.id != id })
                          selectHost(nil)
                      },
                      secondaryButton: .cancel())
            case .error(let message):
                Alert(title: Text("SSH"), message: Text(message))
            }
        }
    }

    private var connectionForm: some View {
        NavigationStack {
            Form {
                if !profiles.isEmpty {
                    Section("Saved hosts") {
                        Picker("Profile", selection: Binding(get: { selectedHostID }, set: selectHost)) {
                            Text("New host").tag(nil as UUID?)
                            ForEach(profiles) { profile in Text(profile.name).tag(Optional(profile.id)) }
                        }
                        if let selectedHostID {
                            Button("Remove saved host", role: .destructive) { notice = .removeHost(selectedHostID) }
                        }
                    }
                }
                Section("Server") {
                    TextField("Profile name (optional)", text: $profileName)
                    TextField("Host", text: $host)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                    Button(selectedHostID == nil ? "Save host" : "Update saved host", action: saveProfile)
                        .disabled(endpoint == nil)
                }
                Section("Authentication") {
                    Picker("Method", selection: $auth) {
                        Text(Auth.password.rawValue).tag(Auth.password)
                        Text(Auth.key.rawValue).tag(Auth.key)
                        if !savedKeys.isEmpty { Text(Auth.savedKey.rawValue).tag(Auth.savedKey) }
                    }
                    .pickerStyle(.segmented)
                    if auth == .password {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                    } else if auth == .key {
                        Button(key?.name ?? "Choose OpenSSH Ed25519 key…") { showImporter = true }
                        SecureField("Passphrase (if encrypted)", text: $passphrase)
                        if key != nil {
                            Button("Save imported key to Keychain", action: saveImportedKey)
                                .disabled(savingImportedKey)
                        }
                    }
                    if auth != .key && !savedKeys.isEmpty {
                        Picker("Saved key for this host", selection: $selectedKeyID) {
                            Text("None").tag(nil as UUID?)
                            ForEach(savedKeys) { key in Text(key.name).tag(Optional(key.id)) }
                        }
                        if let selectedPublicKey {
                            ShareLink(item: selectedPublicKey) {
                                Label("Export public key", systemImage: "square.and.arrow.up")
                            }
                            if auth == .savedKey, selectedSavedKey?.requiresPassphrase == true {
                                SecureField("Key passphrase", text: $savedPassphrase)
                            }
                        }
                        if auth == .savedKey, let selectedKeyID {
                            Button("Forget saved SSH key", role: .destructive) { notice = .forgetSavedKey(selectedKeyID) }
                        }
                    }
                }
                Section {
                    Button("Connect", action: connect)
                        .fontWeight(.semibold)
                        .disabled(endpoint == nil || (auth == .key && key == nil) ||
                                  (auth == .savedKey && (selectedKeyID == nil ||
                                   (selectedSavedKey?.requiresPassphrase == true && savedPassphrase.isEmpty))))
                    if let endpoint, UserDefaults.standard.string(forKey: endpoint.pinKey) != nil {
                        Button("Forget trusted host key", role: .destructive) { notice = .forget(endpoint) }
                    }
                }
            }
            .navigationTitle("SSH")
            .toolbar { Button("Keys") { showKeyEditor = true } }
            .onAppear {
                if !loadedInitialHost {
                    loadedInitialHost = true
                    let previousActivities = Activity<SSHActivityAttributes>.activities
                    Task {
                        for activity in previousActivities {
                            await activity.end(nil, dismissalPolicy: .immediate)
                        }
                    }
                    if let id = UUID(uuidString: savedHostID), profiles.contains(where: { $0.id == id }) {
                        selectHost(id)
                    }
                }
                refreshSavedKeys()
            }
            .onChange(of: endpoint) { _, _ in refreshSavedKeys() }
            .onChange(of: selectedKeyID, initial: true) { _, _ in
                savedPassphrase = ""
                refreshSelectedPublicKey()
            }
        }
    }

    private func connect() {
        guard let endpoint else { return }
        let credential: Credential
        switch auth {
        case .password: credential = .password(password)
        case .key:
            guard let key else { return }
            credential = .privateKey(key.contents, passphrase: passphrase)
        case .savedKey:
            do {
                guard let selectedKeyID, let data = try SavedSSHKey.load(selectedKeyID) else { throw SessionError.keychain }
                credential = .savedKey(data, passphrase: savedPassphrase)
            } catch {
                notice = .error(error.localizedDescription)
                return
            }
        }
        attempt = .init(endpoint: endpoint, credential: credential,
                        fingerprint: UserDefaults.standard.string(forKey: endpoint.pinKey),
                        selectedKeyID: auth == .key ? nil : selectedKeyID)
    }

    private func selectHost(_ id: UUID?) {
        let profile = profiles.first { $0.id == id }
        selectedHostID = profile?.id
        savedHostID = profile?.id.uuidString ?? ""
        profileName = profile?.name ?? ""
        host = profile?.endpoint.host ?? ""
        port = profile.map { String($0.endpoint.port) } ?? "22"
        username = profile?.endpoint.username ?? ""
        password = ""
        passphrase = ""
        savedPassphrase = ""
        key = nil
        selectedKeyID = profile?.keyID
        auth = selectedKeyID == nil ? .password : .savedKey
        refreshSavedKeys()
    }

    private func saveProfile() {
        guard let endpoint else { return }
        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = SSHHostProfile(id: selectedHostID ?? UUID(),
                                     name: name.isEmpty ? "\(endpoint.username)@\(endpoint.address)" : name,
                                     endpoint: endpoint, keyID: auth == .key ? nil : selectedKeyID)
        var profiles = profiles
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        storeProfiles(profiles)
        selectedHostID = profile.id
        savedHostID = profile.id.uuidString
        profileName = profile.name
    }

    private func storeProfiles(_ profiles: [SSHHostProfile]) {
        if let data = try? JSONEncoder().encode(profiles) { savedHosts = data }
    }

    private func syncShareSettings() {
        try? ShareSettings.update(profiles: profiles, selectedHost: savedHostID)
    }

    private func refreshSavedKeys() {
        if let endpoint { try? SavedSSHKey.migrate(from: endpoint) }
        if let keys = try? SavedSSHKey.list() {
            savedKeys = keys
            if let selectedKeyID, !keys.contains(where: { $0.id == selectedKeyID }) {
                self.selectedKeyID = nil
                if auth == .savedKey { auth = .password }
            }
            if keys.isEmpty && auth == .savedKey { auth = .password }
            refreshSelectedPublicKey()
        }
    }

    private func refreshSelectedPublicKey() {
        selectedPublicKey = (try? selectedSavedKey?.publicKeyData()).map(RemoteKeyCommands.publicKeyLine)
    }

    private func saveImportedKey() {
        guard let key, !savingImportedKey else { return }
        let phrase = passphrase
        let credential = Credential.privateKey(key.contents, passphrase: phrase)
        savingImportedKey = true
        Task {
            defer { savingImportedKey = false }
            do {
                guard let identity = try await Task.detached(operation: { try credential.signingKey() }).value else {
                    throw SessionError.unsupportedKey
                }
                let saved = try await SavedSSHKey.save(identity, name: key.name, passphrase: phrase)
                refreshSavedKeys()
                if self.key?.contents == key.contents && passphrase == phrase {
                    selectedKeyID = saved.id
                    self.key = nil
                    passphrase = ""
                    auth = .savedKey
                }
            } catch {
                notice = .error("Could not save this Ed25519 key. Check its format and passphrase, then try again.")
            }
        }
    }

    private func finish(_ attempt: ConnectionAttempt, error: Error?) {
        guard self.attempt?.id == attempt.id else { return }
        self.attempt = nil
        savedPassphrase = ""
        if case .unknownHost(let fingerprint) = error as? SessionError {
            notice = .trust(attempt, fingerprint)
        } else if let error {
            notice = .error((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        } else {
            password = ""
            passphrase = ""
        }
    }

    private func importKey(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount: 65_537), data.count <= 65_536,
                  let contents = String(data: data, encoding: .utf8),
                  contents.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----")
            else {
                notice = .error("Choose an OpenSSH private key, not its .pub file.")
                return
            }
            key = (url.lastPathComponent, contents)
            passphrase = ""
        } catch {
            notice = .error("Could not read the selected key file.")
        }
    }
}

private struct KeyEditor: View {
    private struct EditableKey: Identifiable {
        let id = UUID()
        var binding: KeyBinding
    }

    private struct EditableLevel: Identifiable {
        let id = UUID()
        var name: String
        var keys: [EditableKey]
    }

    private struct Draft: Identifiable {
        let id = UUID()
        let level: Int
        let keyID: UUID?
        let key: KeyBinding
    }

    @Environment(\.dismiss) private var dismiss
    @State private var levels: [EditableLevel]
    @State private var prefixes: KeyPrefixes
    @State private var editingPrefix: PrefixKind?
    @State private var selected = 0
    @State private var draft: Draft?
    @State private var editMode: EditMode = .inactive
    @State private var reorderingLevels = false
    let save: ([KeyLevel], KeyPrefixes) -> Void

    init(levels: [KeyLevel], prefixes: KeyPrefixes, save: @escaping ([KeyLevel], KeyPrefixes) -> Void) {
        _levels = State(initialValue: levels.map { level in
            EditableLevel(name: level.name, keys: level.keys.map { EditableKey(binding: $0) })
        })
        _prefixes = State(initialValue: prefixes)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            List {
                if reorderingLevels {
                    levelOrderSection
                } else {
                    levelPickerSection
                    keysSection
                    Section {
                        ForEach(PrefixKind.allCases) { kind in
                            Button {
                                editingPrefix = kind
                            } label: {
                                LabeledContent(kind.title, value: prefixes[kind].displayName)
                            }
                            .disabled(editMode.isEditing)
                        }
                    } header: {
                        Text("Prefixes")
                    } footer: {
                        Text("Saved tmux and Vim steps use the current prefixes.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.editMode, $editMode)
            .navigationTitle("Keys")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save(levels.map { KeyLevel(name: $0.name, keys: $0.keys.map(\.binding)) }, prefixes)
                        dismiss()
                    }
                }
            }
            .sheet(item: $draft) { draft in
                KeyBindingEditor(key: draft.key, isNew: draft.keyID == nil) { key in
                    if let keyID = draft.keyID {
                        if let index = levels[draft.level].keys.firstIndex(where: { $0.id == keyID }) {
                            levels[draft.level].keys[index].binding = key
                        }
                    } else {
                        levels[draft.level].keys.append(.init(binding: key))
                    }
                } delete: {
                    levels[draft.level].keys.removeAll { $0.id == draft.keyID }
                }
            }
            .sheet(item: $editingPrefix) { kind in
                KeyBindingEditor(prefix: prefixes[kind], kind: kind) { prefixes[kind] = $0 }
            }
        }
    }

    private var levelPickerSection: some View {
        Section {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(levels.indices, id: \.self) { index in
                        Button {
                            editMode = .inactive
                            selected = index
                        } label: {
                            Text("\(index + 1)")
                                .frame(minWidth: 32, minHeight: 34)
                                .background(selected == index ? Color.accentColor.opacity(0.18) : .clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Level \(index + 1): \(levels[index].name)")
                        .accessibilityAddTraits(selected == index ? [.isSelected] : [])
                    }
                }
            }
            .accessibilityLabel("Level")
            TextField("Level name", text: $levels[selected].name)
            Button("Reorder levels") {
                withAnimation {
                    reorderingLevels = true
                    editMode = .active
                }
            }
        } footer: {
            Text("Swipe for extra keys. Tap a modifier for the next key, or double-tap to lock it.")
        }
    }

    private var keysSection: some View {
        Section {
            if levels[selected].keys.isEmpty { Text("No keys yet").foregroundStyle(.secondary) }
            ForEach(levels[selected].keys) { row in
                let key = row.binding
                Button {
                    guard !editMode.isEditing else { return }
                    draft = .init(level: selected, keyID: row.id, key: key)
                } label: {
                    HStack {
                        Text(key.displayLabel)
                        Spacer()
                        Text(key.preview()).lineLimit(1).foregroundStyle(.secondary)
                        if !editMode.isEditing {
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                    }
                }
                .tint(.primary)
            }
            .onDelete { levels[selected].keys.remove(atOffsets: $0) }
            .onMove { offsets, destination in
                levels[selected].keys.move(fromOffsets: offsets, toOffset: destination)
            }
            if !editMode.isEditing {
                Button("Add key", systemImage: "plus") {
                    draft = .init(level: selected, keyID: nil, key: .init(action: .text))
                }
            }
        } header: {
            HStack {
                Text("Keys")
                Spacer()
                if levels[selected].keys.count > 1 || editMode.isEditing {
                    Button(editMode.isEditing ? "Finish reordering" : "Reorder") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                    .textCase(nil)
                }
            }
        }
    }

    private var levelOrderSection: some View {
        Section("Level order") {
            ForEach(levels) { level in
                Text(level.name.isEmpty ? "Unnamed level" : level.name)
            }
            .onMove { offsets, destination in
                let selectedID = levels[selected].id
                levels.move(fromOffsets: offsets, toOffset: destination)
                selected = levels.firstIndex { $0.id == selectedID } ?? 0
            }
            Button("Finish reordering") {
                withAnimation {
                    editMode = .inactive
                    reorderingLevels = false
                }
            }
        }
    }
}

private struct KeyBindingEditor: View {
    private enum Purpose {
        case binding(isNew: Bool, save: (KeyBinding) -> Void, delete: () -> Void)
        case prefix(PrefixKind, save: (KeyStroke) -> Void)

        var title: String {
            switch self {
            case .binding(let isNew, _, _): isNew ? "Add key" : "Edit key"
            case .prefix(let kind, _): kind.title
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var strokes: [KeyStroke]
    @State private var returnToFirstLevel: Bool
    @State private var armed: KeyModifiers = []
    @State private var isTypingText = false
    @State private var typedText = ""
    private let purpose: Purpose

    private static let specialKeys: [KeyAction] = [
        .tab, .escape, .enter, .backspace, .left, .down, .up, .right, .home, .end,
        .pageUp, .pageDown, .insert, .delete,
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12
    ]

    init(key: KeyBinding, isNew: Bool, save: @escaping (KeyBinding) -> Void, delete: @escaping () -> Void) {
        _label = State(initialValue: key.label)
        _strokes = State(initialValue: isNew ? [] : key.keyStrokes)
        _returnToFirstLevel = State(initialValue: key.returnToFirstLevel == true)
        purpose = .binding(isNew: isNew, save: save, delete: delete)
    }

    init(prefix: KeyStroke, kind: PrefixKind, save: @escaping (KeyStroke) -> Void) {
        _label = State(initialValue: "")
        _strokes = State(initialValue: [prefix])
        _returnToFirstLevel = State(initialValue: false)
        purpose = .prefix(kind, save: save)
    }

    private var isPrefix: Bool {
        if case .prefix = purpose { return true }
        return false
    }

    private var canReturnToFirstLevel: Bool {
        guard let action = strokes.first?.action else { return false }
        return action != .arrows && action.modifier == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        KeyCaptureField(typedText: isTypingText ? $typedText : nil,
                                        record: record, submitText: addTypedText)
                        if isTypingText {
                            Button("Add", action: addTypedText)
                                .disabled(typedText.isEmpty)
                                .accessibilityLabel("Add typed text")
                            Button("Cancel typing", systemImage: "xmark.circle", action: closeTextEntry)
                                .labelStyle(.iconOnly)
                        } else if !isPrefix {
                            Button("Type text") { isTypingText = true }
                                .fixedSize()
                        }
                    }
                    .buttonStyle(.borderless)
                    Text(strokes.isEmpty ? "No keys recorded" : strokes.map(\.displayName).joined(separator: " → "))
                        .foregroundStyle(strokes.isEmpty ? .secondary : .primary)
                        .lineLimit(2)
                        .truncationMode(.head)
                        .accessibilityLabel("\(isPrefix ? "Recorded prefix" : "Recorded combo"): \(strokes.map(\.displayName).joined(separator: ", "))")
                    HStack {
                        Button("Undo last") { _ = strokes.popLast() }
                            .disabled(strokes.isEmpty || isTypingText)
                        Spacer()
                        Button(isPrefix ? "Clear prefix" : "Clear combo", role: .destructive) {
                            strokes.removeAll()
                            armed = []
                        }
                        .disabled(isTypingText || strokes.isEmpty && armed.isEmpty)
                    }
                    .buttonStyle(.borderless)
                    HStack {
                        modifierButton("Ctrl", flag: .control)
                        modifierButton("Alt", flag: .alt)
                        modifierButton("Shift", flag: .shift)
                    }
                    .disabled(isTypingText)
                    ScrollView(.horizontal) {
                        HStack {
                            if !isPrefix {
                                ForEach(PrefixKind.allCases) { kind in
                                    Button(kind.rawValue) { appendStroke(.init(action: kind.action)) }
                                        .buttonStyle(.bordered)
                                        .accessibilityLabel("Insert \(kind.title)")
                                }
                            }
                            ForEach(Self.specialKeys, id: \.self) { action in
                                Button(action.rawValue) { record(.init(action: action)) }
                                    .buttonStyle(.bordered)
                                    .accessibilityLabel(action.title)
                            }
                            .disabled(isTypingText)
                        }
                    }
                } header: {
                    Text(isPrefix ? "Record one key or chord" : "Record keys")
                } footer: {
                    Text(isPrefix
                         ? "A new key or chord replaces the current prefix. On the iPhone keyboard, tap a modifier before typing its key."
                         : "Press keys in order. On the iPhone keyboard, tap a modifier before typing its key. Swipe for more special keys.")
                }
                if case .binding(let isNew, _, let delete) = purpose {
                    Section {
                        TextField("Button name (optional)", text: $label)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("Return to first level after tap", isOn: $returnToFirstLevel)
                            .disabled(!canReturnToFirstLevel)
                    }
                    Section("Special buttons") {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach([KeyAction.arrows, .control, .alt, .shift], id: \.self) { action in
                                    Button(action == .arrows ? "Arrow pad" : "\(action.title) latch") {
                                        strokes = [.init(action: action)]
                                        armed = []
                                    }
                                    .disabled(isTypingText)
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                    if !isNew {
                        Button("Delete key", role: .destructive) {
                            delete()
                            dismiss()
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.never)
            .navigationTitle(purpose.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        switch purpose {
                        case .binding(_, let save, _):
                            var binding = KeyBinding.recorded(strokes, label: label)
                            binding.returnToFirstLevel = canReturnToFirstLevel && returnToFirstLevel ? true : nil
                            save(binding)
                        case .prefix(_, let save):
                            guard let prefix = strokes.first else { return }
                            save(prefix)
                        }
                        dismiss()
                    }
                    .disabled(strokes.isEmpty || isTypingText)
                }
            }
        }
    }

    private func addTypedText() {
        guard !typedText.isEmpty else { return }
        armed = []
        appendStroke(.init(text: typedText))
        closeTextEntry()
    }

    private func closeTextEntry() {
        typedText = ""
        isTypingText = false
    }

    private func record(_ stroke: KeyStroke) {
        var stroke = stroke
        stroke.modifiers.formUnion(armed)
        armed = []
        appendStroke(stroke)
    }

    private func appendStroke(_ stroke: KeyStroke) {
        if isPrefix {
            if PrefixKind.isValid(stroke) { strokes = [stroke] }
            return
        }
        if let action = strokes.first?.action, action == .arrows || action.modifier != nil {
            strokes.removeAll()
        }
        strokes.append(stroke)
    }

    private func modifierButton(_ title: String, flag: KeyModifiers) -> some View {
        Button {
            if armed.contains(flag) { armed.remove(flag) }
            else { armed.insert(flag) }
        } label: {
            Text(title)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(armed.contains(flag) ? Color.accentColor.opacity(0.18) : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(armed.contains(flag) ? [.isSelected] : [])
    }
}

private struct KeyCaptureField: UIViewRepresentable {
    let typedText: Binding<String>?
    let record: (KeyStroke) -> Void
    let submitText: () -> Void

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = field
        field.addTarget(field, action: #selector(Field.updateText), for: .editingChanged)
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        let isTyping = typedText != nil
        let modeChanged = field.isTyping != isTyping
        field.typedText = typedText
        field.record = record
        field.submitText = submitText
        field.placeholder = isTyping ? "Text to send" : "Tap here and press keys"
        field.accessibilityLabel = isTyping ? "Text to send" : "Record key presses"
        if modeChanged {
            field.text = typedText?.wrappedValue ?? ""
            field.returnKeyType = isTyping ? .done : .default
            if field.isFirstResponder {
                field.reloadInputViews()
            } else {
                field.becomeFirstResponder()
            }
        }
    }

    final class Field: UITextField, UITextFieldDelegate {
        var typedText: Binding<String>?
        var record: ((KeyStroke) -> Void)?
        var submitText: (() -> Void)?
        var isTyping: Bool { typedText != nil }
        private var focusedOnce = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !focusedOnce else { return }
            focusedOnce = true
            DispatchQueue.main.async { [weak self] in
                _ = self?.becomeFirstResponder()
            }
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString string: String) -> Bool {
            if isTyping { return true }
            if !string.isEmpty { record?(.init(text: string)) }
            return false
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if isTyping { submitText?() }
            else { record?(.init(action: .enter)) }
            return false
        }

        @objc func updateText() { typedText?.wrappedValue = text ?? "" }

        override func deleteBackward() {
            if isTyping { super.deleteBackward() }
            else { record?(.init(action: .backspace)) }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if isTyping {
                super.pressesBegan(presses, with: event)
                return
            }
            let unhandled = presses.filter { press in
                guard let key = press.key, let stroke = Self.stroke(for: key) else { return true }
                record?(stroke)
                return false
            }
            if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
        }

        private static func stroke(for key: UIKey) -> KeyStroke? {
            guard !key.modifierFlags.contains(.command) else { return nil }
            var modifiers: KeyModifiers = []
            if key.modifierFlags.contains(.control) { modifiers.insert(.control) }
            if key.modifierFlags.contains(.alternate) { modifiers.insert(.alt) }
            if key.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            let action: KeyAction
            switch key.keyCode {
            case .keyboardReturnOrEnter, .keypadEnter: action = .enter
            case .keyboardTab: action = .tab
            case .keyboardEscape: action = .escape
            case .keyboardDeleteOrBackspace: action = .backspace
            case .keyboardDeleteForward: action = .delete
            case .keyboardInsert: action = .insert
            case .keyboardHome: action = .home
            case .keyboardEnd: action = .end
            case .keyboardPageUp: action = .pageUp
            case .keyboardPageDown: action = .pageDown
            case .keyboardUpArrow: action = .up
            case .keyboardDownArrow: action = .down
            case .keyboardLeftArrow: action = .left
            case .keyboardRightArrow: action = .right
            case .keyboardF1: action = .f1
            case .keyboardF2: action = .f2
            case .keyboardF3: action = .f3
            case .keyboardF4: action = .f4
            case .keyboardF5: action = .f5
            case .keyboardF6: action = .f6
            case .keyboardF7: action = .f7
            case .keyboardF8: action = .f8
            case .keyboardF9: action = .f9
            case .keyboardF10: action = .f10
            case .keyboardF11: action = .f11
            case .keyboardF12: action = .f12
            default:
                guard !modifiers.intersection([.control, .alt]).isEmpty else { return nil }
                let text = key.charactersIgnoringModifiers
                guard !text.isEmpty else { return nil }
                return .init(text: modifiers.contains(.shift) ? text.lowercased() : text, modifiers: modifiers)
            }
            return .init(action: action, modifiers: modifiers)
        }
    }
}
