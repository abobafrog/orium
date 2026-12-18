import Foundation

@main struct TrustedDevicesChecks {
    static func main() throws {
        let expiry=Date(timeIntervalSince1970:1900000000)
        var record=RegisteredDevice(id:"fixture",fingerprint:"SHA256:fixture",expires:expiry,approvalID:"fixture-approval",publicKey:"ssh-ed25519 FIXTURE",state:"active")
        let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.timeZone=TimeZone(secondsFromGMT:0);formatter.dateFormat="yyyyMMddHHmmss'Z'"
        let authorized="expiry-time=\"\(formatter.string(from:expiry))\" ssh-ed25519 FIXTURE zvyaz-device:fixture-approval"
        let now=expiry.addingTimeInterval(-3600)
        precondition(record.status(now:now,authorized:nil)=="Файл SSH-ключей не проверен")
        precondition(record.status(now:now,authorized:"")=="Совпадающая запись SSH-ключа не найдена")
        precondition(record.status(now:now,authorized:authorized)=="Запись SSH-ключа и срок совпадают")
        precondition(record.status(now:expiry,authorized:authorized).contains("истёк"))
        precondition(record.displayName=="Устройство")
        precondition(record.kind == .unknown)
        record.deviceKind="iphone"
        precondition(record.displayName=="iPhone" && record.kind == .iphone)
        precondition(!record.matchesStoredGrant("# "+authorized))
        precondition(!record.status(now:expiry,authorized:authorized).contains("маршрут остановлен"))
        precondition(!record.status(now:now,authorized:authorized).contains("разрешён"))
        precondition(record.canRestore(now: now, authorized: authorized))
        precondition(!record.canRestore(now: now, authorized: ""))
        let reissued = RegisteredDevice(id:"new", fingerprint:record.fingerprint, expires:expiry,
                                        approvalID:record.approvalID, publicKey:record.publicKey)
        precondition(record.sharesGrant(with: reissued))
        precondition(!record.sharesGrant(with: RegisteredDevice(id:"unknown", fingerprint:record.fingerprint, expires:expiry)))
        precondition(PairingGrantPolicy.containsKey("ssh-ed25519 FIXTURE", authorized: "ssh-ed25519\tFIXTURE comment"))
        precondition(!PairingGrantPolicy.containsKey("ssh-ed25519 FIXTURE", authorized: "# ssh-ed25519 FIXTURE"))
        precondition(!record.matchesStoredGrant("missing-" + authorized))
        record.state = "preparing"
        var disk = try JSONEncoder().encode(record)
        for failCredential in [true, false] {
            var reachedRegistry = false
            do {
                try record.persistRoute(writeCredential: {
                    if failCredential { throw CocoaError(.fileWriteUnknown) }
                }, save: { _ in
                    reachedRegistry = true
                    throw CocoaError(.fileWriteUnknown)
                })
                preconditionFailure("write should fail")
            } catch is CocoaError {}
            precondition(reachedRegistry != failCredential)
            record = try JSONDecoder().decode(RegisteredDevice.self, from: disk)
            precondition(!record.canRestore(now: now, authorized: authorized))
        }
        try record.persistRoute(writeCredential: {}, save: { disk = try JSONEncoder().encode($0) })
        record = try JSONDecoder().decode(RegisteredDevice.self, from: disk)
        precondition(record.canRestore(now: now, authorized: authorized))
        record.state="revoking"
        record.name="Мой iPhone"
        let restored=try JSONDecoder().decode(RegisteredDevice.self,from:JSONEncoder().encode(record))
        precondition(restored.name==record.name && restored.state=="revoking" && restored.kind == .iphone)
        precondition(restored.status(now:now,authorized:authorized).contains("Отзыв"))
        record.name=nil
        let oldData=try JSONEncoder().encode(record)
        let legacy=try JSONDecoder().decode(RegisteredDevice.self,from:oldData)
        precondition(legacy.name == nil)
        var object=try JSONSerialization.jsonObject(with:oldData) as! [String:Any]
        object.removeValue(forKey:"deviceKind")
        let withoutKind=try JSONDecoder().decode(RegisteredDevice.self,from:JSONSerialization.data(withJSONObject:object))
        precondition(withoutKind.kind == .unknown && withoutKind.displayName == "Устройство")
        precondition(RegisteredDevice.checkedName("  Рабочий телефон  ")=="Рабочий телефон")
        precondition(RegisteredDevice.checkedName("\n ")==nil)
        precondition(RegisteredDevice.checkedName("a\nb")==nil)
        precondition(RegisteredDevice.checkedName(String(repeating:"a",count:81))==nil)
        precondition(RegisteredDevice.checkedName(String(repeating:"a",count:80)) != nil)
        print("Trusted devices: compatibility, persistence, names, expiry and OS grant checks passed")
    }
}
