import Foundation

struct PairingInvitation: Codable {
    let version: Int
    let nonce: String
    let relay: RelayProfile
    let host_fingerprint: String
    let expires_at: UInt64
    static let prefix = "ZVYAZ-PAIR-1:"
    static func decodeQR(_ text: String, now: Date = Date()) throws -> PairingInvitation {
        guard text.utf8.count <= 6000, text.hasPrefix(prefix),
              let data = Data(base64Encoded: String(text.dropFirst(prefix.count))), data.count <= 4096,
              let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(fields.keys) == Set(["version","nonce","relay","host_fingerprint","expires_at"]) else { throw Failure.invalid }
        guard let relayFields = fields["relay"] as? [String: Any], Set(relayFields.keys) == Set(["relay_url","route","token"]) else { throw Failure.invalid }
        let value = try JSONDecoder().decode(Self.self, from: data)
        let timestamp = UInt64(max(0, now.timeIntervalSince1970))
        guard value.version == 1, value.expires_at > timestamp, value.expires_at - timestamp <= 300,
              value.nonce.utf8.count == 64, value.nonce.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              value.host_fingerprint.hasPrefix("SHA256:"), value.host_fingerprint.count == 50 else { throw Failure.invalid }
        guard value.relay.route.utf8.count == 32, value.relay.token.utf8.count == 64,
              (value.relay.route + value.relay.token).utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let url = URLComponents(string: value.relay.relay_url), url.scheme == "wss", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.path.isEmpty || url.path == "/" else { throw Failure.invalid }
        return value // Rust independently enforces the same credential policy.
    }
    enum Failure: Error { case invalid }
}
