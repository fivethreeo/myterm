import Foundation
import Security

struct ShareSettings: Codable {
    let profiles: [SSHHostProfile]
    let selectedHost: String
    let fingerprints: [String: String]

    private static let baseGroup = "group.io.github.fivethreeo.myterm"

    static let group: String? = {
        let manager = FileManager.default
        if manager.containerURL(forSecurityApplicationGroupIdentifier: baseGroup) != nil { return baseGroup }

        // SideStore appends the signing team's ID to App Group identifiers.
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.fivethreeo.myterm.share-group-probe",
            kSecAttrAccount as String: UUID().uuidString
        ]
        var attributes = probe
        attributes[kSecValueData as String] = Data([0])
        attributes[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemAdd(attributes as CFDictionary, &result) == errSecSuccess else { return nil }
        defer { SecItemDelete(probe as CFDictionary) }
        guard let item = result as? [String: Any],
              let accessGroup = item[kSecAttrAccessGroup as String] as? String,
              let team = accessGroup.split(separator: ".").first,
              team.count == 10 else { return nil }
        let signedGroup = "\(baseGroup).\(team)"
        return manager.containerURL(forSecurityApplicationGroupIdentifier: signedGroup) != nil ? signedGroup : nil
    }()

    private static var location: URL? {
        group.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?
            .appendingPathComponent("upload-hosts.json")
    }

    static func read() -> Self? {
        guard let location, let data = try? Data(contentsOf: location) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func update(profiles: [SSHHostProfile], selectedHost: String) throws {
        guard let group, let location else { return }
        var fingerprints: [String: String] = [:]
        for profile in profiles {
            fingerprints[profile.endpoint.pinKey] = UserDefaults.standard.string(forKey: profile.endpoint.pinKey)
        }
        let trustedKeys = profiles.compactMap { fingerprints[$0.endpoint.pinKey] == nil ? nil : $0.keyID }
        do {
            try SavedSSHKey.syncForSharing(Set(trustedKeys), group: group)
            let settings = Self(profiles: profiles, selectedHost: selectedHost, fingerprints: fingerprints)
            try JSONEncoder().encode(settings).write(to: location, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: location)
            throw error
        }
    }
}
