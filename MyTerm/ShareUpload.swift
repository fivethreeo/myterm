import AppIntents
import Citadel
import Foundation
import SwiftUI

struct UploadSharedFile: AppIntent {
    static var title: LocalizedStringResource = "Upload File with MyTerm"
    static var description = IntentDescription("Send a shared file to a saved SSH host.")
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    @available(iOS, introduced: 16.0, deprecated: 26.0)
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "File") var file: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        try await SharedUploads.shared.receive(file)
        return .result()
    }
}

private enum UploadInputError: LocalizedError {
    case invalidFile
    case uploadPending

    var errorDescription: String? {
        switch self {
        case .invalidFile: "Share a regular file, not a folder or link."
        case .uploadPending: "Finish or close the current upload in MyTerm before sharing another file."
        }
    }
}

final class SharedUploadFile: Identifiable, Sendable {
    let filename: String
    let url: URL
    var id: URL { url }

    init(_ file: IntentFile) throws {
        let name = file.filename
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw UploadInputError.invalidFile
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("myterm-upload-\(UUID())")
        if let source = file.fileURL {
            guard source.isFileURL else { throw UploadInputError.invalidFile }
            let accessed = source.startAccessingSecurityScopedResource()
            defer { if accessed { source.stopAccessingSecurityScopedResource() } }
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw UploadInputError.invalidFile
            }
            do {
                try FileManager.default.copyItem(at: source, to: target)
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
        } else {
            try file.data.write(to: target, options: .atomic)
        }
        url = target
        filename = name
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

@MainActor
final class SharedUploads: ObservableObject {
    static let shared = SharedUploads()
    @Published var pending: SharedUploadFile?
    private var receiving = false

    func receive(_ file: IntentFile) async throws {
        guard !receiving, pending == nil else { throw UploadInputError.uploadPending }
        receiving = true
        defer { receiving = false }
        let staged = try await Task.detached { try SharedUploadFile(file) }.value
        try Task.checkCancellation()
        pending = staged
    }
}

struct SharedUploadView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("sshHosts") private var savedHosts = Data()
    @AppStorage("selectedSSHHost") private var selectedSSHHost = ""
    @State private var hostID: UUID?
    @State private var directory = "Uploads"
    @State private var key: SavedSSHKey?
    @State private var secret = ""
    @State private var uploadTask: Task<Void, Never>?
    @State private var result: String?
    @State private var failure: String?

    let file: SharedUploadFile

    private var profiles: [SSHHostProfile] {
        (try? JSONDecoder().decode([SSHHostProfile].self, from: savedHosts)) ?? []
    }

    private var profile: SSHHostProfile? { profiles.first { $0.id == hostID } }
    private var uploading: Bool { uploadTask != nil }
    private var fingerprint: String? {
        profile.flatMap { UserDefaults.standard.string(forKey: $0.endpoint.pinKey) }
    }

    private var components: [String]? {
        let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        let relative = trimmed.hasPrefix("~/") ? String(trimmed.dropFirst(2)) : trimmed
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix("~") && !$0.contains("\0") })
        else { return nil }
        return parts
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("File") { Text(file.filename) }
                if let result {
                    Section("Uploaded") { Text(result) }
                } else if profiles.isEmpty {
                    Section { Text("Save and connect to an SSH host in MyTerm, then share the file again.") }
                } else {
                    Section("Destination") {
                        Picker("Saved host", selection: $hostID) {
                            Text("Choose a host").tag(nil as UUID?)
                            ForEach(profiles) { Text($0.name).tag(Optional($0.id)) }
                        }
                        if let profile {
                            Text("\(profile.endpoint.username)@\(profile.endpoint.address)")
                        }
                        TextField("Directory in ~", text: $directory)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if components == nil { Text("Enter a directory inside the remote home folder.") }
                    }
                    .disabled(uploading)
                    if let profile {
                        Section("Authentication") {
                            if fingerprint == nil {
                                Text("Connect to this host in MyTerm and verify its host key before uploading.")
                            } else if profile.keyID == nil {
                                SecureField("SSH password", text: $secret)
                                    .textContentType(.password)
                            } else if let key {
                                Text(key.name)
                                if key.requiresPassphrase { SecureField("Key passphrase", text: $secret) }
                            } else {
                                Text("The saved key is unavailable. Update this host’s key in MyTerm.")
                            }
                            .disabled(uploading)
                        }
                    }
                    Section {
                        if uploading {
                            ProgressView("Uploading…")
                            Button("Cancel Upload") { uploadTask?.cancel() }
                        } else {
                            Button("Upload", action: upload)
                                .disabled(profile == nil || fingerprint == nil || components == nil ||
                                          (profile?.keyID != nil && key == nil) ||
                                          ((key == nil || key?.requiresPassphrase == true) && secret.isEmpty))
                        }
                        if let failure { Text(failure) }
                    }
                }
            }
            .navigationTitle("Upload File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Close" : "Done") { dismiss() }
                        .disabled(uploading)
                }
            }
        }
        .interactiveDismissDisabled(uploading)
        .onAppear {
            hostID = profiles.first { $0.id.uuidString == selectedSSHHost }?.id ?? profiles.first?.id
        }
        .onChange(of: hostID, initial: true) { _, _ in
            if let id = profile?.keyID {
                key = (try? SavedSSHKey.list())?.first { $0.id == id }
            } else {
                key = nil
            }
            secret = ""
            failure = nil
        }
    }

    private func upload() {
        guard !uploading, let profile, let fingerprint, let components else { return }
        let credential: Credential
        do {
            if let keyID = profile.keyID {
                guard let data = try SavedSSHKey.load(keyID) else { throw SessionError.keychain }
                credential = .savedKey(data, passphrase: secret)
            } else {
                credential = .password(secret)
            }
        } catch {
            failure = error.localizedDescription
            return
        }
        failure = nil
        uploadTask = Task {
            defer { uploadTask = nil }
            do {
                try await SSHSession.upload(file.url, filename: file.filename, directory: components,
                                            endpoint: profile.endpoint, credential: credential,
                                            fingerprint: fingerprint)
                secret = ""
                result = "~/\(components.joined(separator: "/"))/\(file.filename)"
            } catch let status as SFTPMessage.Status {
                failure = Task.isCancelled ? "Upload canceled." :
                    (status.message.isEmpty ? status.errorCode.debugDescription : status.message)
            } catch {
                failure = Task.isCancelled ? "Upload canceled." : error.localizedDescription
            }
        }
    }
}
