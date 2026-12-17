import Foundation

struct RemoteDownloadRequest: Sendable {
    static let oscCode = 7777

    let path: String
    let filename: String

    init?(payload: [UInt8]) {
        guard payload.count <= 5464,
              let data = Data(base64Encoded: Data(payload)),
              data.count <= 4096,
              let path = String(data: data, encoding: .utf8),
              path.hasPrefix("/"), !path.hasSuffix("/"),
              !path.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
              }),
              let filename = path.split(separator: "/").last, filename != ".", filename != ".."
        else { return nil }
        self.path = path
        self.filename = String(filename)
    }
}
