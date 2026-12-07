import Foundation

@main
struct DeviceAuthorizationChecks {
    static func main() {
        let origin = ContinuousClock.now
        let first = UUID(), second = UUID()
        var lease = DeviceAuthorizationLease()
        precondition(!lease.allows(first, at: origin))
        lease.approve(first, at: origin)
        precondition(lease.allows(first, at: origin))
        precondition(lease.allows(first, at: origin.advanced(by: .seconds(60))))
        precondition(lease.allows(first, at: origin.advanced(by: .seconds(1799))))
        precondition(!lease.allows(second, at: origin))
        // Repeated use never extends the original deadline, including sleep time.
        precondition(!lease.allows(first, at: origin.advanced(by: .seconds(1800))))
        precondition(!lease.allows(first, at: origin.advanced(by: .seconds(3600))))
        lease.invalidate()
        precondition(!lease.allows(first, at: origin.advanced(by: .seconds(1))))
        lease.approve(second, at: origin.advanced(by: .seconds(10)))
        precondition(!lease.allows(first, at: origin.advanced(by: .seconds(10))))
        precondition(lease.allows(second, at: origin.advanced(by: .seconds(1809))))
        precondition(!lease.allows(second, at: origin.advanced(by: .seconds(1810))))
        precondition(!DeviceAuthorizationLease().allows(second, at: origin))

        let baseline = ClientProfile()
        let changes: [(inout ClientProfile) -> Void] = [
            { $0.relay.relay_url = "wss://relay.example.com" },
            { $0.relay.route = "fixture-route" },
            { $0.relay.token = "fixture-only-token" },
            { $0.direct_address = "192.0.2.1:19231" },
            { $0.relay_fallback = true },
            { $0.native_linux_monitor = true },
            { $0.username = "fixture-user" },
            { $0.host_fingerprint = "fixture-pin" },
            { $0.private_key = "fixture-key" },
            { $0.allowed_ports = [8000] },
            { $0.tmux_session = "another-session" }
        ]
        for change in changes {
            var updated = baseline
            change(&updated)
            precondition(!updated.hasSameAuthorization(as: baseline))
        }
        var metadata = baseline
        metadata.host_platform = "macos"
        metadata.host_platform_pin = "observed-display-metadata"
        precondition(metadata.hasSameAuthorization(as: baseline))
        print("Authorization: 30-minute non-sliding deadline, exact expiry, scope isolation, revocation, fresh launch and profile boundaries passed")
    }
}
