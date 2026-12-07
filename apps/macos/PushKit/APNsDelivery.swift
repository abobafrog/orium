import Foundation

public struct APNsResponse:Sendable {
    public let status:Int
    public let reason:String?
}
public enum APNsDelivery {
    /// A bounded response and cooperative cancellation; no retries or logging.
    public static func send(_ request:URLRequest,session:URLSession) async throws -> APNsResponse {
        let (bytes,response)=try await session.bytes(for:request)
        guard let response=response as? HTTPURLResponse else{throw APNsError.response}
        var body=Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard body.count<4096 else{throw APNsError.oversizedResponse}
            body.append(byte)
        }
        try Task.checkCancellation()
        let reason=(try? JSONSerialization.jsonObject(with:body) as? [String:Any])?["reason"] as? String
        return APNsResponse(status:response.statusCode,reason:reason)
    }
}
