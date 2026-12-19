import Foundation
import SwiftUI

enum AppLanguage {
    static let key = "orium.language"

    static func resolve(_ selection: String, preferred: [String] = Locale.preferredLanguages) -> String {
        let code = selection == "system" ? preferred.first ?? "en" : selection
        return Locale(identifier: code).language.languageCode?.identifier == "ru" ? "ru" : "en"
    }

    // Rendering a chart can request hundreds of labels per update. Read defaults
    // and resolve the system language only at startup and when preferences change.
    private final class Preference: @unchecked Sendable {
        private let lock = NSLock()
        private var value = "en"
        var language: String { lock.withLock { value } }

        init() {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(refresh), name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            center.addObserver(self, selector: #selector(refresh), name: NSLocale.currentLocaleDidChangeNotification, object: nil)
            refresh()
        }

        @objc private func refresh() {
            let language = AppLanguage.resolve(UserDefaults.standard.string(forKey: AppLanguage.key) ?? "system")
            lock.withLock { value = language }
        }
    }

    private static let preference = Preference()
    static var current: String { preference.language }

    static var locale: Locale { Locale(identifier: current) }

    static func byteString(fromByteCount bytes: Int64, countStyle: ByteCountFormatStyle.Style,
                           language: String = current) -> String {
        bytes.formatted(.byteCount(style: countStyle).locale(Locale(identifier: language)))
    }

    // Resolve resources once, including for frequently updated monitoring charts.
    private static let catalogs: [String: Bundle] = {
        var bundles: [String: Bundle] = [:]
        for code in ["en", "ru"] {
            if let url = Bundle.main.url(forResource: code, withExtension: "lproj") {
                bundles[code] = Bundle(url: url)
            }
        }
        return bundles
    }()

    static func translation(_ key: String, language: String) -> String {
        if language == "ru", let russian = catalogs["ru"]?.localizedString(forKey: key, value: nil, table: "Localizable"), russian != key {
            return russian
        }
        return catalogs["en"]?.localizedString(forKey: key, value: nil, table: "Localizable")
            ?? key.components(separatedBy: " (alternate)").first ?? key
    }
}

// Only catalog templates are format strings. User and server data are arguments.
func L(_ key: String, _ arguments: String...) -> String {
    let template = AppLanguage.translation(key, language: AppLanguage.current)
    return arguments.isEmpty ? template : String(format: template, arguments: arguments)
}

struct LanguagePicker: View {
    @AppStorage(AppLanguage.key) private var selection = "system"
    var body: some View {
        Picker(L("Language"), selection: $selection) {
            Text(L("Use System Language")).tag("system")
            Text(verbatim: "English").tag("en")
            Text(verbatim: "Русский").tag("ru")
        }
        .accessibilityIdentifier("language.picker")
    }
}
