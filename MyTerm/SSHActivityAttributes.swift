import ActivityKit

struct SSHActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {}

    let address: String
}
