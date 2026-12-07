import SwiftUI

struct ServerDoctorView: View {
    @ObservedObject var model: ConnectionModel
    @State private var selected: UInt16 = 0
    @State private var running = false
    @State private var result: HTTPDiagnosticResult?
    @State private var failure: String?
    @State private var measured: Date?
    @State private var task: Task<Void, Never>?
    @State private var request = UUID()
    private var allowed: [UInt16] { Array(Set(model.profile.allowed_ports)).sorted() }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ZHero(eyebrow:"SERVICE HEALTH",title:"Server Doctor",detail:model.displayName+" · диагностика проектов",symbol:"stethoscope",color:.orange)
                Text("Проверка HTTP через существующий SSH-туннель. Никаких изменений конфигурации.").foregroundStyle(ZColor.muted)
                if allowed.isEmpty { Text("Сначала добавьте разрешённый порт в настройках подключения.") }
                else { Picker("Порт проекта", selection: $selected) { ForEach(allowed, id: \.self) { Text(verbatim: String($0)).tag($0) } } }
                Label(model.connected ? "SSH подключён" : "SSH не подключён", systemImage: model.connected ? "checkmark.shield" : "network.slash")
                Text(model.tunnels[selected] == nil ? "Туннель выбранного порта недоступен." : "Локальный listener туннеля создан. HTTP проверяется отдельно.").font(.callout)
                Button(running ? "Проверка…" : "Проверить HTTP") { check() }.buttonStyle(.borderedProminent)
                    .disabled(running || !model.connected || model.tunnels[selected] == nil).accessibilityIdentifier("doctor.check")
                if running { Button("Отменить") { cancel() } }
                if let result {
                    Text("HTTP \(String(result.status))").font(.title2.monospaced().bold())
                    Text("До заголовков ответа: \(String(result.milliseconds)) мс").font(.subheadline.monospaced())
                    Text(result.advice)
                }
                if let failure { ZFailure(message: failure) }
                if let measured { Text("Проверено: \(measured.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(ZColor.muted) }
                Text("Запрос HEAD / без cookies и авторизации. Перенаправления не выполняются, тело ответа не сохраняется. Время ответа включает SSH/Relay и обработку сервером — это не ping.").font(.caption).foregroundStyle(ZColor.muted)
            }.padding(20)
        }.background(ZBackdrop()).navigationTitle("Диагностика сайта").navigationBarTitleDisplayMode(.inline)
            .onAppear { if !allowed.contains(selected) { selected = allowed.first ?? 0 } }
            .onChange(of: selected) { _, _ in cancel() }
            .onChange(of: model.tunnels) { _, _ in cancel() }
            .onChange(of: model.connected) { _, _ in cancel() }
            .onDisappear { cancel() }
    }
    private func cancel() {
        request = UUID(); task?.cancel(); task = nil; running = false
        result = nil; failure = nil; measured = nil
    }
    private func check() {
        guard allowed.contains(selected), model.connected, let local = model.tunnels[selected] else { return }
        cancel(); running = true
        let token = request
        task = Task { @MainActor in
            defer { if request == token { running = false; task = nil } }
            do {
                let value = try await HTTPDiagnostic.check(localPort: local)
                guard !Task.isCancelled, request == token else { return }
                result = value; measured = Date()
            } catch {
                guard !Task.isCancelled, request == token else { return }
                if (error as? URLError)?.code == .timedOut { failure = "HTTP не ответил за 6 секунд. Проверьте сервер проекта на компьютере и состояние соединения." }
                else { failure = "HTTP-ответ не получен. Проверьте, запущен ли сервер на разрешённом порту компьютера. Причину процесса или конфликт порта эта проверка не устанавливает." }
                measured = Date()
            }
        }
    }
}
