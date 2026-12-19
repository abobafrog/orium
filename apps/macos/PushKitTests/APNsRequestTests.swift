import XCTest
import CryptoKit
@testable import ORIUMPush

final class APNsRequestTests:XCTestCase {
    private func configuration()->APNsConfiguration {
        .init(teamID:"ABCDEFGHIJ",keyID:"0123456789",topic:"app.zvyaz.ios",deviceToken:String(repeating:"ab",count:32),privateKeyPEM:P256.Signing.PrivateKey().pemRepresentation,production:false)
    }
    func testRealES256SignatureAndRestrictedRequest() throws {
        let config=configuration(),now=Date(timeIntervalSince1970:1800000000)
        let request=try APNsRequest.make(configuration:config,now:now)
        XCTAssertEqual(request.url?.host,"api.sandbox.push.apple.com")
        XCTAssertEqual(request.value(forHTTPHeaderField:"apns-expiration"),"1800000300")
        XCTAssertEqual(request.value(forHTTPHeaderField:"apns-push-type"),"alert")
        let authorization=try XCTUnwrap(request.value(forHTTPHeaderField:"authorization"))
        let parts=authorization.dropFirst(7).split(separator:".")
        XCTAssertEqual(parts.count,3)
        let encoded=String(parts[2]).replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        let signature=try P256.Signing.ECDSASignature(rawRepresentation:XCTUnwrap(Data(base64Encoded:encoded+String(repeating:"=",count:(4-encoded.count%4)%4))))
        let publicKey=try P256.Signing.PrivateKey(pemRepresentation:config.privateKeyPEM).publicKey
        XCTAssertTrue(publicKey.isValidSignature(signature,for:Data((String(parts[0])+"."+parts[1]).utf8)))
        XCTAssertLessThan(try XCTUnwrap(request.httpBody).count,4096)
        let payload = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        let aps = try XCTUnwrap(payload?["aps"] as? [String: Any])
        let alert = try XCTUnwrap(aps["alert"] as? [String: String])
        XCTAssertEqual(alert["loc-key"], "New monitoring events. Open ORIUM to review them.")
        XCTAssertNil(alert["body"])
        var production=config;production.production=true
        XCTAssertEqual(try APNsRequest.make(configuration:production).url?.host,"api.push.apple.com")
    }
    func testRejectsHeaderAndPathInjection() {
        var config=configuration();config.deviceToken="../token"
        XCTAssertThrowsError(try APNsRequest.make(configuration:config))
        config=configuration();config.topic="app.zvyaz.ios\r\nAuthorization: secret"
        XCTAssertThrowsError(try APNsRequest.make(configuration:config))
        config=configuration();config.keyID="bad"
        XCTAssertThrowsError(try APNsRequest.make(configuration:config))
    }
}
