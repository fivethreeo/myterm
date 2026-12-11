import Foundation

@main
enum SSHKeyProtectionChecks {
    static func main() throws {
        let raw = Data(0..<32)
        let unprotected = try SSHKeyProtection.protect(raw, passphrase: "")
        let legacy = try SSHKeyProtection.unlock(unprotected, passphrase: "")
        precondition(unprotected == raw && legacy == raw)

        let phrase = "optional key passphrase"
        let encrypted = try SSHKeyProtection.protect(raw, passphrase: phrase)
        let encryptedAgain = try SSHKeyProtection.protect(raw, passphrase: phrase)
        precondition(encrypted != raw && encrypted != encryptedAgain)
        let unlocked = try SSHKeyProtection.unlock(encrypted, passphrase: phrase)
        precondition(unlocked == raw)
        for incorrectPhrase in ["", "wrong"] {
            do {
                _ = try SSHKeyProtection.unlock(encrypted, passphrase: incorrectPhrase)
                preconditionFailure("An incorrect passphrase unlocked the key.")
            } catch SSHKeyProtection.Failure.incorrectPassphrase {}
        }

        var tampered = encrypted
        tampered[tampered.index(before: tampered.endIndex)] ^= 1
        do {
            _ = try SSHKeyProtection.unlock(tampered, passphrase: phrase)
            preconditionFailure("A changed authentication tag was accepted.")
        } catch SSHKeyProtection.Failure.incorrectPassphrase {}
        print("SSH key protection checks passed.")
    }
}
