import Citadel
import Foundation
import SwiftUI

enum UploadInputError: LocalizedError {
    case invalidFile

    var errorDescription: String? {
        switch self {
        case .invalidFile: "Share a regular file, not a folder or link."
        }
    }
}

final class SharedUploadFile: Sendable {
    let filename: String
    let url: URL

    init(source: URL) throws {
        let name = source.lastPathComponent
        guard source.isFileURL, !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
              })
        else {
            throw UploadInputError.invalidFile
        }
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw UploadInputError.invalidFile }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("myterm-upload-\(UUID())")
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        url = target
        filename = name
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

struct SharedUploadView: View {
    @State private var hostID: UUID?
    @State private var directory = "Uploads"
    @State private var key: SavedSSHKey?
    @State private var secret = ""
    @State private var uploadTask: Task<Void, Never>?
    @State private var result: String?
    @State private var failure: String?

    let file: SharedUploadFile
    let settings: ShareSettings?
    let close: () -> Void

    private var profiles: [SSHHostProfile] { settings?.profiles ?? [] }
    private var profile: SSHHostProfile? { profiles.first { $0.id == hostID } }
    private var uploading: Bool { uploadTask != nil }
    private var fingerprint: String? {
        profile.flatMap { settings?.fingerprints[$0.endpoint.pinKey] }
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
                    Section {
                        if ShareSettings.group == nil {
                            Text("Shared settings are unavailable. Install MyTerm with its Share extension and App Group enabled.")
                        } else {
                            Text("Open MyTerm, save and connect to an SSH host, then share the file again.")
                        }
                    }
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
                    Button(result == nil ? "Close" : "Done", action: close)
                        .disabled(uploading)
                }
            }
        }
        .interactiveDismissDisabled(uploading)
        .onAppear {
            hostID = profiles.first { $0.id.uuidString == settings?.selectedHost }?.id ?? profiles.first?.id
        }
        .onChange(of: hostID, initial: true) { _, _ in
            if let id = profile?.keyID, let group = ShareSettings.group {
                key = (try? SavedSSHKey.list(sharingGroup: group))?.first { $0.id == id }
            } else {
                key = nil
            }
            secret = ""
            failure = nil
        }
        .onDisappear { uploadTask?.cancel() }
    }

    private func upload() {
        guard !uploading, let profile, let fingerprint, let components else { return }
        let credential: Credential
        do {
            if let keyID = profile.keyID {
                guard let group = ShareSettings.group,
                      let data = try SavedSSHKey.load(keyID, sharingGroup: group)
                else { throw SessionError.keychain }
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
