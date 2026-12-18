import Foundation
import ZvyazFFI

var buffer = [UInt8](repeating: 0, count: 65536)
let capacity = buffer.count
let length = zvyaz_generate_identity(&buffer, capacity)
precondition(length > 0)
let data = Data(buffer.prefix(Int(length)))
let identity = try JSONSerialization.jsonObject(with: data) as! [String: String]
precondition(identity["public_key"]!.hasPrefix("ssh-ed25519 "))
precondition(identity["private_key"]!.contains("OPENSSH PRIVATE KEY"))
let invalid = Data("{}".utf8)
let handle = invalid.withUnsafeBytes { bytes in zvyaz_open(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count) }
precondition(handle == 0)
precondition(zvyaz_poll(999, &buffer, capacity) == -1)
precondition(zvyaz_network_changed(999, 1) == -1)
zvyaz_close(999)
print("Swift → C ABI → Rust: identity and invalid-handle checks passed")

let workspaceRequest: [String: Any] = ["version":1, "config":["relay":["relay_url":"ws://127.0.0.1:9", "route":String(repeating:"a",count:32), "token":String(repeating:"b",count:64)], "username":"tester", "host_fingerprint":"SHA256:"+String(repeating:"A",count:43), "private_key":identity["private_key"]!, "allowed_ports":[], "tmux_session":"zvyaz"], "terminals":[["id":0,"name":"zvyaz","cols":80,"rows":24]]]
let request = try JSONSerialization.data(withJSONObject: workspaceRequest)
let workspace = request.withUnsafeBytes { bytes in zvyaz_workspace_open(bytes.bindMemory(to: UInt8.self).baseAddress,bytes.count) }
precondition(workspace != 0)
let wrongCommand = Data("{\"type\":\"input\",\"data\":\"eA==\"}".utf8)
precondition(wrongCommand.withUnsafeBytes { bytes in zvyaz_send(workspace,bytes.bindMemory(to: UInt8.self).baseAddress,bytes.count) } == -1)
let offline = Data("{\"type\":\"terminal_resize\",\"id\":0,\"cols\":100,\"rows\":30}".utf8)
precondition(offline.withUnsafeBytes { bytes in zvyaz_send(workspace,bytes.bindMemory(to: UInt8.self).baseAddress,bytes.count) } == 0)
let memoryReview=Data("{\"type\":\"memory_processes\"}".utf8)
precondition(memoryReview.withUnsafeBytes { bytes in zvyaz_send(workspace,bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count) } == 0)
let invalidMemoryReview=Data("{\"type\":\"memory_processes\",\"command\":\"kill\"}".utf8)
precondition(invalidMemoryReview.withUnsafeBytes { bytes in zvyaz_send(workspace,bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count) } == -1)
let windowsSnapshot=Data("{\"type\":\"windows_metrics\"}".utf8)
precondition(windowsSnapshot.withUnsafeBytes { bytes in zvyaz_send(workspace,bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count) } == 0)
let invalidWindowsSnapshot=Data("{\"type\":\"windows_metrics\",\"command\":\"arbitrary\"}".utf8)
precondition(invalidWindowsSnapshot.withUnsafeBytes { bytes in zvyaz_send(workspace,bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count) } == -1)
zvyaz_close(workspace)
precondition(zvyaz_network_changed(workspace,1) == -1)
print("Swift workspace ABI version/command isolation/close passed (no trusted remote connection)")
