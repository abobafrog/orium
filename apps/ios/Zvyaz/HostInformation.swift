import Foundation
import SwiftUI

struct HostInformation: Decodable, Equatable {
    let version: UInt8
    let device_id: String
    let operating_system: String
    let binary_architecture: String
    let host_version: String
    let protocol_min: UInt16
    let protocol_max: UInt16
    let capabilities: [String]
    var valid: Bool {
        version == 1 && device_id.utf8.count == 32 && device_id.utf8.allSatisfy{(48...57).contains($0) || (97...102).contains($0)} &&
        ["macos","windows","linux"].contains(operating_system) && identifier(binary_architecture,32) && identifier(host_version,48) &&
        protocol_min > 0 && protocol_min <= 1 && protocol_max >= 1 && protocol_max <= 1024 &&
        capabilities.count <= 64 && Set(capabilities).count == capabilities.count && capabilities.allSatisfy{identifier($0,64)}
    }
    private func identifier(_ value:String,_ limit:Int)->Bool {
        !value.isEmpty && value.utf8.count<=limit && value.utf8.allSatisfy{(48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0)}
    }
    var osName:String {switch operating_system {case "macos":"macOS";case "linux":"Linux";case "windows":"Windows";default:"Неизвестно"}}
    func supports(_ name:String)->Bool {valid && capabilities.contains(name)}
    static func parse(_ text:String)->HostInformation? {
        guard text.utf8.count<=8192,let data=text.data(using:.utf8),let value=try? JSONDecoder().decode(Self.self,from:data),value.valid else {return nil}
        return value
    }
}
struct HostInformationSection:View {
    @ObservedObject var model:ConnectionModel
    var body:some View {
        Section("ORIUM Host") {
            LabeledContent("Система компьютера",value:model.hostSystemName)
            if !model.hasNativeMacTools {Text("Подробные сведения компонента пока доступны только на macOS.").font(.caption).foregroundStyle(.secondary)}
            Button(model.hostInformationBusy ? "Получение…":"Запросить сведения о компьютере") {model.inspectHostInformation()}
                .disabled(!model.connected || model.hostInformationBusy || !model.hasNativeMacTools).accessibilityIdentifier("host.information.refresh")
            if let error=model.hostInformationError {Text(error).font(.caption).foregroundStyle(.secondary)}
            if let info=model.hostInformation,info.operating_system==model.hostPlatform.rawValue {
                LabeledContent("Система",value:info.osName)
                LabeledContent("Архитектура компонента",value:info.binary_architecture)
                LabeledContent("Версия Host",value:info.host_version)
                LabeledContent("Протокол",value:"1")
                if let date=model.hostInformationDate {Text("Получено: \(date.formatted(date:.abbreviated,time:.standard))\(model.connected ? "":" · сохранённый ответ")").font(.caption).foregroundStyle(.secondary)}
                DisclosureGroup("Возможности компонента") {
                    ForEach(info.capabilities,id:\.self){Text($0).font(.caption.monospaced()).textSelection(.enabled)}
                    if info.capabilities.isEmpty {Text("Компонент не объявил возможности")}
                }
                Text("Идентификатор установки не заменяет проверку SSH-ключа. Возможности компонента не предоставляют новых разрешений.").font(.caption).foregroundStyle(.secondary)
            } else {Text("Сведения запрашиваются через уже проверенное SSH-соединение. Старые версии Host могут не поддерживать этот запрос.").font(.caption).foregroundStyle(.secondary)}
        }
    }
}
