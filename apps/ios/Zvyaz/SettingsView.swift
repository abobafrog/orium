import SwiftUI
import UniformTypeIdentifiers

struct DeviceSettingsView: View {
    @ObservedObject var model: ConnectionModel
    var onToggle:(()->Void)? = nil
    @ObservedObject private var activity=ConnectionActivityController.shared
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
            Section {ZHero(eyebrow:"DEVICE SETTINGS",title:model.displayName,detail:model.hostSystemName+" · подключение и доверие",symbol:model.hostPlatform.symbol,color:.cyan)}.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:0,leading:0,bottom:0,trailing:0))
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red).accessibilityIdentifier("settings.error") }
            }
            Section {
                LabeledContent("Пользователь", value: model.profile.username.isEmpty ? "Не настроен" : model.profile.username)
                Label(model.statusLabel, systemImage: model.connected ? "checkmark.shield" : "circle.dashed")
                LabeledContent("Компьютер",value:model.displayName)
                LabeledContent("Система",value:model.hostSystemName)
                Button(model.connectionRequested ? "Отключить устройство":"Подключить устройство") {
                    if let onToggle {onToggle()}else if model.connectionRequested {model.disconnect()}else{Task{await model.connect()}}
                }.accessibilityIdentifier("device.connection.toggle")
            } header: { Text("Ваше подключение") }
            Section("Автоподключение") {
                Toggle("Подключаться при открытии", isOn: Binding(get: { model.automaticConnection }, set: { model.setAutomaticConnection($0) }))
                    .accessibilityIdentifier("connection.automatic")
                Text("Автоматически подключаться к этому компьютеру при открытии ORIUM. Доступ подтверждается Face ID или кодом. После ручного отключения подключитесь вручную, чтобы возобновить автоподключение.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Face ID") {
                Toggle("Запоминать на 30 минут", isOn: Binding(get: { model.remembersDeviceAuthorization }, set: { model.setRemembersDeviceAuthorization($0) }))
                    .accessibilityIdentifier("connection.rememberAuthorization")
                Text("После Face ID или кода ORIUM не спрашивает подтверждение повторно для этого компьютера в течение 30 минут, включая возврат после блокировки телефона. Смена профиля, ручное отключение и перезапуск приложения сбрасывают подтверждение. SSH-ключ компьютера проверяется при каждом подключении.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Сопряжение") {
                NavigationLink("QR-сопряжение") { PairingView(model: model) }
                Text("Приглашение создаётся в ORIUM Host для macOS. Для Linux пока используется отдельный профиль. JSON-профиль не является QR-приглашением.").font(.caption)
            }
            Section("Профиль подключения") {
                Text("Импортируйте профиль компьютера и сверьте его SSH-отпечаток. Существующий ключ iPhone сохранится.").font(.subheadline).foregroundStyle(ZColor.muted)
                Button { importing = true } label: { Label("Импортировать профиль…", systemImage: "square.and.arrow.down") }
                if !model.profile.host_fingerprint.isEmpty {
                    LabeledContent("SSH-ключ компьютера") { Image(systemName: "key.horizontal").foregroundStyle(ZColor.accent) }
                    Text(model.profile.host_fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                }
                DisclosureGroup("Ручные параметры") {
                    TextField("wss://relay.example.com", text: $model.profile.relay.relay_url).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Route", text: $model.profile.relay.route).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Token iPhone", text: $model.profile.relay.token)
                    TextField("Пользователь SSH", text: $model.profile.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("SHA256:… с вашего компьютера", text: $model.profile.host_fingerprint).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Параметры сохраняются кнопкой «Сохранить» в рабочей среде ниже.").font(.caption)
                }
            }.disabled(model.connectionRequested)
            Section("Прямое подключение по LAN") {
                if model.connectionRequested {
                    Text("Чтобы выбрать другой режим, сначала остановите текущее подключение. Сохранённые ключи и профиль останутся на месте.").font(.caption)
                    Button("Остановить подключение и выбрать режим") {model.disconnect()}.accessibilityIdentifier("lan.disconnect-to-edit")
                }
                if model.connected { LabeledContent("Сейчас используется",value:model.confirmedTransportLabel).accessibilityIdentifier("connection.route") }
                Text("LAN работает в одной Wi-Fi сети с компьютером. Через мобильный интернет используется Relay.").font(.caption).foregroundStyle(.secondary)
                Button(lanDiscovery.searching ? "Поиск…":"Найти ORIUM Host в сети"){lanDiscovery.start()}.disabled(lanDiscovery.searching)
                ForEach(lanDiscovery.candidates){candidate in Button{directAddress=candidate.address;lanDiscovery.stop()}label:{VStack(alignment:.leading){Text(candidate.name);Text(candidate.address).font(.caption.monospaced())}}}
                Text(lanDiscovery.message).font(.caption).foregroundStyle(.secondary)
                TextField("Частный адрес компьютера и порт",text:$directAddress).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(model.connectionRequested).accessibilityIdentifier("lan.endpoint")
                Button("Использовать LAN") {
                    guard DirectEndpoint.valid(directAddress) else {directError="Укажите числовой частный IP и порт. Имена, публичные и wildcard-адреса запрещены.";return}
                    model.profile.direct_address=directAddress;model.profile.relay_fallback=false;model.save();directError=nil
                }.disabled(model.connectionRequested)
                Button("LAN с резервным Relay") {
                    guard DirectEndpoint.valid(directAddress) else {directError="Укажите частный числовой адрес и порт.";return}
                    model.profile.direct_address=directAddress;model.profile.relay_fallback=true;model.save();directError=nil
                }.disabled(model.connectionRequested || model.profile.relay.route.isEmpty || model.profile.relay.token.isEmpty)
                Button("Использовать Relay") {model.profile.direct_address=nil;model.profile.relay_fallback=false;model.save();directError=nil}.disabled(model.connectionRequested)
                Text(model.profile.direct_address == nil ? "Выбран Relay":model.profile.relay_fallback == true ? "Сначала LAN, при недоступности сети — Relay":"Выбрано прямое SSH-подключение").font(.caption)
                if let directError {Text(directError).font(.caption).foregroundStyle(.orange)}
                Text("На компьютере должен быть явно включён LAN endpoint ORIUM Host. SSH pin и ключ iPhone проверяются как прежде. Резервный Relay включается только отдельной кнопкой. Переход возможен при сетевом сбое до получения SSH-ключа компьютера; ошибка host key или авторизации не обходится. Уже работающая сессия не прерывается ради выбора LAN. VPN, маршруты и службы приложение не меняет.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Dynamic Island и экран блокировки") {
                if activity.deviceID == model.deviceID {
                    Button("Убрать карточку ORIUM") {activity.stop()}
                } else if activity.deviceID != nil {
                    Text("Сейчас активна карточка другого устройства. Сначала закройте её в настройках того устройства.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Показать карточку подключения") {activity.start(model)}.disabled(!model.connected)
                }
                if let error=activity.error {Text(error).foregroundStyle(.secondary)}
                Text("Карточка показывает имя компьютера и последнее подтверждение связи на экране блокировки. В фоне состояние может устареть; Live Activity не удерживает SSH. Включается только вручную.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Ключ iPhone для этого компьютера") {
                if model.profile.private_key.isEmpty && model.scopedStorage("identity") != "identity" {
                    Button("Использовать существующий ключ iPhone"){confirmReuseKey=true}
                }
                Button(model.publicKey.isEmpty ? "Создать ключ устройства" : "Заменить ключ устройства") { confirmKey = true }
                    .accessibilityIdentifier(model.publicKey.isEmpty ? "identity.create" : "identity.replace").disabled(model.connectionRequested)
                if !model.publicKey.isEmpty { Text(model.publicKey).font(.caption.monospaced()).textSelection(.enabled).accessibilityIdentifier("identity.public-key") }
                Text("Публичный ключ нужно явно разрешить на компьютере. Приватный ключ хранится в Keychain.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Рабочая среда") {
                TextField("Порты: 8000,5173", text: $ports).keyboardType(.numbersAndPunctuation)
                TextField("Имя tmux-сессии", text: Binding(get: { model.profile.tmux_session ?? "" }, set: { model.profile.tmux_session = $0.isEmpty ? nil : $0 })).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Сохранить") { savePorts() }
            }.disabled(model.connectionRequested)
            Section {
                Button("Удалить локальный профиль", role: .destructive) { confirmErase = true }
                Text("Удаляется только профиль этого компьютера на iPhone. Остальные устройства сохраняются. Для полного отзыва доступа дополнительно отзовите route на Relay и ключ SSH на компьютере.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .listSectionSpacing(20).scrollContentBackground(.hidden).background(ZBackdrop())
        .navigationTitle(model.displayName).navigationBarTitleDisplayMode(.inline)
        .tint(ZColor.accent)
        .onDisappear{lanDiscovery.stop()}
        .onAppear { ports = model.profile.allowed_ports.map(String.init).joined(separator: ",");directAddress=model.profile.direct_address ?? "" }
        .confirmationDialog("Использовать существующий ключ этого iPhone?",isPresented:$confirmReuseKey) {
            Button("Использовать ключ"){model.reusePhoneIdentity()}
        }message:{Text("Ключ будет скопирован только между защищёнными записями Keychain на этом iPhone. Прежний профиль сохранится. На новом компьютере разрешается только публичная часть; приватный ключ не передаётся.")}
        .confirmationDialog("Создать новый ключ? Прежний доступ потребует повторного разрешения на компьютере.", isPresented: $confirmKey) { Button("Создать") { Task { await model.generateIdentity() } } }
        .confirmationDialog("Удалить профиль с этого iPhone?", isPresented: $confirmErase) { Button("Удалить локальный профиль", role: .destructive) { model.erase() } }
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
    private func savePorts() {
        let parts = ports.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let parsed = parts.compactMap(UInt16.init)
        guard parts.count == parsed.count, parsed.count <= 8, !parsed.contains(0) else { model.error = "Укажите не более восьми портов от 1 до 65535."; return }
        model.profile.allowed_ports = Array(Set(parsed)).sorted(); model.save()
    }
    enum ImportError: Error { case invalid }
}
