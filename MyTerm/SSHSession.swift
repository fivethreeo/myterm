import Citadel
import Crypto
import Foundation
import NIOCore
import NIOSSH
import Security

struct Endpoint: Hashable {
    let host: String
    let port: Int
    let username: String

    var address: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
    var pinKey: String { "knownHost.\(address.lowercased())" }
}

enum Credential: Sendable {
    case password(String)
    case privateKey(String, passphrase: String)
    case savedKey(Data)

    func authentication(username: String) throws -> @Sendable () -> SSHAuthenticationMethod {
        switch self {
        case .password(let password):
            return { .passwordBased(username: username, password: password) }
        case .privateKey(let key, let passphrase):
            let key = key.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let decryptionKey = passphrase.isEmpty ? nil : Data(passphrase.utf8)
            guard try SSHKeyDetection.detectPrivateKeyType(from: key) == .ed25519 else {
                throw SessionError.unsupportedKey
            }
            let identity = try Curve25519.Signing.PrivateKey(sshEd25519: key, decryptionKey: decryptionKey)
            return { .ed25519(username: username, privateKey: identity) }
        case .savedKey(let raw):
            let identity = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
            return { .ed25519(username: username, privateKey: identity) }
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
        case .remoteKeyAuthorization: "MyTerm could not confirm an update to ~/.ssh/authorized_keys. The private key is still saved in Keychain."
        }
    }
}

enum SavedSSHKey {
    private static func query(_ endpoint: Endpoint) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.fivethreeo.myterm.ssh-key",
         kSecAttrAccount as String: "\(endpoint.username)\n\(endpoint.address.lowercased())"]
    }

    static func load(for endpoint: Endpoint) throws -> Data? {
        var attributes = query(endpoint)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let key = result as? Data else { throw SessionError.keychain }
        return key
    }

    static func save(_ key: Data, for endpoint: Endpoint) throws {
        var attributes = query(endpoint)
        attributes[kSecValueData as String] = key
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw SessionError.keychain }
    }

    static func remove(for endpoint: Endpoint) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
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

    func prepareSavedKey(for endpoint: Endpoint) async throws -> Data {
        guard let client, writable else { throw SessionError.keySetupDisconnected }
        if let key = try SavedSSHKey.load(for: endpoint) {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: key).publicKey.rawRepresentation
        }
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
        try SavedSSHKey.save(identity.rawRepresentation, for: endpoint)
        return identity.publicKey.rawRepresentation
    }

    func authorizeSavedKey(_ publicKey: Data) async throws -> Bool {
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

    func run(endpoint: Endpoint, credential: Credential, fingerprint: String?,
             ready: @MainActor () -> Void,
             output: @MainActor (ArraySlice<UInt8>) -> Void) async throws {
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

        let connected: SSHClient
        do {
            connected = try await SSHClient.connect(to: settings)
        } catch {
            if let failure = validator.failure { throw failure }
            throw error
        }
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
