import Foundation

@main struct PairingGrantPolicyChecks {
    static func main() {
        let expiry = Date(timeIntervalSince1970: 1799192544)
        let key = "ssh-ed25519 TEST_PUBLIC_FIXTURE_ONLY"
        let id = "be375609-791e-4817-acb8-a821786afa0f"
        let line = "expiry-time=\"20270105234224Z\",no-agent-forwarding,no-X11-forwarding " + key + " zvyaz-device:" + id
        // The timestamp fixture is rendered in UTC, independent of host locale.
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT:0); formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        let valid = line.replacingOccurrences(of:"20270105234224Z",with:formatter.string(from:expiry))
        func match(_ k:String = key,_ marker:String = id,_ date:Date = expiry,_ text:String = valid)->Bool {
            PairingGrantPolicy.matches(publicKey:k,approvalID:marker,expires:date,authorized:text)
        }
        precondition(match())
        precondition(!match(key,id,expiry,"# "+valid))
        precondition(!match(key,id,expiry,"  # "+valid))
        precondition(!match(key,id,expiry.addingTimeInterval(300))) // spurious next-invitation record
        precondition(!match(key,id,expiry.addingTimeInterval(86400))) // no extension
        precondition(!match(key,"other-device"))
        precondition(!match("ssh-ed25519 OTHER_KEY"))
        precondition(!match(key,id,expiry,valid.replacingOccurrences(of:"expiry-time=",with:"missing-expiry=")))
        precondition(!match(key,id,expiry,valid + " appended-comment"))
        precondition(!match(key,id,expiry,""))
        let now = expiry.addingTimeInterval(-3600)
        precondition(try! LANTrustPolicy.deadline(grants:[],now:now) == nil)
        precondition(try! LANTrustPolicy.deadline(grants:[.init(expires:expiry,revoking:false),.init(expires:expiry.addingTimeInterval(3600),revoking:false)],now:now) == expiry)
        precondition(try! LANTrustPolicy.deadline(grants:[.init(expires:now.addingTimeInterval(-1),revoking:false)],now:now) == nil)
        do {
            _ = try LANTrustPolicy.deadline(grants:[.init(expires:expiry,revoking:true)],now:now)
            preconditionFailure("Pending revocation allowed LAN")
        } catch LANTrustPolicy.Failure.unfinishedRevocation {} catch { preconditionFailure("Unexpected policy error") }
        print("Pairing/LAN grant policy: exact grant, comments and revocation checks passed")
    }
}
