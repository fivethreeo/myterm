import CommonCrypto
import CryptoKit
import Foundation
import Security

enum SSHKeyProtection {
    enum Failure: LocalizedError {
        case invalidKey, protectionFailed, incorrectPassphrase

        var errorDescription: String? {
            switch self {
            case .invalidKey: "The saved SSH key is invalid."
            case .protectionFailed: "MyTerm could not encrypt the saved key."
            case .incorrectPassphrase: "The saved key could not be unlocked. Check its passphrase."
            }
        }
    }

    private static let version = Data("MyTerm SSH key v1".utf8)
    private static let saltSize = 16
    private static let keySize = 32

    static func protect(_ raw: Data, passphrase: String) throws -> Data {
        guard raw.count == keySize else { throw Failure.invalidKey }
        if passphrase.isEmpty { return raw }
        var salt = Data(count: saltSize)
        let status = salt.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, saltSize, $0.baseAddress!)
        }
        guard status == errSecSuccess else { throw Failure.protectionFailed }
        let header = version + salt
        let key = try derive(passphrase, salt: salt)
        guard let combined = try AES.GCM.seal(raw, using: key, authenticating: header).combined else {
            throw Failure.protectionFailed
        }
        return header + combined
    }

    static func unlock(_ stored: Data, passphrase: String) throws -> Data {
        if stored.count == keySize { return stored }
        let headerSize = version.count + saltSize
        // The combined value is a 12-byte nonce, the private key, and a 16-byte tag.
        guard stored.starts(with: version), stored.count == headerSize + 12 + keySize + 16 else {
            throw Failure.invalidKey
        }
        guard !passphrase.isEmpty else { throw Failure.incorrectPassphrase }
        let header = stored.prefix(headerSize)
        let key = try derive(passphrase, salt: header.suffix(saltSize))
        do {
            let box = try AES.GCM.SealedBox(combined: stored.dropFirst(headerSize))
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw Failure.incorrectPassphrase
        }
    }

    private static func derive(_ passphrase: String, salt: Data) throws -> SymmetricKey {
        let encoded = passphrase.utf8CString
        var bytes = Data(count: keySize)
        let status = encoded.withUnsafeBufferPointer { password in
            salt.withUnsafeBytes { saltBuffer in
                bytes.withUnsafeMutableBytes { keyBuffer in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.baseAddress, password.count - 1,
                                          saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBuffer.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                                          keyBuffer.bindMemory(to: UInt8.self).baseAddress, keyBuffer.count)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.protectionFailed }
        return SymmetricKey(data: bytes)
    }
}
