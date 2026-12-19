import XCTest

final class ZvyazUITests: XCTestCase {
    @MainActor
    private func launchRussian(_ app: XCUIApplication) {
        app.launchArguments += ["-AppleLanguages", "(ru)", "-orium.language", "ru"]
        app.launch()
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testEnglishNavigationAndLanguagePersistence() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        snapshot(app, "en-home")
        navigate(app, "Terminal")
        app.buttons["Terminal Settings"].tap()
        snapshot(app, "en-terminal")
        app.buttons["Done"].tap()
        navigate(app, "Projects")
        snapshot(app, "en-projects")
        navigate(app, "Tools")
        snapshot(app, "en-tools")
        navigate(app, "Settings")
        snapshot(app, "en-settings")
        app.buttons["language.picker"].tap()
        app.buttons["Русский"].tap()
        XCTAssertTrue(app.staticTexts["Внешний вид"].waitForExistence(timeout: 5))
        app.buttons["appearance.picker"].tap()
        XCTAssertTrue(app.buttons["Системная"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Светлая"].exists)
        app.buttons["Тёмная"].tap()
        app.terminate()
        app.launch()
        navigate(app, "Настройки")
        XCTAssertTrue(app.staticTexts["Внешний вид"].waitForExistence(timeout: 5))
        app.buttons["language.picker"].tap()
        app.buttons["Системный"].tap()
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        app.buttons["appearance.picker"].tap()
        XCTAssertTrue(app.buttons["System"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Light"].exists)
        app.buttons["Dark"].tap()
        navigate(app, "Tools")
        tapVisible(app, app.buttons["Files"])
        XCTAssertTrue(app.buttons["files.openPath"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["files.upload"].isEnabled)
        XCTAssertTrue(app.staticTexts["My Mac"].exists)
        snapshot(app, "en-files")
    }
    #endif

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testWidgetAndNotificationSettingsExplainPersonalTeamLimits() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Settings UI smoke uses Simulator; physical acceptance remains manual.")
        #else
        let app=XCUIApplication();app.launchArguments=["-appearance","dark"];launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Настройки")
        let widget = app.descendants(matching: .any)["widget.launchOnly"]
        for _ in 0..<4 where !widget.exists { app.swipeUp() }
        XCTAssertTrue(widget.exists)
        XCTAssertTrue(app.descendants(matching: .any)["push.unavailable"].exists)
        XCTAssertFalse(app.switches["Имя и статус в виджете"].exists)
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
        launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        navigate(app, "Терминал")
        XCTAssertTrue(app.otherElements["terminal.empty"].waitForExistence(timeout: 5) || app.staticTexts["Терминал"].exists)
        navigate(app, "Проекты")
        XCTAssertTrue(app.staticTexts["Добавьте первый проект"].waitForExistence(timeout: 5))
        openDeviceSettings(app)

        // Never replace an existing identity. On a fresh test Simulator this
        // exercises SwiftUI -> C ABI -> real Rust Ed25519 -> real Keychain.
        let create = app.buttons["identity.create"]
        let key = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "ssh-ed25519 ")).firstMatch
        let details = app.buttons["identity.details"]
        for _ in 0..<12 where !create.isHittable && !details.isHittable { app.swipeUp() }
        if create.exists {
            create.tap()
            XCTAssertTrue(app.staticTexts["Создать ключ на iPhone?"].waitForExistence(timeout: 5))
            app.buttons["Создать"].tap()
        }
        tapVisible(app, details)
        XCTAssertTrue(key.waitForExistence(timeout: 10))
        let publicKey = key.label
        XCTAssertTrue(publicKey.hasPrefix("ssh-ed25519 "))

        app.terminate()
        launchRussian(app)
        openDeviceSettings(app)
        let restored = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "ssh-ed25519 ")).firstMatch
        tapVisible(app, app.buttons["identity.details"])
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
        XCTAssertEqual(restored.label, publicKey)
        #endif
    }
    @MainActor
    func testToolFavoriteSwipeRoundTrip() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        launchRussian(app)
        navigate(app, "Инструменты")
        let files = app.buttons["Файлы"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        files.swipeRight()
        let remove = app.buttons["Убрать из избранного"]
        let add = app.buttons["В избранное"]
        let wasFavorite = remove.waitForExistence(timeout: 1)
        let first = wasFavorite ? remove : add
        let reverse = wasFavorite ? add : remove
        if first.exists { first.tap() }
        files.press(forDuration: 1)
        XCTAssertTrue(reverse.waitForExistence(timeout: 4))
        reverse.tap()
        #endif
    }

    @MainActor
    func testRedesignStatesAndAppearanceScreenshots() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Screenshots use a Simulator without real connection credentials.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", "dark"]
        launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        snapshot(app, "01-home-dark")
        navigate(app, "Терминал")
        XCTAssertTrue(app.buttons["Поиск в терминале"].exists)
        app.buttons["Поиск в терминале"].tap()
        XCTAssertTrue(app.textFields["terminal.search"].exists)
        snapshot(app, "02-terminal-empty")
        app.buttons["Настройки терминала"].tap()
        XCTAssertTrue(app.steppers.firstMatch.waitForExistence(timeout: 5))
        snapshot(app, "03-terminal-appearance")
        app.buttons["Готово"].tap()
        navigate(app, "Проекты")
        XCTAssertTrue(app.staticTexts["Добавьте первый проект"].waitForExistence(timeout: 5))
        snapshot(app, "04-projects")
        app.buttons["Настроить порты"].tap()
        XCTAssertTrue(app.textFields["Порты, например 8000, 5173"].waitForExistence(timeout: 5))
        snapshot(app, "project-ports")
        app.buttons["Готово"].tap()
        navigate(app, "Настройки")
        XCTAssertTrue(app.staticTexts["Внешний вид"].waitForExistence(timeout: 5))
        snapshot(app, "05-settings")
        app.terminate()
        app.launchArguments = ["-appearance", "light"]
        launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        snapshot(app, "06-home-light")
        app.terminate()
        app.launchArguments = ["-appearance", "dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        snapshot(app, "07-home-dynamic-type")
        for _ in 0..<8 where !app.buttons["connection.toggle"].isHittable {app.swipeUp()}
        XCTAssertTrue(app.buttons["connection.toggle"].isHittable,"Connection action unreachable at maximum Dynamic Type")
        snapshot(app,"08-home-accessibility-action")
        let secondary = app.buttons["device.settings"]
        for _ in 0..<8 where !secondary.isHittable { app.swipeUp() }
        XCTAssertTrue(secondary.isHittable, "Alternative setup must remain reachable")
        XCTAssertEqual(app.buttons["connection.toggle"].label, "По QR-коду")
        secondary.tap()
        XCTAssertTrue(app.buttons["device.connection.toggle"].waitForExistence(timeout: 8))
        app.terminate()
        app.launchArguments = ["-appearance", "dark"]
        launchRussian(app)
        #endif
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testLandscapeTerminalAccessibility() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        navigate(app, "Терминал")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 10), .completed)
        for label in ["Поиск в терминале", "Настройки терминала", "Полный экран"] {
            XCTAssertTrue(app.buttons[label].isHittable, label)
        }
        snapshot(app, "terminal-landscape-accessibility")
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .textClipped])
    }
    #endif

    @MainActor
    func testLandscapeLayoutScreenshots() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Landscape screenshots run on Simulator without real credentials.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", "dark"]
        launchRussian(app)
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
        try app.performAccessibilityAudit(for: [.textClipped])
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    @MainActor
    func testTerminalTabsPersistAndCloseWithoutDeletingOtherTabs() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Offline UI intent test is Simulator-only; physical SSH acceptance is manual.")
        #else
        let app = XCUIApplication(); launchRussian(app)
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
        app.terminate(); launchRussian(app); navigate(app, "Терминал")
        let restored = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        restored.tap(); app.buttons["Закрыть вкладку терминала"].tap()
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "продолжат работать")).firstMatch.exists)
        app.alerts.buttons["Отсоединить"].tap()
        XCTAssertFalse(restored.exists)
        XCTAssertTrue(app.buttons["terminal.tab.0"].exists)
        app.terminate(); launchRussian(app); navigate(app, "Терминал")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch.exists)
        #endif
    }

    @MainActor
    func testMonitorEmptyStateHasNoInventedMetrics() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Monitor UI smoke runs on Simulator; physical snapshot is manual.")
        #else
        let app = XCUIApplication(); launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        navigate(app, "Инструменты")
        tapVisible(app, app.buttons["Состояние компьютера"])
        XCTAssertTrue(app.staticTexts["Обзор системы"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["monitor.refresh"].exists)
        snapshot(app, "12-monitor-empty")
        tapVisible(app, app.buttons["Снимок процессов"])
        XCTAssertTrue(app.buttons["monitor.refresh"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["monitor.refresh"].isEnabled)
        #endif
    }

    @MainActor
    func testPortInspectorEmptyState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Port UI smoke is Simulator-only; real device acceptance is manual.")
        #else
        let app = XCUIApplication(); launchRussian(app)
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
        let app=XCUIApplication();launchRussian(app);navigate(app,"Инструменты");app.buttons["Снимок экрана"].tap()
        let refresh=app.buttons["screen.preview.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout:5));XCTAssertFalse(refresh.isEnabled)
        XCTAssertTrue(app.staticTexts["Экран ещё не получен"].exists)
        snapshot(app,"28-screen-preview-disabled")
        #endif
    }
    @MainActor
    func testComputerMenuAndEditorCancel() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator only")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", "light"]
        launchRussian(app)
        let menu = app.buttons["Управление компьютерами"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        for (index, label) in ["Добавить компьютер", "Переименовать"].enumerated() {
            menu.tap()
            let action = app.buttons[label]
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            if index == 0 { snapshot(app, "computer-menu") }
            action.tap()
            let cancel = app.buttons["Отмена"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            snapshot(app, index == 0 ? "computer-add" : "computer-rename")
            cancel.tap()
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
        }
        #endif
    }

    @MainActor
    func testFleetShowsOnlyRealDisconnectedState() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated empty Fleet navigation is Simulator-only")
        #else
        let app = XCUIApplication()
        launchRussian(app)
        app.buttons["Управление компьютерами"].tap()
        let fleet = app.buttons["Все компьютеры"]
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
        let app=XCUIApplication();launchRussian(app);navigate(app,"Инструменты");let git=app.buttons["Git Center"]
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
        let app=XCUIApplication();launchRussian(app)
        navigate(app,"Настройки")
        XCTAssertTrue(app.buttons["appearance.picker"].exists || app.otherElements["appearance.picker"].exists)
        XCTAssertFalse(app.switches["connection.automatic"].exists)
        XCTAssertFalse(app.buttons["device.connection.toggle"].exists)
        openDeviceSettings(app)
        XCTAssertTrue(app.buttons["device.connection.toggle"].waitForExistence(timeout:5))
        let automatic = app.switches["connection.automatic"]
        for _ in 0..<4 where !automatic.isHittable { app.swipeUp() }
        XCTAssertTrue(automatic.isHittable)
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
        let app = XCUIApplication(); launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        openDeviceSettings(app)
        // A swipe during sheet presentation can leave the switch under the
        // navigation bar even when the row itself reports isHittable.
        func authorizationSwitch() -> XCUIElement {
            let item = app.switches["connection.rememberAuthorization"]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            let bounds = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 110)
            for _ in 0..<6 {
                if item.isHittable && bounds.contains(item.frame) { break }
                if item.frame.minY < bounds.minY { app.swipeDown(velocity: .slow) }
                else { app.swipeUp(velocity: .slow) }
            }
            XCTAssertTrue(item.isHittable)
            XCTAssertTrue(bounds.contains(item.frame))
            return item
        }
        let toggle = authorizationSwitch()
        XCTAssertTrue(toggle.exists)
        let initial = toggle.value as? String
        XCTAssertNotNil(initial)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (toggle.value as? String) != initial }, object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        app.terminate(); launchRussian(app); openDeviceSettings(app)
        let restored = authorizationSwitch()
        XCTAssertNotEqual(restored.value as? String, initial)
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let reset = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (restored.value as? String) == initial }, object: restored)
        XCTAssertEqual(XCTWaiter.wait(for: [reset], timeout: 5), .completed)
        snapshot(app, "face-id-thirty-minutes")
        #endif
    }

    @MainActor
    func testAutoConnectionPreferenceOnUnconfiguredSimulator() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Opt-in test must never change physical device preferences.")
        #else
        let app=XCUIApplication(); launchRussian(app)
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
        app.terminate(); launchRussian(app); openDeviceSettings(app)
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
        let app=XCUIApplication(); launchRussian(app)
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
        let app=XCUIApplication(); launchRussian(app)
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
        let app=XCUIApplication();launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout:10))
        navigate(app,"Инструменты")
        let docker = app.buttons["Remote Docker"]
        // SwiftUI materializes rows in the developer section as we scroll.
        for _ in 0..<4 {
            if docker.exists && docker.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(docker.waitForExistence(timeout: 5))
        docker.tap()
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
        let app=XCUIApplication();launchRussian(app)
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
        let app=XCUIApplication();launchRussian(app)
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
        let app=XCUIApplication();launchRussian(app)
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
        let settings = app.buttons.matching(identifier:"device.settings").firstMatch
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

extension ZvyazUITests {
    @MainActor
    func testHomeShortcutsAndSetupOnUnconfiguredDevice() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a Simulator without a configured connection.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", "dark"]
        launchRussian(app)
        let action = app.buttons["connection.toggle"]
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        XCTAssertEqual(action.label, "По QR-коду")
        XCTAssertFalse(app.descendants(matching: .any)["connection.route"].exists)
        XCTAssertFalse(app.staticTexts["SSH RTT"].exists)
        snapshot(app, "home-setup")
        XCTAssertFalse(app.buttons["home.files"].exists)
        action.tap()
        let scan = app.buttons["pairing.scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        XCTAssertFalse(scan.isEnabled)
        snapshot(app, "pairing-steps")
        app.buttons["Готово"].tap()
        tapVisible(app, app.buttons["device.settings"])
        XCTAssertTrue(app.buttons["device.connection.toggle"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["device.connection.toggle"].isEnabled)
        app.buttons["Готово"].tap()
        navigate(app, "Инструменты")
        tapVisible(app, app.buttons["Снимок экрана"])
        XCTAssertTrue(app.buttons["screen.preview.refresh"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        snapshot(app, "tools-grouped")
        #endif
    }

    @MainActor
    func testFilesBrowserRequiresSSHAndDoesNotInventDirectoryEntries() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Files empty UI runs on Simulator without real credentials.")
        #else
        let app = XCUIApplication(); launchRussian(app)
        XCTAssertTrue(app.buttons["connection.toggle"].waitForExistence(timeout: 10))
        navigate(app, "Инструменты")
        tapVisible(app, app.buttons["Файлы"])
        XCTAssertTrue(app.buttons["files.openPath"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Открытая папка на компьютере"].exists)
        XCTAssertFalse(app.buttons["files.openPath"].isEnabled)
        XCTAssertFalse(app.buttons["files.upload"].isEnabled)
        XCTAssertTrue(app.staticTexts["Нет элементов или папка ещё не открыта"].exists)
        snapshot(app, "files-empty-sftp")
        #endif
    }
}
