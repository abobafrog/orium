import XCTest
@testable import ORIUMPush

/// Fixtures live exclusively in tests. No APNs account/network is used.
private final class APNsFixture:URLProtocol,@unchecked Sendable {
    override class func canInit(with request:URLRequest)->Bool {request.url?.host=="apns.fixture.invalid"}
    override class func canonicalRequest(for request:URLRequest)->URLRequest {request}
    override func startLoading() {
        guard let url=request.url else{return}
        if url.path=="/stall" {return}
        let large=url.path=="/large"
        let response=HTTPURLResponse(url:url,statusCode:large ? 500:410,httpVersion:"HTTP/2",headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:large ? Data(repeating:65,count:4097):Data(#"{"reason":"Unregistered"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
final class APNsDeliveryTests:XCTestCase {
    private func session()->URLSession {
        let config=URLSessionConfiguration.ephemeral
        config.protocolClasses=[APNsFixture.self]
        config.timeoutIntervalForResource=3
        return URLSession(configuration:config)
    }
    func testReadsAppleStatusWithoutTreatingRejectionAsDelivery() async throws {
        let session=session();defer{session.invalidateAndCancel()}
        let value=try await APNsDelivery.send(URLRequest(url:URL(string:"https://apns.fixture.invalid/revoked")!),session:session)
        XCTAssertEqual(value.status,410);XCTAssertEqual(value.reason,"Unregistered")
    }
    func testRejectsOversizedResponse() async {
        let session=session();defer{session.invalidateAndCancel()}
        do {
            _ = try await APNsDelivery.send(URLRequest(url:URL(string:"https://apns.fixture.invalid/large")!),session:session)
            XCTFail("Oversized response accepted")
        }catch APNsError.oversizedResponse {}catch{XCTFail("Unexpected error: \(type(of:error))")}
    }
    func testCancellationInterruptsStalledResponse() async throws {
        let session=session();defer{session.invalidateAndCancel()}
        let task=Task {try await APNsDelivery.send(URLRequest(url:URL(string:"https://apns.fixture.invalid/stall")!),session:session)}
        try await Task.sleep(for:.milliseconds(50))
        let start=Date();task.cancel()
        do {_ = try await task.value;XCTFail("Cancelled request returned success")}catch{}
        XCTAssertLessThan(Date().timeIntervalSince(start),1)
    }
}
