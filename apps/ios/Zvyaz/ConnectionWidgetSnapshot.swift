import Foundation

/// Shared app-group data is opt-in and contains no Host address, UUID, key,
/// routing token, command or telemetry. A widget never authenticates or connects.
struct ConnectionWidgetSnapshot:Codable,Equatable,Sendable {
    var name:String
    var phase:String
    var confirmedAt:Date
    func fresh(at now:Date)->Bool {phase=="connected" && (0..<30).contains(now.timeIntervalSince(confirmedAt))}
    var valid:Bool {
        !name.isEmpty && name.utf8.count<=320 && !name.unicodeScalars.contains{CharacterSet.controlCharacters.contains($0)} &&
        ["connected","connecting","reconnecting","waiting_network","paused","disconnected"].contains(phase) && confirmedAt.timeIntervalSince1970.isFinite
    }
}
enum ConnectionWidgetStore {
    static let kind="ORIUMConnectionWidget"
    static var group:String? {
        guard let value=Bundle.main.object(forInfoDictionaryKey:"ORIUMWidgetAppGroup") as? String,
              value.hasPrefix("group."),value.utf8.count<=160,!value.contains("$") else{return nil}
        return value
    }
    private static var file:URL? {group.flatMap{FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:$0)}?.appendingPathComponent("connection-widget-v1.json")}
    static func read()->ConnectionWidgetSnapshot? {
        guard let file,let size=try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=2048,
              let data=try? Data(contentsOf:file),let value=try? JSONDecoder().decode(ConnectionWidgetSnapshot.self,from:data),value.valid else{return nil}
        return value
    }
    static func write(_ value:ConnectionWidgetSnapshot?) throws {
        guard let file else{return}
        guard let value else {if FileManager.default.fileExists(atPath:file.path){try FileManager.default.removeItem(at:file)};return}
        guard value.valid else{throw CocoaError(.fileWriteInvalidFileName)}
        let data=try JSONEncoder().encode(value)
        guard data.count<=2048 else{throw CocoaError(.fileWriteOutOfSpace)}
        try data.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
}
