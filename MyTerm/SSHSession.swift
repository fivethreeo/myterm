import Citadel
import Crypto
import Foundation
import NIOCore
import NIOSSH
import Security

struct Endpoint: Hashable, Codable, Sendable {
    let host: String
    let port: Int
    let username: String

    var address: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
    var pinKey: String { "knownHost.\(address.lowercased())" }
}

struct SSHHostProfile: Identifiable, Codable {
    let id: UUID
    var name: String
    var endpoint: Endpoint
    var keyID: UUID?
}

enum Credential: Sendable {
    case password(String)
    case privateKey(String, passphrase: String)
    case savedKey(Data, passphrase: String)

    func authentication(username: String) throws -> @Sendable () -> SSHAuthenticationMethod {
        switch self {
        case .password(let password):
            return { .passwordBased(username: username, password: password) }
        case .privateKey, .savedKey:
            guard let identity = try signingKey() else { throw SessionError.unsupportedKey }
            return { .ed25519(username: username, privateKey: identity) }
        }
    }

    func signingKey() throws -> Curve25519.Signing.PrivateKey? {
        switch self {
        case .password: return nil
        case .privateKey(let key, let passphrase):
            let key = key.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let decryptionKey = passphrase.isEmpty ? nil : Data(passphrase.utf8)
            guard try SSHKeyDetection.detectPrivateKeyType(from: key) == .ed25519 else {
                throw SessionError.unsupportedKey
            }
            return try Curve25519.Signing.PrivateKey(sshEd25519: key, decryptionKey: decryptionKey)
        case .savedKey(let stored, let passphrase):
            return try Curve25519.Signing.PrivateKey(rawRepresentation: SSHKeyProtection.unlock(stored, passphrase: passphrase))
        }
    }
}

enum SessionError: LocalizedError {
    case unknownHost(String)
    case changedHost(expected: String, received: String)
    case invalidHostKey
    case unsupportedKey
    case keychain
    case keySetupDisconnected
    case remoteKeyGeneration
    case remoteKeyAuthorization
    case uploadOutsideHome
    case uploadFileExists
    case downloadDisconnected
    case downloadNotRegularFile

    var errorDescription: String? {
        switch self {
        case .unknownHost(let fingerprint): "Unverified host key: \(fingerprint)"
        case .changedHost(let expected, let received):
            "The saved host key does not match. No credentials were sent.\n\nSaved: \(expected)\nReceived: \(received)"
        case .invalidHostKey: "The server did not present a valid SSH host key."
        case .unsupportedKey: "Import an OpenSSH Ed25519 private key."
        case .keychain: "MyTerm could not access the saved key in the iPhone Keychain."
        case .keySetupDisconnected: "Connect to the server before setting up an SSH key."
        case .remoteKeyGeneration: "The server did not return a valid Ed25519 key. Check that ssh-keygen and SSH command execution are available."
        case .remoteKeyAuthorization: "MyTerm could not confirm an update to ~/.ssh/authorized_keys."
        case .uploadOutsideHome: "Choose an upload directory inside your remote home directory."
        case .uploadFileExists: "A file with that name already exists in the upload directory. Nothing was overwritten."
        case .downloadDisconnected: "The SSH session has ended."
        case .downloadNotRegularFile: "Only regular files can be downloaded."
        }
    }
}

struct SavedSSHKey: Identifiable {
    let id: UUID
    let name: String
    let requiresPassphrase: Bool
    private let publicKey: Data?

    private static let service = "io.github.fivethreeo.myterm.shared-ssh-key"

    private static func query(_ id: UUID? = nil, sharingGroup: String? = nil) -> [String: Any] {
        var attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                         kSecAttrService as String: service]
        if let id { attributes[kSecAttrAccount as String] = id.uuidString }
        if let sharingGroup {
            attributes[kSecAttrAccessGroup as String] = sharingGroup
            attributes[kSecAttrService as String] = service + ".share"
        }
        return attributes
    }

    static func list(sharingGroup: String? = nil) throws -> [Self] {
        var attributes = query(sharingGroup: sharingGroup)
        attributes[kSecReturnAttributes as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else { throw SessionError.keychain }
        return rows.compactMap { row -> Self? in
            guard let account = row[kSecAttrAccount as String] as? String, let id = UUID(uuidString: account),
                  let name = row[kSecAttrLabel as String] as? String else { return nil }
            let metadata = row[kSecAttrGeneric as String] as? Data
            return .init(id: id, name: name, requiresPassphrase: metadata?.first == 1,
                         publicKey: metadata.flatMap { $0.count == 33 ? Data($0.dropFirst()) : nil })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func load(_ id: UUID, sharingGroup: String? = nil) throws -> Data? {
        var attributes = query(id, sharingGroup: sharingGroup)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let key = result as? Data else { throw SessionError.keychain }
        return key
    }

    func publicKeyData() throws -> Data? {
        if let publicKey { return publicKey }
        guard let stored = try Self.load(id) else { return nil }
        return try Credential.savedKey(stored, passphrase: "").signingKey()?.publicKey.rawRepresentation
    }

    static func save(_ identity: Curve25519.Signing.PrivateKey, name: String, passphrase: String) async throws -> Self {
        let publicKey = identity.publicKey.rawRepresentation
        let rawKey = identity.rawRepresentation
        let stored = try await Task.detached {
            try SSHKeyProtection.protect(rawKey, passphrase: passphrase)
        }.value
        try Task.checkCancellation()
        let protected = !passphrase.isEmpty
        let saved = Self(id: UUID(), name: name, requiresPassphrase: protected, publicKey: publicKey)
        var attributes = query(saved.id)
        attributes[kSecAttrLabel as String] = name
        attributes[kSecAttrGeneric as String] = Data([protected ? 1 : 0]) + publicKey
        attributes[kSecValueData as String] = stored
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw SessionError.keychain }
        return saved
    }

    static func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SessionError.keychain }
    }

    static func syncForSharing(_ ids: Set<UUID>, group: String) throws {
        let shared = try list(sharingGroup: group)
        for key in shared where !ids.contains(key.id) {
            let status = SecItemDelete(query(key.id, sharingGroup: group) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw SessionError.keychain }
        }
        let missing = ids.subtracting(shared.map(\.id))
        guard !missing.isEmpty else { return }
        for key in try list() where missing.contains(key.id) {
            guard let data = try load(key.id) else { continue }
            var attributes = query(key.id, sharingGroup: group)
            attributes[kSecAttrLabel as String] = key.name
            attributes[kSecAttrGeneric as String] = Data([key.requiresPassphrase ? 1 : 0]) + (key.publicKey ?? Data())
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(attributes as CFDictionary, nil)
            guard status == errSecSuccess || status == errSecDuplicateItem else { throw SessionError.keychain }
        }
    }

    static func migrate(from endpoint: Endpoint) throws {
        let legacy: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "io.github.fivethreeo.myterm.ssh-key",
                                    kSecAttrAccount as String: "\(endpoint.username)\n\(endpoint.address.lowercased())"]
        let updates: [String: Any] = [kSecAttrService as String: service,
                                     kSecAttrAccount as String: UUID().uuidString,
                                     kSecAttrLabel as String: "\(endpoint.username)@\(endpoint.address)"]
        let status = SecItemUpdate(legacy as CFDictionary, updates as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SessionError.keychain }
    }
}

private final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let expected: String?
    private let lock = NSLock()
    private var rejection: SessionError?

    init(expected: String?) { self.expected = expected }

    var failure: SessionError? { lock.withLock { rejection } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let encoded = String(openSSHPublicKey: hostKey).split(separator: " ").dropFirst().first
        guard let encoded, let rawKey = Data(base64Encoded: String(encoded)) else {
            lock.withLock { rejection = .invalidHostKey }
            validationCompletePromise.fail(SessionError.invalidHostKey)
            return
        }
        let digest = Data(SHA256.hash(data: rawKey)).base64EncodedString()
        let fingerprint = "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
        guard fingerprint == expected else {
            let error = expected.map { SessionError.changedHost(expected: $0, received: fingerprint) }
                ?? .unknownHost(fingerprint)
            lock.withLock { rejection = error }
            validationCompletePromise.fail(error)
            return
        }
        validationCompletePromise.succeed(())
    }
}

struct TerminalSize: Equatable {
    let cols: Int
    let rows: Int
}

@MainActor
final class SSHSession {
    private enum Input {
        case bytes([[UInt8]])
        case resize(TerminalSize)
    }

    private let input = AsyncStream<Input>.makeStream()
    private var client: SSHClient?
    private var size = TerminalSize(cols: 90, rows: 24)
    private var writable = false
    private var stopped = false

    func send(_ bytes: ArraySlice<UInt8>) {
        guard writable, !bytes.isEmpty else { return }
        input.continuation.yield(.bytes([Array(bytes)]))
    }

    func send(_ batches: [String]) {
        guard writable, !batches.isEmpty else { return }
        input.continuation.yield(.bytes(batches.map { Array($0.utf8) }))
    }

    func resize(_ newSize: TerminalSize) {
        guard newSize.cols > 0, newSize.rows > 0, newSize != size else { return }
        size = newSize
        if writable { input.continuation.yield(.resize(newSize)) }
    }

    func generateKey() async throws -> Curve25519.Signing.PrivateKey {
        guard let client, writable else { throw SessionError.keySetupDisconnected }
        let identity: Curve25519.Signing.PrivateKey
        do {
            let result = try await Self.runKeyCommand(RemoteKeyCommands.generate, on: client, limit: 8192)
            let key = result.trimmingCharacters(in: .newlines)
            guard key.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n"),
                  key.hasSuffix("\n-----END OPENSSH PRIVATE KEY-----"),
                  try SSHKeyDetection.detectPrivateKeyType(from: key) == .ed25519 else {
                throw SessionError.remoteKeyGeneration
            }
            identity = try Curve25519.Signing.PrivateKey(sshEd25519: key, decryptionKey: nil)
        } catch {
            try Task.checkCancellation()
            throw SessionError.remoteKeyGeneration
        }
        try Task.checkCancellation()
        return identity
    }

    func authorizePublicKey(_ publicKey: Data) async throws -> Bool {
        guard let client, writable else { throw SessionError.keySetupDisconnected }
        do {
            switch try await Self.runKeyCommand(RemoteKeyCommands.authorize(ed25519PublicKey: publicKey),
                                                on: client, limit: 1024) {
            case "installed\n": return true
            case "present\n": return false
            default: throw SessionError.remoteKeyAuthorization
            }
        } catch {
            try Task.checkCancellation()
            throw SessionError.remoteKeyAuthorization
        }
    }

    private static func runKeyCommand(_ command: String, on client: SSHClient, limit: Int) async throws -> String {
        var output = ByteBuffer()
        var received = 0
        var completed = false
        do {
            try await client.withExec(command) { inbound, _ in
                for try await event in inbound {
                    switch event {
                    case .stdout(let buffer), .stderr(let buffer):
                        received += buffer.readableBytes
                        guard received <= limit else { throw SessionError.remoteKeyGeneration }
                    }
                    if case .stdout(let buffer) = event { output.writeImmutableBuffer(buffer) }
                }
                completed = true
            }
        } catch ChannelError.alreadyClosed where completed {
            // The server can close the exec channel before Citadel's cleanup runs.
        }
        try Task.checkCancellation()
        return String(buffer: output)
    }

    func stop() {
        stopped = true
        writable = false
        input.continuation.finish()
        if let client { Task { try? await client.close() } }
    }

    private nonisolated static func connect(endpoint: Endpoint, credential: Credential,
                                            fingerprint: String?) async throws -> SSHClient {
        try Task.checkCancellation()
        let authentication = try await Task.detached {
            try credential.authentication(username: endpoint.username)
        }.value
        try Task.checkCancellation()
        let validator = HostKeyCheck(expected: fingerprint)
        var settings = SSHClientSettings(host: endpoint.host, port: endpoint.port,
                                         authenticationMethod: authentication,
                                         hostKeyValidator: .custom(validator))
        settings.connectTimeout = .seconds(10)

        do {
            return try await SSHClient.connect(to: settings)
        } catch {
            if let failure = validator.failure { throw failure }
            throw error
        }
    }

    nonisolated static func upload(_ file: URL, filename: String, directory: [String],
                                   endpoint: Endpoint, credential: Credential, fingerprint: String) async throws {
        let client = try await connect(endpoint: endpoint, credential: credential, fingerprint: fingerprint)
        do {
            try Task.checkCancellation()
            let sftp = try await client.openSFTP()
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await transfer(file, filename: filename, directory: directory, on: sftp)
            } onCancel: {
                Task { try? await sftp.close() }
            }
        } catch {
            try? await client.close()
            throw error
        }
        try? await client.close()
    }

    private nonisolated static func transfer(_ file: URL, filename: String, directory: [String],
                                            on sftp: SFTPClient) async throws {
        let home = try await sftp.getRealPath(atPath: ".")
        let homePrefix = home.hasSuffix("/") ? home : home + "/"
        var folder = home
        for component in directory {
            let path = (folder.hasSuffix("/") ? folder : folder + "/") + component
            if try await exists(path, on: sftp) == false {
                var attributes = SFTPFileAttributes()
                attributes.permissions = 0o700
                try await sftp.createDirectory(atPath: path, attributes: attributes)
            }
            folder = try await sftp.getRealPath(atPath: path)
            guard folder.hasPrefix(homePrefix), folder != home else { throw SessionError.uploadOutsideHome }
        }

        let destination = folder + "/" + filename
        if try await exists(destination, on: sftp) { throw SessionError.uploadFileExists }
        let staging = folder + "/.myterm-\(UUID().uuidString).part"
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var attributes = SFTPFileAttributes()
        attributes.permissions = 0o600
        let remote = try await sftp.openFile(filePath: staging, flags: [.write, .create, .forceCreate],
                                             attributes: attributes)
        do {
            var offset: UInt64 = 0
            while let data = try input.read(upToCount: 128 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                var buffer = ByteBuffer()
                buffer.writeBytes(data)
                try await remote.write(buffer, at: offset)
                offset += UInt64(data.count)
            }
            try await remote.close()
            try Task.checkCancellation()
            do {
                // Standard SFTP v3 rename fails if the destination already exists.
                try await sftp.rename(at: staging, to: destination)
            } catch {
                if (try? await exists(destination, on: sftp)) == true { throw SessionError.uploadFileExists }
                throw error
            }
        } catch {
            try? await remote.close()
            try? await sftp.remove(at: staging)
            throw error
        }
    }

    private nonisolated static func exists(_ path: String, on sftp: SFTPClient) async throws -> Bool {
        do {
            _ = try await sftp.getAttributes(at: path)
            return true
        } catch let status as SFTPMessage.Status where status.errorCode == .noSuchFile {
            return false
        }
    }

    func download(_ request: RemoteDownloadRequest, to url: URL) async throws {
        guard let client, writable, !stopped else { throw SessionError.downloadDisconnected }
        try Task.checkCancellation()
        let sftp = try await client.openSFTP()
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await Self.receive(request.path, to: url, on: sftp)
            } onCancel: {
                Task { try? await sftp.close() }
            }
        } catch {
            try? await sftp.close()
            throw error
        }
        try? await sftp.close()
    }

    private nonisolated static func receive(_ path: String, to url: URL, on sftp: SFTPClient) async throws {
        let attributes = try await sftp.getAttributes(at: path)
        guard let mode = attributes.permissions, mode & 0o170000 == 0o100000 else {
            throw SessionError.downloadNotRegularFile
        }
        let remote = try await sftp.openFile(filePath: path, flags: .read)
        do {
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            var offset: UInt64 = 0
            while true {
                try Task.checkCancellation()
                let chunk = try await remote.read(from: offset, length: 32_000)
                guard chunk.readableBytes > 0 else { break }
                try output.write(contentsOf: Data(chunk.readableBytesView))
                offset += UInt64(chunk.readableBytes)
            }
            try await remote.close()
            try output.close()
        } catch {
            try? await remote.close()
            throw error
        }
    }

    func run(endpoint: Endpoint, credential: Credential, fingerprint: String?,
             ready: @MainActor () -> Void,
             output: @MainActor (ArraySlice<UInt8>) -> Void) async throws {
        let connected = try await Self.connect(endpoint: endpoint, credential: credential, fingerprint: fingerprint)
        guard !stopped, !Task.isCancelled else {
            try? await connected.close()
            return
        }
        client = connected
        defer {
            writable = false
            client = nil
        }
        let initialSize = size
        var ended = false
        var outputError: Error?
        do {
            try await connected.withPTY(.init(
                wantReply: true, term: "xterm-256color",
                terminalCharacterWidth: initialSize.cols, terminalRowHeight: initialSize.rows,
                terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: .init([:])
            )) { inbound, writer in
                guard !self.stopped, !Task.isCancelled else { return }
                self.writable = true
                if self.size != initialSize { self.input.continuation.yield(.resize(self.size)) }
                let pump = Task {
                    do {
                        for await event in self.input.stream {
                            try Task.checkCancellation()
                            switch event {
                            case .bytes(let batches):
                                for (index, bytes) in batches.enumerated() {
                                    if index > 0 { try await Task.sleep(for: .milliseconds(150)) }
                                    var buffer = ByteBuffer()
                                    buffer.writeBytes(bytes)
                                    try await writer.write(buffer)
                                }
                            case .resize(let size):
                                try await writer.changeSize(cols: size.cols, rows: size.rows,
                                                            pixelWidth: 0, pixelHeight: 0)
                            }
                        }
                    } catch is CancellationError {
                    } catch {
                        try? await connected.close()
                    }
                }
                defer { pump.cancel() }
                ready()
                do {
                    for try await event in inbound {
                        switch event {
                        case .stdout(let buffer), .stderr(let buffer):
                            output(Array(buffer.readableBytesView)[...])
                        }
                    }
                    ended = true
                } catch {
                    outputError = error
                }
            }
        } catch ChannelError.alreadyClosed where ended || outputError != nil {
            // A server can close its PTY before Citadel's cleanup runs.
        } catch {
            try? await connected.close()
            throw outputError ?? error
        }
        try? await connected.close()
        if let outputError { throw outputError }
    }
}
