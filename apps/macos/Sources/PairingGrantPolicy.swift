import Foundation

// A saved record alone is not permission. Re-issuance must still match the
// original OS-owned grant, including its marker and unextended expiry.
enum PairingGrantPolicy {
    static func matches(publicKey: String, approvalID: String, expires: Date, authorized: String) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        let expiry = "expiry-time=\"" + formatter.string(from: expires) + "\""
        return authorized.split(separator: "\n").contains {
            $0.hasSuffix(" " + publicKey + " zvyaz-device:" + approvalID) && $0.contains(expiry)
        }
    }
}

// Pure decision used before opening the shared LAN bridge. No device secrets.
enum LANTrustPolicy {
    struct Grant { let expires: Date; let revoking: Bool }
    enum Failure: Error { case unfinishedRevocation }
    static func deadline(grants: [Grant], now: Date) throws -> Date? {
        guard !grants.contains(where: { $0.revoking }) else { throw Failure.unfinishedRevocation }
        return grants.map(\.expires).filter { $0 > now }.min()
    }
}
