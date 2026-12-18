import Foundation
import Combine

struct DeviceRecord:Codable,Identifiable,Equatable {
    var id:UUID
    var localizedName: String {
        legacyStorage && name == "Мой Mac" ? L("My Mac") : name
    }
    var name:String
    var group:String
    var legacyStorage:Bool
    var lastConnected:Date?
    var valid:Bool { !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && name.utf8.count<=120 && group.utf8.count<=64 && !(name+group).unicodeScalars.contains{CharacterSet.controlCharacters.contains($0)} }
}
struct DeviceRegistry:Codable {
    var version=1
    var selected:UUID
    var devices:[DeviceRecord]
    var valid:Bool {version==1 && !devices.isEmpty && devices.count<=8 && Set(devices.map(\.id)).count==devices.count && devices.filter(\.legacyStorage).count==1 && devices.contains{$0.id==selected} && devices.allSatisfy(\.valid)}
}

@MainActor final class DeviceHub:ObservableObject {
    @Published private(set) var registry:DeviceRegistry
    @Published var error:String?
    @Published private(set) var onlineIDs=Set<UUID>()
    private var safeToWrite=false
    private var foreground=false
    private var models:[UUID:ConnectionModel]=[:]
    private var subscriptions:[UUID:AnyCancellable]=[:]
    private let storageAccount:String
    init(storageAccount:String="orium.device-hub.v1") {
        self.storageAccount=storageAccount
        let original=DeviceRecord(id:UUID(),name:"Мой Mac",group:"",legacyStorage:true)
        registry=DeviceRegistry(selected:original.id,devices:[original])
        do {
            if let data=try KeychainStore.load(account:storageAccount) {
                guard data.count<=16384 else {throw HubError.invalid}
                let saved=try JSONDecoder().decode(DeviceRegistry.self,from:data)
                guard saved.valid else {throw HubError.invalid}
                registry=saved;safeToWrite=true
            } else {safeToWrite=true;try persist(registry)}
        } catch {self.error=L("Couldn’t read the device list. The existing profile is available. The damaged list won’t be overwritten.")}
    }
    var selectedRecord:DeviceRecord {registry.devices.first{$0.id==registry.selected} ?? registry.devices[0]}
    var activeModel:ConnectionModel {model(for:selectedRecord)}
    func refreshLocalizedNames() {
        for record in registry.devices where record.legacyStorage {
            models[record.id]?.displayName = record.localizedName
        }
    }

    func model(for record:DeviceRecord)->ConnectionModel {
        if let model=models[record.id] {return model}
        let model=ConnectionModel(deviceID:record.id,legacyStorage:record.legacyStorage,displayName:record.localizedName)
        models[record.id]=model
        model.load(allowAutomaticStartup:record.id==registry.selected);model.setForeground(foreground)
        subscriptions[record.id]=model.$status.removeDuplicates().sink{[weak self] value in
            guard let self else{return}
            if value=="connected" {if !self.onlineIDs.contains(record.id){self.onlineIDs.insert(record.id)}}
            else if self.onlineIDs.contains(record.id) {self.onlineIDs.remove(record.id)}
            if value=="connected",let index=self.registry.devices.firstIndex(where:{$0.id==record.id}) {
                var updated=self.registry;updated.devices[index].lastConnected=Date()
                do {try self.persist(updated);self.registry=updated}catch{self.error=L("Couldn’t save the connection time.")}
            }
        }
        return model
    }
    func select(_ id:UUID) {
        guard registry.devices.contains(where:{$0.id==id}) else {return}
        guard registry.selected != id else { return }
        var updated=registry;updated.selected=id
        do {
            try persist(updated)
            models.values.forEach { $0.forgetDeviceAuthorization() }
            registry=updated
        }catch{self.error=L("Couldn’t save the selected device.")}
    }
    func add(name:String,group:String) {
        guard registry.devices.count<8 else {error=L("Save up to 8 devices and connect to 4 at once.");return}
        var updated=registry
        let record=DeviceRecord(id:UUID(),name:name.trimmingCharacters(in:.whitespacesAndNewlines),group:group.trimmingCharacters(in:.whitespacesAndNewlines),legacyStorage:false)
        guard record.valid else {error=L("Use up to 120 bytes for the name and 64 for the group. Avoid control characters.");return}
        updated.devices.append(record);updated.selected=record.id
        do {
            try persist(updated)
            models.values.forEach { $0.forgetDeviceAuthorization() }
            registry=updated;error=nil
        }catch{self.error=L("Couldn’t save the new device.")}
    }
    func rename(_ record:DeviceRecord,name:String,group:String) {
        guard let index=registry.devices.firstIndex(where:{$0.id==record.id}) else{return}
        var updated=registry;updated.devices[index].name=name.trimmingCharacters(in:.whitespacesAndNewlines);updated.devices[index].group=group.trimmingCharacters(in:.whitespacesAndNewlines)
        do {try persist(updated);registry=updated;models[record.id]?.displayName=updated.devices[index].localizedName;error=nil}catch{self.error=L("Couldn’t save the name or group. Check the length and Keychain access.")}
    }
    func toggle(_ record:DeviceRecord) {
        let target=model(for:record)
        if target.connectionRequested {target.disconnect();return}
        guard models.values.filter({$0.connectionRequested}).count<4 else {error=L("Four connections are already open. Disconnect one first.");return}
        Task { [weak self] in
            guard let self else{return}
            guard self.models.values.filter({$0.connectionRequested}).count<4 else {self.error=L("Four connections are already open.");return}
            await target.connect()
        }
    }
    func setForeground(_ value:Bool) {
        foreground=value
        // Switching devices never closes or reuses another model's handle.
        for model in models.values {model.setForeground(value)}
    }
    private func persist(_ value:DeviceRegistry) throws {
        guard safeToWrite,value.valid else {throw HubError.invalid}
        let data=try JSONEncoder().encode(value);guard data.count<=16384 else {throw HubError.invalid}
        try KeychainStore.save(data,account:storageAccount)
    }
    private enum HubError:Error {case invalid}
}
