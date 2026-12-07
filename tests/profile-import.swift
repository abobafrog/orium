import Foundation

@main
struct ProfileImportChecks {
    static func main() throws {
        // Fixtures for the pure decoder only; never saved or sent to a server.
        let local = "local-device-key-test-fixture"
        var fixture: [String: Any] = ["version": 1,
            "relay": ["relay_url": "wss://relay.invalid", "route": String(repeating: "a", count: 32), "token": String(repeating: "b", count: 64)],
            "username": "test", "host_fingerprint": "SHA256:" + String(repeating: "c", count: 43),
            "allowed_ports": [8000], "tmux_session": "zvyaz"]
        func decode(_ object: [String: Any], key: String = local) throws -> ClientProfile {
            try ProfileImport.decode(JSONSerialization.data(withJSONObject: object), localPrivateKey: key)
        }
        let imported = try decode(fixture)
        precondition(imported.private_key == local && imported.allowed_ports == [8000])
        do { _ = try decode(fixture, key: ""); fatalError("keyless import lost device identity requirement") }
        catch ProfileImport.Failure.createDeviceKeyFirst {}
        fixture["private_key"] = "injected-test-key"
        do { _ = try decode(fixture); fatalError("bootstrap supplied an SSH private key") }
        catch ProfileImport.Failure.invalid {}
        fixture.removeValue(forKey: "private_key")
        fixture["version"] = 2
        do { _ = try decode(fixture); fatalError("unknown version accepted") }
        catch ProfileImport.Failure.unsupportedVersion {}
        fixture.removeValue(forKey: "version")
        fixture["private_key"] = "legacy-test-fixture"
        let legacy = try decode(fixture)
        precondition(legacy.private_key == "legacy-test-fixture")
        do { _ = try ProfileImport.decode(Data(repeating: 32, count: 65537), localPrivateKey: local); fatalError("unbounded import") }
        catch ProfileImport.Failure.invalid {}
        print("Profile import passed: local key preserved, injected key/version/size rejected, legacy compatible")
    }
}
