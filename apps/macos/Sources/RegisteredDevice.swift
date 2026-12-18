import Foundation

struct RegisteredDevice: Codable, Identifiable {
    let id: String
    let fingerprint: String
    let expires: Date
    var name:String? = nil
    var deviceKind:String? = nil
    var approvalID:String? = nil
    var publicKey:String? = nil
    var state:String? = nil
    var issuerReservation:String? = nil
    var issuerInstallation:String? = nil
}

extension RegisteredDevice {
    enum Kind:String,CaseIterable,Identifiable {
        case unknown,iphone,ipad
        var id:String {rawValue}
        var title:String {switch self {case .unknown:"Тип не указан";case .iphone:"iPhone";case .ipad:"iPad"}}
        var symbol:String {switch self {case .unknown:"questionmark.circle";case .iphone:"iphone";case .ipad:"ipad"}}
    }
    var kind:Kind {Kind(rawValue:deviceKind ?? "") ?? .unknown}
    var displayName:String {name?.isEmpty == false ? name! : kind == .unknown ? "Устройство":kind.title}
    func matchesStoredGrant(_ authorized:String?)->Bool {
        guard let authorized,let key=publicKey,let marker=approvalID else{return false}
        return PairingGrantPolicy.matches(publicKey:key,approvalID:marker,expires:expires,authorized:authorized)
    }
    func sharesGrant(with other: RegisteredDevice) -> Bool {
        guard let publicKey, let approvalID else { return false }
        return publicKey == other.publicKey && approvalID == other.approvalID
    }

    var incomplete: Bool { state == "preparing" || state == "revoking" }

    func canRestore(now: Date, authorized: String?) -> Bool {
        guard expires > now, !incomplete else { return false }
        if publicKey == nil && approvalID == nil { return state == nil }
        return matchesStoredGrant(authorized)
    }

    // Only the durable registry may make a staged credential restorable.
    func persistRoute(writeCredential: () throws -> Void,
                      save: (RegisteredDevice) throws -> Void) throws {
        guard state == "preparing" else { throw CocoaError(.fileWriteUnknown) }
        try writeCredential()
        var staged = self
        staged.state = "awaiting-profile"
        try save(staged)
    }

    func status(now:Date,authorized:String?)->String {
        if state == "preparing" { return "Сопряжение прервано. Повторите его или отзовите доступ." }
        if state == "revoking" {return "Отзыв не завершён: удаление SSH-ключа не подтверждено"}
        guard authorized != nil else{return "Файл SSH-ключей не проверен"}
        guard matchesStoredGrant(authorized) else{return "Совпадающая запись SSH-ключа не найдена"}
        if expires<=now {return "Срок в записи SSH-ключа истёк"}
        return state == "awaiting-profile" ? "Запись ключа совпадает; получение профиля не подтверждено":"Запись SSH-ключа и срок совпадают"
    }
    var expiryText:String {Self.formattedDate(expires)}
    static func formattedDate(_ date:Date)->String {
        let formatter=DateFormatter();formatter.locale=Locale(identifier:"ru_RU");formatter.timeZone = .current
        formatter.dateFormat="dd.MM.yyyy, HH:mm (zzz)"
        return formatter.string(from:date)
    }
    static func checkedName(_ input:String)->String? {
        let value=input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty,value.utf8.count<=80,!value.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}) else{return nil}
        return value
    }
}
