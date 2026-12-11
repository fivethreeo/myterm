import Foundation

@main
enum RemoteKeyChecks {
    static func main() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("myterm-key-checks-\(UUID().uuidString)")
        try files.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: home) }

        let (generated, privateKey) = try run(RemoteKeyCommands.generate, in: home)
        precondition(generated == 0)
        let remainingFiles = try files.contentsOfDirectory(atPath: home.path)
        precondition(remainingFiles.isEmpty)
        let fixture = home.appendingPathComponent("fixture")
        precondition(files.createFile(atPath: fixture.path, contents: Data(privateKey.utf8),
                                      attributes: [.posixPermissions: 0o600]))
        let (derived, publicLine) = try run("ssh-keygen -y -f fixture", in: home)
        precondition(derived == 0)
        let fields = publicLine.split(whereSeparator: \.isWhitespace)
        precondition(fields[0] == "ssh-ed25519")
        let publicBlob = Data(base64Encoded: String(fields[1]))!
        let rawPublicKey = Data(publicBlob.suffix(32))
        precondition(RemoteKeyCommands.publicKeyLine(rawPublicKey) == "\(fields[0]) \(fields[1])")
        let command = RemoteKeyCommands.authorize(ed25519PublicKey: rawPublicKey)
        let sshDirectory = home.appendingPathComponent(".ssh")
        let authorized = sshDirectory.appendingPathComponent("authorized_keys")
        precondition(!files.fileExists(atPath: authorized.path))

        let (inserted, installed) = try run(command, in: home)
        precondition(inserted == 0 && installed == "installed\n")
        let directoryMode = try files.attributesOfItem(atPath: sshDirectory.path)[.posixPermissions] as? Int
        let fileMode = try files.attributesOfItem(atPath: authorized.path)[.posixPermissions] as? Int
        precondition(directoryMode == 0o700 && fileMode == 0o600)
        let contents = try String(contentsOf: authorized, encoding: .utf8)
        precondition(contents == "\nssh-ed25519 \(fields[1]) MyTerm\n")

        let restricted = "command=\"echo restricted\",no-pty ssh-ed25519 \(fields[1]) existing"
        try Data(restricted.utf8).write(to: authorized)
        let (duplicate, present) = try run(command, in: home)
        precondition(duplicate == 0 && present == "present\n")
        let unchanged = try String(contentsOf: authorized, encoding: .utf8)
        precondition(unchanged == restricted)

        let otherKey = RemoteKeyCommands.authorize(ed25519PublicKey: Data(repeating: 1, count: 32))
        let (appended, _) = try run(otherKey, in: home)
        precondition(appended == 0)
        let combined = try String(contentsOf: authorized, encoding: .utf8)
        precondition(combined.hasPrefix(restricted + "\nssh-ed25519 "))

        try files.removeItem(at: authorized)
        try files.createSymbolicLink(at: authorized, withDestinationURL: fixture)
        let (refused, _) = try run(command, in: home)
        precondition(refused != 0)
        let untouched = try String(contentsOf: fixture, encoding: .utf8)
        precondition(untouched == privateKey)
        print("Remote key checks passed.")
    }

    private static func run(_ command: String, in home: URL) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = home
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path, "TMPDIR": home.path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
    }
}
