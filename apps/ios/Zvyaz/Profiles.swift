import Foundation

struct RelayProfile: Codable, Sendable {
    var relay_url = "wss://"
    var route = ""
    var token = ""
}
struct ClientProfile: Codable, Sendable {
    var relay = RelayProfile()
    var direct_address:String? = nil
    var relay_fallback:Bool? = nil
    var native_linux_monitor:Bool? = nil
    var host_platform:String? = nil
    var host_platform_pin:String? = nil
    var username = ""
    var host_fingerprint = ""
    var private_key = ""
    var allowed_ports: [UInt16] = []
    var tmux_session: String? = "zvyaz"

    // OS labels learned after SSH authentication are display metadata, not authority.
    func hasSameAuthorization(as other: ClientProfile) -> Bool {
        relay.relay_url == other.relay.relay_url && relay.route == other.relay.route &&
        relay.token == other.relay.token && direct_address == other.direct_address &&
        relay_fallback == other.relay_fallback && native_linux_monitor == other.native_linux_monitor &&
        username == other.username && host_fingerprint == other.host_fingerprint &&
        private_key == other.private_key && allowed_ports == other.allowed_ports &&
        tmux_session == other.tmux_session
    }
}
struct DeviceIdentity: Codable, Sendable { var private_key: String; var public_key: String }

// This bootstrap carries routing secrets, but never an SSH private key. The
// existing device identity remains on the iPhone. Rust validates the complete
// connection configuration before opening a network connection.
struct ConnectionBootstrap: Decodable {
    let version: Int
    let host_platform:String?
    let native_linux_monitor:Bool?
    let relay: RelayProfile
    let username: String
    let host_fingerprint: String
    let allowed_ports: [UInt16]
    let tmux_session: String?
}
enum ProfileImport {
    enum Failure: Error { case invalid, unsupportedVersion, createDeviceKeyFirst }
    static func decode(_ data: Data, localPrivateKey: String) throws -> ClientProfile {
        guard !data.isEmpty, data.count <= 65536 else { throw Failure.invalid }
        let decoder = JSONDecoder()
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.invalid }
        if fields["version"] != nil {
            let bootstrap = try decoder.decode(ConnectionBootstrap.self, from: data)
            guard bootstrap.version == 1 else { throw Failure.unsupportedVersion }
            guard fields["private_key"] == nil else { throw Failure.invalid }
            guard !localPrivateKey.isEmpty else { throw Failure.createDeviceKeyFirst }
            var profile=ClientProfile(relay: bootstrap.relay, username: bootstrap.username,
                                 host_fingerprint: bootstrap.host_fingerprint, private_key: localPrivateKey,
                                 allowed_ports: bootstrap.allowed_ports, tmux_session: bootstrap.tmux_session)
            if let platform=bootstrap.host_platform {guard ["macos","linux","windows"].contains(platform) else{throw Failure.invalid};profile.host_platform=platform;profile.host_platform_pin=bootstrap.host_fingerprint}
            guard bootstrap.native_linux_monitor != true || bootstrap.host_platform=="linux" else{throw Failure.invalid}
            profile.native_linux_monitor=bootstrap.native_linux_monitor
            return profile
        }
        return try decoder.decode(ClientProfile.self, from: data)
    }
}

/// One Keychain item is authoritative. The existing top-level client fields
/// remain readable by older versions. Never send local metadata to Rust or
/// accept a public identity from imported JSON.
struct StoredProfile {
    let profile: ClientProfile
    let publicKey: String

    func encoded() throws -> Data {
        let data = try JSONEncoder().encode(profile)
        guard var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProfileImport.Failure.invalid
        }
        fields["localPublicKey"] = publicKey
        return try JSONSerialization.data(withJSONObject: fields)
    }

    static func decode(_ data: Data, legacy: () throws -> Data?) throws -> StoredProfile {
        let profile = try JSONDecoder().decode(ClientProfile.self, from: data)
        let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let key = fields?["localPublicKey"] as? String {
            return StoredProfile(profile: profile, publicKey: key)
        }
        if let bytes = try legacy() {
            let identity = try JSONDecoder().decode(DeviceIdentity.self, from: bytes)
            if identity.private_key == profile.private_key {
                return StoredProfile(profile: profile, publicKey: identity.public_key)
            }
        }
        return StoredProfile(profile: profile, publicKey: "")
    }
}
