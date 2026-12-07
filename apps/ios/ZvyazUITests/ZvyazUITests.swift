import XCTest

final class ZvyazUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testWidgetAndNotificationSettingsExplainPersonalTeamLimits() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Settings UI smoke uses Simulator; physical acceptance remains manual.")
        #else
        let app=XCUIApplication();app.launchArguments=["-appearance","dark"];app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Настройки")
        let widget=app.switches["Показывать последний статус в виджете"]
        for _ in 0..<6 where !widget.isHittable {app.swipeUp()}
        XCTAssertTrue(widget.exists)
        XCTAssertFalse(widget.isEnabled,"Personal Team must not claim a configured shared container")
        XCTAssertTrue(app.staticTexts["Удалённые уведомления пока недоступны"].exists)
        snapshot(app,"monitor-widget-notifications-personal-team")
        #endif
    }

    @MainActor
    func testNativeNavigationAndKeychainIdentitySurvivesRelaunch() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Identity creation smoke test runs only on Simulator; physical device acceptance is manual.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        navigate(app, "Терминал")
        XCTAssertTrue(app.otherElements["terminal.empty"].waitForExistence(timeout: 5) || app.staticTexts["Терминал готов к работе"].exists)
        navigate(app, "Проекты")
        XCTAssertTrue(app.staticTexts["Добавьте первый проект"].waitForExistence(timeout: 5))
        openDeviceSettings(app)

        // Never replace an existing identity. On a fresh test Simulator this
        // exercises SwiftUI -> C ABI -> real Rust Ed25519 -> real Keychain.
        let create = app.buttons["identity.create"]
        let key = app.staticTexts["identity.public-key"]
        for _ in 0..<12 where !create.isHittable && !key.isHittable { app.swipeUp() }
        if create.exists {
            create.tap()
            app.buttons["Создать"].tap()
        }
        XCTAssertTrue(key.waitForExistence(timeout: 10))
        let publicKey = key.label
        XCTAssertTrue(publicKey.hasPrefix("ssh-ed25519 "))

        app.terminate()
        app.launch()
        openDeviceSettings(app)
        let restored = app.staticTexts["identity.public-key"]
        for _ in 0..<12 where !restored.isHittable { app.swipeUp() }
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
        XCTAssertEqual(restored.label, publicKey)
        #endif
    }
    @MainActor
    func testRedesignStatesAndAppearanceScreenshots() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Screenshots use a Simulator without real connection credentials.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        snapshot(app, "01-home-dark")
        navigate(app, "Терминал")
        XCTAssertTrue(app.buttons["Поиск в терминале"].exists)
        app.buttons["Поиск в терминале"].tap()
        XCTAssertTrue(app.textFields["terminal.search"].exists)
        snapshot(app, "02-terminal-empty")
        app.buttons["Настройки терминала"].tap()
        XCTAssertTrue(app.staticTexts["История вывода ограничена 1000 строками и не записывается на диск."].waitForExistence(timeout: 5))
        snapshot(app, "03-terminal-appearance")
        app.buttons["Готово"].tap()
        navigate(app, "Проекты")
        XCTAssertTrue(app.staticTexts["Добавьте первый проект"].waitForExistence(timeout: 5))
        snapshot(app, "04-projects")
        navigate(app, "Настройки")
        XCTAssertTrue(app.staticTexts["Внешний вид"].waitForExistence(timeout: 5))
        snapshot(app, "05-settings")
        app.terminate()
        app.launchArguments = ["-appearance", "light"]
        app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        snapshot(app, "06-home-light")
        app.terminate()
        app.launchArguments = ["-appearance", "dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        snapshot(app, "07-home-dynamic-type")
        for _ in 0..<8 where !app.buttons["connection.toggle"].isHittable {app.swipeUp()}
        XCTAssertTrue(app.buttons["connection.toggle"].isHittable,"Connection action unreachable at maximum Dynamic Type")
        snapshot(app,"08-home-accessibility-action")
        app.terminate()
        app.launchArguments = ["-appearance", "dark"]
        app.launch()
        #endif
    }

    @MainActor
    func testLandscapeLayoutScreenshots() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Landscape screenshots run on Simulator without real credentials.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 10), .completed)
        // Navigation waits for UIKit quiescence after the orientation change.
        navigate(app, "Терминал")
        navigate(app, "Устройства")
        snapshot(app, "08-home-landscape")
        navigate(app, "Терминал")
        XCTAssertTrue(app.buttons["Поиск в терминале"].exists)
        snapshot(app, "09-terminal-landscape")
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    @MainActor
    func testTerminalTabsPersistAndCloseWithoutDeletingOtherTabs() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Offline UI intent test is Simulator-only; physical SSH acceptance is manual.")
        #else
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        navigate(app, "Терминал")
        XCTAssertTrue(app.buttons["terminal.tab.0"].exists)
        // Clean up only tabs owned by an interrupted earlier Simulator test.
        for _ in 0..<4 {
            let stale = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.tab.' AND label BEGINSWITH 'ui_'")).firstMatch
            if !stale.exists { break }
            stale.tap(); app.buttons["Закрыть вкладку терминала"].tap(); app.alerts.buttons["Отсоединить"].tap()
        }
        app.buttons["Новая терминальная сессия"].tap()
        let name = "ui_" + String(UUID().uuidString.prefix(8)).lowercased()
        let field = app.alerts.textFields.firstMatch
        field.tap(); field.typeText(name)
        app.alerts.buttons["Открыть"].tap()
        let tab = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        snapshot(app, "10-terminal-tabs")
        app.buttons["Полный экран"].tap()
        XCTAssertTrue(app.buttons["Выйти из полного экрана"].exists)
        XCTAssertFalse(app.tabBars.buttons["Главная"].isHittable)
        XCTAssertFalse(app.tabBars.buttons["Устройства"].isHittable)
        XCTAssertFalse(app.buttons["Командная палитра"].isHittable)
        snapshot(app, "11-terminal-fullscreen")
        app.buttons["Выйти из полного экрана"].tap()
        app.terminate(); app.launch(); navigate(app, "Терминал")
        let restored = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        restored.tap(); app.buttons["Закрыть вкладку терминала"].tap()
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "продолжат работать")).firstMatch.exists)
        app.alerts.buttons["Отсоединить"].tap()
        XCTAssertFalse(restored.exists)
        XCTAssertTrue(app.buttons["terminal.tab.0"].exists)
        app.terminate(); app.launch(); navigate(app, "Терминал")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch.exists)
        #endif
    }

    @MainActor
    func testMonitorEmptyStateHasNoInventedMetrics() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Monitor UI smoke runs on Simulator; physical snapshot is manual.")
        #else
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Мониторинг")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Обзор системы"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["monitor.refresh"].isEnabled)
        snapshot(app, "12-monitor-empty")
        #endif
    }

    @MainActor
    func testPortInspectorEmptyState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Port UI smoke is Simulator-only; real device acceptance is manual.")
        #else
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        navigate(app,"Инструменты")
        let ports=app.buttons["Порты компьютера"]
        for _ in 0..<4 where !ports.isHittable {app.swipeUp()}
        ports.tap()
        XCTAssertTrue(app.textFields["Порт, PID или процесс"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Проверить порты"].isEnabled)
        snapshot(app, "13-port-inspector-empty")
        #endif
    }

    @MainActor
    func testScreenPreviewRequiresConnectedHostAndNeverCapturesAutomatically() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Disconnected permission UI fixture is Simulator-only")
        #else
        let app=XCUIApplication();app.launch();navigate(app,"Инструменты");app.buttons["Экран"].tap()
        let refresh=app.buttons["screen.preview.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout:5));XCTAssertFalse(refresh.isEnabled)
        XCTAssertTrue(app.staticTexts["Экран ещё не получен"].exists)
        snapshot(app,"28-screen-preview-disabled")
        #endif
    }
    @MainActor
    func testFleetShowsOnlyRealDisconnectedState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated empty Fleet navigation is Simulator-only")
        #else
        let app=XCUIApplication();app.launch();let fleet=app.buttons["fleet.open"]
        for _ in 0..<4 where !fleet.isHittable {app.swipeUp()}
        XCTAssertTrue(fleet.waitForExistence(timeout:5));fleet.tap()
        XCTAssertTrue(app.staticTexts["Все устройства"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["Нет системного замера. Подключитесь и обновите показатели."].exists)
        snapshot(app,"29-fleet-disconnected")
        #endif
    }
    @MainActor
    func testGitNeedsExplicitRepositoryAndConnection() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Unconfigured Git UI is Simulator-only")
        #else
        let app=XCUIApplication();app.launch();navigate(app,"Инструменты");let git=app.buttons["Git Center"]
        for _ in 0..<4 where !git.isHittable {app.swipeUp()};git.tap()
        XCTAssertTrue(app.textFields["git.path"].waitForExistence(timeout:5));XCTAssertFalse(app.buttons["git.refresh"].isEnabled)
        XCTAssertTrue(app.staticTexts["Откройте репозиторий"].exists);snapshot(app,"30-git-unconfigured")
        #endif
    }
    @MainActor
    func testAppSettingsAndDeviceSettingsAreSeparate() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Navigation fixture uses Simulator only")
        #else
        let app=XCUIApplication();app.launch()
        navigate(app,"Настройки")
        XCTAssertTrue(app.buttons["appearance.picker"].exists || app.otherElements["appearance.picker"].exists)
        XCTAssertFalse(app.switches["connection.automatic"].exists)
        XCTAssertFalse(app.buttons["device.connection.toggle"].exists)
        openDeviceSettings(app)
        XCTAssertTrue(app.buttons["device.connection.toggle"].waitForExistence(timeout:5))
        XCTAssertTrue(app.switches["connection.automatic"].exists)
        XCTAssertFalse(app.buttons["appearance.picker"].exists)
        snapshot(app,"26-device-settings")
        app.buttons["Готово"].tap()
        navigate(app,"Настройки")
        XCTAssertFalse(app.buttons["device.connection.toggle"].exists)
        snapshot(app,"27-application-settings")
        #endif
    }
    @MainActor
    func testThirtyMinuteFaceIDPreferencePersistsOnSimulator() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Never change physical-device authentication preferences from a UI test.")
        #else
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        openDeviceSettings(app)
        let toggle = app.switches["connection.rememberAuthorization"]
        for _ in 0..<6 {
            if toggle.isHittable && toggle.frame.maxY < app.windows.firstMatch.frame.maxY - 100 { break }
            app.swipeUp()
        }
        XCTAssertTrue(toggle.exists)
        let initial = toggle.value as? String
        XCTAssertNotNil(initial)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (toggle.value as? String) != initial }, object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        app.terminate(); app.launch(); openDeviceSettings(app)
        let restored = app.switches["connection.rememberAuthorization"]
        for _ in 0..<6 {
            if restored.isHittable && restored.frame.maxY < app.windows.firstMatch.frame.maxY - 100 { break }
            app.swipeUp()
        }
        XCTAssertNotEqual(restored.value as? String, initial)
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        snapshot(app, "face-id-thirty-minutes")
        #endif
    }

    @MainActor
    func testAutoConnectionPreferenceOnUnconfiguredSimulator() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Opt-in test must never change physical device preferences.")
        #else
        let app=XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        openDeviceSettings(app)
        let toggle=app.switches["connection.automatic"]
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.exists)
        let initial=toggle.value as? String
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (toggle.value as? String) != initial }, object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        snapshot(app,"14-auto-connect-enabled")
        app.terminate(); app.launch(); openDeviceSettings(app)
        let restored=app.switches["connection.automatic"]
        for _ in 0..<4 where !restored.isHittable { app.swipeUp() }
        XCTAssertNotEqual(restored.value as? String,initial)
        snapshot(app,"14-auto-connect-settings")
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        #endif
    }

    @MainActor
    func testServerDoctorDisconnectedState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Doctor UI test is Simulator-only.")
        #else
        let app=XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Инструменты")
        let doctor=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","Server Doctor")).firstMatch
        for _ in 0..<4 where !doctor.isHittable { app.swipeUp() }
        doctor.tap()
        XCTAssertTrue(app.buttons["doctor.check"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["doctor.check"].isEnabled)
        XCTAssertTrue(app.staticTexts["SSH не подключён"].exists)
        snapshot(app,"15-server-doctor-empty")
        #endif
    }

    @MainActor
    func testToolsHistoryDiagnosticsAndPalette() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Tools UI test runs on Simulator without real credentials.")
        #else
        let app=XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Инструменты")
        tapVisible(app, app.buttons["История подключений"])
        XCTAssertTrue(app.buttons["Очистить историю"].waitForExistence(timeout:5))
        snapshot(app,"16-connection-history")
        app.navigationBars.buttons.firstMatch.tap()
        tapVisible(app, app.buttons["Диагностика подключения"])
        XCTAssertTrue(app.buttons["Экспортировать отчёт"].waitForExistence(timeout:5))
        snapshot(app,"17-safe-diagnostics")
        app.buttons["Командная палитра"].tap()
        let search=app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout:5))
        search.tap(); search.typeText("Server")
        XCTAssertTrue(app.buttons["Server Doctor"].waitForExistence(timeout:5))
        snapshot(app,"18-command-palette")
        app.buttons["Закрыть"].tap()
        #endif
    }

    @MainActor
    func testDockerReadOnlyEmptyState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Docker UI fixture is Simulator-only.")
        #else
        let app=XCUIApplication();app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Инструменты");app.buttons["Remote Docker"].tap()
        XCTAssertTrue(app.buttons["docker.refresh"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["docker.refresh"].isEnabled)
        XCTAssertTrue(app.textFields["Контейнер, образ или порт"].exists)
        snapshot(app,"19-docker-read-only")
        #endif
    }

    @MainActor
    func testProcessesReadOnlyState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Process UI fixture runs only on Simulator.")
        #else
        let app=XCUIApplication();app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Инструменты");app.buttons["Процессы"].tap()
        XCTAssertTrue(app.buttons["processes.refresh"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["processes.refresh"].isEnabled)
        XCTAssertTrue(app.textFields["PID или имя процесса"].exists)
        snapshot(app,"20-processes-read-only")
        #endif
    }

    @MainActor
    func testWorkspaceUnconfiguredState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Workspace UI smoke is Simulator-only.")
        #else
        let app=XCUIApplication();app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Инструменты");tapVisible(app, app.buttons["Рабочие пространства"])
        XCTAssertTrue(app.buttons["Создать пространство"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Создать пространство"].isEnabled)
        snapshot(app,"21-workspaces-empty")
        #endif
    }

    @MainActor
    func testQuickCommandsUnconfiguredState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Quick command UI test must not execute on physical device.")
        #else
        let app=XCUIApplication();app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Инструменты");tapVisible(app, app.buttons["Быстрые команды"])
        XCTAssertTrue(app.buttons["Добавить команду"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Добавить команду"].isEnabled)
        XCTAssertTrue(app.staticTexts["Сохранённых команд пока нет"].exists)
        snapshot(app,"22-quick-commands-empty")
        #endif
    }

    @MainActor
    private func tapVisible(_ app:XCUIApplication,_ element:XCUIElement) {
        for _ in 0..<12 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout:5))
        XCTAssertTrue(element.isHittable)
        element.tap()
    }
    @MainActor
    private func openDeviceSettings(_ app:XCUIApplication) {
        navigate(app,"Устройства")
        let settings=app.buttons.matching(identifier:"device.settings").firstMatch
        for _ in 0..<8 where !settings.isHittable {app.swipeUp()}
        XCTAssertTrue(settings.waitForExistence(timeout:5))
        settings.tap()
    }
    @MainActor
    private func navigate(_ app: XCUIApplication, _ title: String) {
        let phoneTab = app.tabBars.buttons[title]
        if phoneTab.exists { phoneTab.tap(); return }
        // iPad uses the native floating top tab bar, not XCUIElementTypeTabBar.
        let tabletTab = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(tabletTab.waitForExistence(timeout: 5))
        tabletTab.tap()
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

}
