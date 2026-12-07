import Foundation
@main struct Check {
    static func main() throws {
        let now=Date(timeIntervalSince1970:2000000000)
        let object:[String:Any]=["version":1,"nonce":String(repeating:"a",count:64),"relay":["relay_url":"wss://relay.example.com","route":String(repeating:"b",count:32),"token":String(repeating:"c",count:64)],"host_fingerprint":"SHA256:"+String(repeating:"A",count:43),"expires_at":2000000300]
        func qr(_ value:[String:Any]) throws -> String {PairingInvitation.prefix + (try JSONSerialization.data(withJSONObject:value)).base64EncodedString()}
        _ = try PairingInvitation.decodeQR(qr(object),now:now)
        for patch:[String:Any] in [["version":2],["expires_at":2000000000],["expires_at":2000000301],["private_key":"NEVER_TRANSFER"]] {
            var value=object;for(k,v)in patch{value[k]=v}
            do {_ = try PairingInvitation.decodeQR(qr(value),now:now);fatalError("invalid QR accepted")}catch{}
        }
        var bad=object;bad["relay"]=["relay_url":"ws://example.com","route":String(repeating:"b",count:32),"token":String(repeating:"c",count:64)]
        do {_ = try PairingInvitation.decodeQR(qr(bad),now:now);fatalError("non-TLS QR accepted")}catch{}
        print("QR prefix, schema, TTL, private-key rejection and TLS policy passed")
    }
}
