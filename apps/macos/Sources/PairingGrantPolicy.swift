import Foundation

// A saved record alone is not permission. Re-issuance must still match the
// original OS-owned grant, including its marker and unextended expiry.
enum PairingGrantPolicy {
    // Revocation must also detect a key with changed whitespace or options.
    static func containsKey(_ key: String, authorized: String) -> Bool {
        let fields = key.split(whereSeparator: { $0.isWhitespace })
        guard fields.count == 2, fields[0] == "ssh-ed25519" else { return true }
        return authorized.split(separator: "\n").contains { line in
            let words = line.split(whereSeparator: { $0.isWhitespace })
            guard let first = words.first, !first.hasPrefix("#") else { return false }
            return words.contains(fields[1])
        }
    }

    static func matches(publicKey: String, approvalID: String, expires: Date, authorized: String) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        let expiry = "expiry-time=\"" + formatter.string(from: expires) + "\""
        return authorized.split(separator: "\n").contains {
            let line=$0.trimmingCharacters(in:.whitespaces)
            guard !line.hasPrefix("#") else{return false}
            return line.hasSuffix(" " + publicKey + " zvyaz-device:" + approvalID) && (line.hasPrefix(expiry + ",") || line.hasPrefix(expiry + " "))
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
