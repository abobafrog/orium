import Foundation
import CryptoKit

/// No endpoint is supplied by the user. Apple receives only a generic alert,
/// never metric values, machine names, rule IDs, SSH details or routing tokens.
public struct APNsConfiguration: Codable, Sendable {
    public var teamID: String
    public var keyID: String
    public var topic: String
    public var deviceToken: String
    public var privateKeyPEM: String
    public var production: Bool
    public init(teamID:String,keyID:String,topic:String,deviceToken:String,privateKeyPEM:String,production:Bool) {
        self.teamID=teamID;self.keyID=keyID;self.topic=topic;self.deviceToken=deviceToken
        self.privateKeyPEM=privateKeyPEM;self.production=production
    }
    public func validate() throws {
        func identifier(_ value:String)->Bool {value.utf8.count==10 && value.utf8.allSatisfy{(65...90).contains($0) || (48...57).contains($0)}}
        guard identifier(teamID),identifier(keyID),!topic.isEmpty,topic.utf8.count<=200,
              topic.contains("."),topic.utf8.allSatisfy({(65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0==46 || $0==45}),
              (32...512).contains(deviceToken.utf8.count),deviceToken.utf8.count.isMultiple(of:2),
              deviceToken.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}),
              privateKeyPEM.utf8.count<=16384 else {throw APNsError.configuration}
        _ = try P256.Signing.PrivateKey(pemRepresentation:privateKeyPEM)
    }
}
public enum APNsError: Error {case configuration, response, oversizedResponse}
public enum APNsRequest {
    private static func base64url(_ data:Data)->String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    public static func make(configuration:APNsConfiguration, now:Date=Date()) throws -> URLRequest {
        try configuration.validate()
        let header=try JSONSerialization.data(withJSONObject:["alg":"ES256","kid":configuration.keyID])
        let claims=try JSONSerialization.data(withJSONObject:["iss":configuration.teamID,"iat":Int(now.timeIntervalSince1970)])
        let unsigned=base64url(header)+"."+base64url(claims)
        let key=try P256.Signing.PrivateKey(pemRepresentation:configuration.privateKeyPEM)
        let signature=try key.signature(for:Data(unsigned.utf8)).rawRepresentation
        let host=configuration.production ? "api.push.apple.com":"api.sandbox.push.apple.com"
        var request=URLRequest(url:URL(string:"https://\(host)/3/device/\(configuration.deviceToken)")!)
        request.httpMethod="POST";request.timeoutInterval=15
        request.setValue("bearer \(unsigned).\(base64url(signature))",forHTTPHeaderField:"authorization")
        request.setValue(configuration.topic,forHTTPHeaderField:"apns-topic")
        request.setValue("alert",forHTTPHeaderField:"apns-push-type")
        request.setValue("10",forHTTPHeaderField:"apns-priority")
        request.setValue(String(Int(now.addingTimeInterval(300).timeIntervalSince1970)),forHTTPHeaderField:"apns-expiration")
        request.setValue("orium-monitor",forHTTPHeaderField:"apns-collapse-id")
        request.setValue("application/json",forHTTPHeaderField:"content-type")
        request.httpBody=try JSONSerialization.data(withJSONObject:["aps":["alert":["title":"ORIUM","body":"Есть новые события мониторинга. Откройте ORIUM для проверки."],"sound":"default"]])
        return request
    }
}
