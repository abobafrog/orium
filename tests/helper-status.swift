import Foundation
@main struct Check {
    static func main() {
        let parser=HelperStatusParser()
        precondition(parser.feed(Data("{\"version\":1,".utf8))==nil)
        precondition(parser.feed(Data("\"state\":\"forwarding\"}\n".utf8))=="forwarding")
        for value in ["{\"version\":2,\"state\":\"forwarding\"}\n","{\"version\":1,\"state\":\"TOKEN\"}\n",String(repeating:"x",count:10000)+"\n"] {precondition(parser.feed(Data(value.utf8))==nil)}
        let lines="{\"version\":1,\"state\":\"connecting\"}\n{\"version\":1,\"state\":\"retrying\"}\n"
        precondition(parser.feed(Data(lines.utf8))=="retrying")
        let metrics="{\"connection_attempts\":2,\"transport_errors\":1,\"received_bytes\":40,\"sent_bytes\":30,\"relay_rtt_us\":12000,\"queued_send_bytes\":32,\"queued_receive_bytes\":0,\"active_tokio_tasks\":3,\"uptime_seconds\":60}"
        let update=parser.feedUpdate(Data("{\"version\":1,\"state\":\"forwarding\",\"metrics\":\(metrics)}\n".utf8))
        precondition(update?.metrics?.relay_rtt_us==12000 && update?.metrics?.queued_send_bytes==32)
        let overflow=metrics.replacingOccurrences(of:"\"queued_send_bytes\":32",with:"\"queued_send_bytes\":65537")
        precondition(parser.feedUpdate(Data("{\"version\":1,\"state\":\"forwarding\",\"metrics\":\(overflow)}\n".utf8))==nil)
        print("Status parser fragments, allowlist/version, coalescing and oversized-frame recovery passed")
    }
}
