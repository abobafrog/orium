import Foundation
import Network

enum DirectEndpoint {
    static func valid(_ text:String)->Bool {
        guard text.utf8.count<=80,let split=text.lastIndex(of:":"),let port=UInt16(text[text.index(after:split)...]),port>0 else {return false}
        let host=String(text[..<split])
        if let ip=IPv4Address(host) {
            let b=Array(ip.rawValue)
            return b[0]==127 || b[0]==10 || (b[0]==172 && (16...31).contains(b[1])) || (b[0]==192 && b[1]==168)
        }
        guard host.hasPrefix("["),host.hasSuffix("]"),let ip=IPv6Address(String(host.dropFirst().dropLast())) else{return false}
        let b=Array(ip.rawValue)
        return (b[0]&0xfe)==0xfc || b==Array(repeating:UInt8(0),count:15)+[1]
    }
}
