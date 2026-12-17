import Foundation

@main
enum RemoteDownloadChecks {
    static func main() {
        let path = "/home/sugar/a b; résumé.pdf"
        let request = RemoteDownloadRequest(payload: payload(path))
        precondition(request?.path == path)
        precondition(request?.filename == "a b; résumé.pdf")

        for invalid in ["", "relative.pdf", "/home/sugar/", "/etc/..", "/a\u{001B}b", "/a\u{202E}b",
                        "/" + String(repeating: "x", count: 4096)] {
            precondition(RemoteDownloadRequest(payload: payload(invalid)) == nil)
        }
        precondition(RemoteDownloadRequest(payload: Array("!not Base64!".utf8)) == nil)
        precondition(RemoteDownloadRequest(payload: Array(Data([47, 255]).base64EncodedData())) == nil)
        print("Remote download request checks passed.")
    }

    private static func payload(_ path: String) -> [UInt8] {
        Array(Data(path.utf8).base64EncodedData())
    }
}
