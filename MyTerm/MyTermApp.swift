import SwiftUI
import UniformTypeIdentifiers

@main
struct MyTermApp: App {
    var body: some Scene {
        WindowGroup { ConnectionView() }
    }
}

private struct ConnectionView: View {
    private enum Auth: String, CaseIterable {
        case password = "Password"
        case key = "Private key"
    }

    private enum Notice: Identifiable {
        case trust(ConnectionAttempt, String)
        case forget(Endpoint)
        case error(String)

        var id: String {
            switch self {
            case .trust: "trust"
            case .forget: "forget"
            case .error: "error"
            }
        }
    }

    @AppStorage("host") private var host = ""
    @AppStorage("username") private var username = ""
    @AppStorage("port") private var port = "22"
    @AppStorage("keyLevels") private var savedLevels = Data()
    @State private var auth = Auth.password
    @State private var password = ""
    @State private var passphrase = ""
    @State private var key: (name: String, contents: String)?
    @State private var attempt: ConnectionAttempt?
    @State private var notice: Notice?
    @State private var showImporter = false
    @State private var showKeyEditor = false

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
                               editKeys: { showKeyEditor = true },
                               finished: { finish(attempt, error: $0) })
                    .id(attempt.id)
                    .ignoresSafeArea()
                    .preferredColorScheme(.dark)
            } else {
                connectionForm
            }
        }
        .sheet(isPresented: $showKeyEditor) {
            KeyEditor(levels: KeyLevel.decode(savedLevels)) { levels in
                if let data = try? JSONEncoder().encode(levels) { savedLevels = data }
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
                          self.attempt = .init(endpoint: attempt.endpoint, credential: attempt.credential,
                                               fingerprint: fingerprint)
                      },
                      secondaryButton: .cancel())
            case .forget(let endpoint):
                Alert(title: Text("Forget trusted key?"),
                      message: Text("Verify the new fingerprint before trusting \(endpoint.address) again."),
                      primaryButton: .destructive(Text("Forget")) {
                          UserDefaults.standard.removeObject(forKey: endpoint.pinKey)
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
                Section("Server") {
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
                }
                Section("Authentication") {
                    Picker("Method", selection: $auth) {
                        ForEach(Auth.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if auth == .password {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                    } else {
                        Button(key?.name ?? "Choose OpenSSH Ed25519 key…") { showImporter = true }
                        SecureField("Passphrase (if encrypted)", text: $passphrase)
                    }
                }
                Section {
                    Button("Connect", action: connect)
                        .fontWeight(.semibold)
                        .disabled(endpoint == nil || (auth == .key && key == nil))
                    if let endpoint, UserDefaults.standard.string(forKey: endpoint.pinKey) != nil {
                        Button("Forget trusted host key", role: .destructive) { notice = .forget(endpoint) }
                    }
                }
            }
            .navigationTitle("SSH")
            .toolbar { Button("Keys") { showKeyEditor = true } }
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
        }
        attempt = .init(endpoint: endpoint, credential: credential,
                        fingerprint: UserDefaults.standard.string(forKey: endpoint.pinKey))
    }

    private func finish(_ attempt: ConnectionAttempt, error: Error?) {
        guard self.attempt?.id == attempt.id else { return }
        self.attempt = nil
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
    private struct Draft: Identifiable {
        let id = UUID()
        let level: Int
        let slot: Int?
        let key: KeyBinding
    }

    @Environment(\.dismiss) private var dismiss
    @State var levels: [KeyLevel]
    @State private var selected = 0
    @State private var draft: Draft?
    let save: ([KeyLevel]) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Level", selection: $selected) {
                        ForEach(levels.indices, id: \.self) { index in
                            Text("\(index + 1)  \(levels[index].name)").tag(index)
                        }
                    }
                    TextField("Level name", text: $levels[selected].name)
                } footer: {
                    Text("Swipe for extra keys. Tap a modifier for the next key, or double-tap to lock it.")
                }
                Section("Keys") {
                    if levels[selected].keys.isEmpty { Text("No keys yet").foregroundStyle(.secondary) }
                    ForEach(levels[selected].keys.indices, id: \.self) { slot in
                        let key = levels[selected].keys[slot]
                        Button {
                            draft = .init(level: selected, slot: slot, key: key)
                        } label: {
                            HStack {
                                Text(key.displayLabel)
                                Spacer()
                                Text(key.action.title).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                    }
                    .onDelete { levels[selected].keys.remove(atOffsets: $0) }
                    Button("Add key", systemImage: "plus") {
                        draft = .init(level: selected, slot: nil, key: .init(action: .text))
                    }
                }
            }
            .navigationTitle("Keys")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save(levels)
                        dismiss()
                    }
                }
            }
            .sheet(item: $draft) { draft in
                KeyBindingEditor(key: draft.key, isNew: draft.slot == nil) { key in
                    if let slot = draft.slot { levels[draft.level].keys[slot] = key }
                    else { levels[draft.level].keys.append(key) }
                } delete: {
                    if let slot = draft.slot { levels[draft.level].keys.remove(at: slot) }
                }
            }
        }
    }
}

private struct KeyBindingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var key: KeyBinding
    @State private var strokes: [KeyStroke]
    let isNew: Bool
    let save: (KeyBinding) -> Void
    let delete: () -> Void

    init(key: KeyBinding, isNew: Bool, save: @escaping (KeyBinding) -> Void, delete: @escaping () -> Void) {
        _key = State(initialValue: key)
        _strokes = State(initialValue: key.strokes ?? [.init()])
        self.isNew = isNew
        self.save = save
        self.delete = delete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Label (optional)", text: $key.label)
                    Picker("Action", selection: $key.action) {
                        ForEach(KeyAction.allCases, id: \.self) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    if key.action == .text {
                        keyTextField("Text to send", text: $key.text)
                    }
                }
                if key.action == .combo {
                    ForEach(strokes.indices, id: \.self) { index in
                        Section("Step \(index + 1)") {
                            Picker("Key", selection: $strokes[index].action) {
                                ForEach(KeyAction.strokeActions, id: \.self) { action in
                                    Text(action.title).tag(action)
                                }
                            }
                            if strokes[index].action == .text {
                                keyTextField("Text or character", text: $strokes[index].text)
                            }
                            Toggle("Ctrl", isOn: modifier(.control, step: index))
                            Toggle("Alt", isOn: modifier(.alt, step: index))
                            Toggle("Shift", isOn: modifier(.shift, step: index))
                            if strokes.count > 1 {
                                Button("Remove step", role: .destructive) { strokes.remove(at: index) }
                            }
                        }
                    }
                    Button("Add step", systemImage: "plus") { strokes.append(.init()) }
                }
                if !isNew {
                    Button("Delete key", role: .destructive) {
                        delete()
                        dismiss()
                    }
                }
            }
            .navigationTitle(isNew ? "Add key" : "Edit key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        key.strokes = key.action == .combo ? strokes : nil
                        save(key)
                        dismiss()
                    }
                    .disabled(key.action == .text && key.text.isEmpty
                              || key.action == .combo && strokes.contains { $0.action == .text && $0.text.isEmpty })
                }
            }
        }
    }

    private func keyTextField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private func modifier(_ flag: KeyModifiers, step: Int) -> Binding<Bool> {
        Binding {
            strokes.indices.contains(step) && strokes[step].modifiers.contains(flag)
        } set: { enabled in
            guard strokes.indices.contains(step) else { return }
            if enabled { strokes[step].modifiers.insert(flag) }
            else { strokes[step].modifiers.remove(flag) }
        }
    }
}
