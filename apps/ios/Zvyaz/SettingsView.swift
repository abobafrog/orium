import SwiftUI
import UniformTypeIdentifiers

struct DeviceSettingsView: View {
    @ObservedObject var model: ConnectionModel
    var onToggle:(()->Void)? = nil
    var showWorkspace = false
    @ObservedObject private var activity=ConnectionActivityController.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var importing = false
    @State private var confirmErase = false
    @State private var confirmKey = false
    @State private var confirmReuseKey=false
    @State private var ports = ""
    @State private var directAddress = ""
    @State private var directError:String?
    @StateObject private var lanDiscovery=LANDiscovery()
    var body: some View {
        Form {
            if showWorkspace { workspace }
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red).accessibilityIdentifier("settings.error") }
            }
            Section {
                if !model.profile.username.isEmpty { LabeledContent("Пользователь", value: model.profile.username) }
                if typeSize.isAccessibilitySize {
                    Text(model.statusLabel).lineLimit(1).minimumScaleFactor(0.65)
                } else {
                    Label(model.statusLabel, systemImage: model.connected ? "checkmark.shield" : "circle.dashed")
                }
                if model.hasConnectionProfile { LabeledContent("Система", value: model.hostSystemName) }
                Button(model.connectionRequested ? (model.connected ? "Отключиться" : "Отменить") : "Подключиться") {
                    if let onToggle {onToggle()}else if model.connectionRequested {model.disconnect()}else{Task{await model.connect()}}
                }.lineLimit(1).minimumScaleFactor(0.65).accessibilityIdentifier("device.connection.toggle").disabled(!model.connectionRequested && !model.hasConnectionProfile)
            }
            Section {
                NavigationLink { PairingView(model: model) } label: {
                    Text("По QR-коду").lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Section("Ключ iPhone") {
                if model.profile.private_key.isEmpty && model.scopedStorage("identity") != "identity" {
                    Button("Использовать существующий ключ iPhone"){confirmReuseKey=true}
                }
                Button(model.profile.private_key.isEmpty ? "Создать ключ устройства" : "Заменить ключ устройства") { confirmKey = true }
                    .accessibilityIdentifier(model.profile.private_key.isEmpty ? "identity.create" : "identity.replace").disabled(model.connectionRequested)
                if !model.publicKey.isEmpty {
                    DisclosureGroup("Публичный ключ") {
                        Text(model.publicKey).font(.caption.monospaced()).textSelection(.enabled).accessibilityIdentifier("identity.public-key")
                    }.accessibilityIdentifier("identity.details")
                }
            }
            Section {
                Button { importing = true } label: { Label("Импортировать профиль…", systemImage: "square.and.arrow.down") }
                if !model.profile.host_fingerprint.isEmpty {
                    DisclosureGroup("Сверить отпечаток компьютера") {
                        Text(model.profile.host_fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                DisclosureGroup("Ручные параметры") {
                    TextField("wss://relay.example.com", text: $model.profile.relay.relay_url).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Route", text: $model.profile.relay.route).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Token iPhone", text: $model.profile.relay.token)
                    TextField("Пользователь SSH", text: $model.profile.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("SHA256:… с вашего компьютера", text: $model.profile.host_fingerprint).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("После изменения нажмите «Сохранить» в разделе «Рабочая среда».").font(.caption)
                }
            }.disabled(model.connectionRequested)
            Section {
                Toggle("Подключаться при открытии", isOn: Binding(get: { model.automaticConnection }, set: { model.setAutomaticConnection($0) }))
                    .accessibilityIdentifier("connection.automatic")
                Toggle("Запоминать вход на 30 минут", isOn: Binding(get: { model.remembersDeviceAuthorization }, set: { model.setRemembersDeviceAuthorization($0) }))
                    .accessibilityIdentifier("connection.rememberAuthorization")
                Text("При блокировке доступ сохраняется до конца этих 30 минут.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("Способ подключения") {
                    if model.connectionRequested {
                        Button("Отключиться для изменения") {model.disconnect()}.accessibilityIdentifier("lan.disconnect-to-edit")
                    }
                    if model.connected { LabeledContent("Сейчас используется",value:model.confirmedTransportLabel).accessibilityIdentifier("connection.route") }
                    Button(lanDiscovery.searching ? "Поиск…":"Найти компьютер в сети"){lanDiscovery.start()}.disabled(lanDiscovery.searching)
                    ForEach(lanDiscovery.candidates){candidate in Button{directAddress=candidate.address;lanDiscovery.stop()}label:{VStack(alignment:.leading){Text(candidate.name);Text(candidate.address).font(.caption.monospaced())}}}
                    Text(lanDiscovery.message).font(.caption).foregroundStyle(.secondary)
                    TextField("Частный адрес компьютера и порт",text:$directAddress).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(model.connectionRequested).accessibilityIdentifier("lan.endpoint")
                    Button("Только локальная сеть") {
                        guard DirectEndpoint.valid(directAddress) else {directError="Укажите числовой частный IP и порт. Имена, публичные и wildcard-адреса запрещены.";return}
                        model.profile.direct_address=directAddress;model.profile.relay_fallback=false;model.save();directError=nil
                    }.disabled(model.connectionRequested)
                    Button("Локальная сеть с резервом") {
                        guard DirectEndpoint.valid(directAddress) else {directError="Укажите частный числовой адрес и порт.";return}
                        model.profile.direct_address=directAddress;model.profile.relay_fallback=true;model.save();directError=nil
                    }.disabled(model.connectionRequested || model.profile.relay.route.isEmpty || model.profile.relay.token.isEmpty)
                    Button("Через сервер") {model.profile.direct_address=nil;model.profile.relay_fallback=false;model.save();directError=nil}.disabled(model.connectionRequested)
                    LabeledContent("Выбрано", value: model.profile.direct_address == nil ? "Через сервер":model.profile.relay_fallback == true ? "Локальная сеть с резервом":"Только локальная сеть").font(.caption)
                    if let directError {Text(directError).font(.caption).foregroundStyle(.orange)}
                }
            }
            Section("Экран блокировки") {
                if activity.deviceID == model.deviceID {
                    Button("Убрать карточку ORIUM") {activity.stop()}
                } else if activity.deviceID != nil {
                    Text("Сначала закройте карточку другого компьютера.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Показать карточку подключения") {activity.start(model)}.disabled(!model.connected)
                }
                if let error=activity.error {Text(error).foregroundStyle(.secondary)}
                Text("Будут видны имя и статус компьютера.").font(.caption).foregroundStyle(.secondary)
            }
            if !showWorkspace { workspace }
            Section {
                Button("Удалить локальный профиль", role: .destructive) { confirmErase = true }
                Text("Удаление профиля не отзывает доступ на компьютере.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .listSectionSpacing(20).scrollContentBackground(.hidden).background(ZBackdrop())
        .navigationTitle(model.displayName).navigationBarTitleDisplayMode(.inline)
        .tint(ZColor.accent)
        .onDisappear{lanDiscovery.stop()}
        .onAppear { ports = model.profile.allowed_ports.map(String.init).joined(separator: ",");directAddress=model.profile.direct_address ?? "" }
        .confirmationDialog("Использовать существующий ключ этого iPhone?",isPresented:$confirmReuseKey, titleVisibility: .visible) {
            Button("Использовать ключ"){model.reusePhoneIdentity()}
        }message:{Text("Ключ будет скопирован только между защищёнными записями Keychain на этом iPhone. Прежний профиль сохранится. На новом компьютере разрешается только публичная часть; приватный ключ не передаётся.")}
        .confirmationDialog(model.profile.private_key.isEmpty ? "Создать ключ на iPhone?" : "Заменить ключ на iPhone?", isPresented: $confirmKey, titleVisibility: .visible) {
            Button(model.profile.private_key.isEmpty ? "Создать" : "Заменить") { Task { await model.generateIdentity() } }
        } message: {
            Text(model.profile.private_key.isEmpty
                 ? "Приватный ключ останется на этом iPhone."
                 : "Прежний ключ будет заменён. Для подключения потребуется разрешить новый ключ на компьютере.")
        }
        .confirmationDialog("Удалить профиль с этого iPhone?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Удалить локальный профиль", role: .destructive) { model.erase() }
        } message: {
            Text("Удаление профиля не отзывает доступ на компьютере. Для отзыва откройте «Устройства» в ORIUM Host.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get(); let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65536 else { throw ImportError.invalid }
                model.importProfile(try Data(contentsOf: url))
                ports = model.profile.allowed_ports.map(String.init).joined(separator: ",")
            } catch { model.error = "Не удалось импортировать профиль JSON." }
        }
    }
    private var workspace: some View {
        Section("Рабочая среда") {
                TextField("Порты, например 8000, 5173", text: $ports).keyboardType(.numbersAndPunctuation)
                TextField("Имя сессии терминала", text: Binding(get: { model.profile.tmux_session ?? "" }, set: { model.profile.tmux_session = $0.isEmpty ? nil : $0 })).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Сохранить") { savePorts() }
            }.disabled(model.connectionRequested)
    }
    private func savePorts() {
        let parts = ports.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let parsed = parts.compactMap(UInt16.init)
        guard parts.count == parsed.count, parsed.count <= 8, !parsed.contains(0) else { model.error = "Укажите не более восьми портов от 1 до 65535."; return }
        model.profile.allowed_ports = Array(Set(parsed)).sorted(); model.save()
    }
    enum ImportError: Error { case invalid }
}
