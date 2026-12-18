import Foundation
import SwiftUI

enum AppLanguage {
    static let key = "orium.language"

    static func resolve(_ selection: String, preferred: [String] = Locale.preferredLanguages) -> String {
        let code = selection == "system" ? preferred.first ?? "en" : selection
        return Locale(identifier: code).language.languageCode?.identifier == "ru" ? "ru" : "en"
    }

    static var current: String {
        resolve(UserDefaults.standard.string(forKey: key) ?? "system")
    }

    static var locale: Locale { Locale(identifier: current) }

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
        let english = catalogs["en"]?.localizedString(forKey: key, value: nil, table: "Localizable")
            ?? key.components(separatedBy: " (alternate)").first ?? key
        guard language == "ru" else { return english }
        return catalogs["ru"]?.localizedString(forKey: key, value: english, table: "Localizable") ?? english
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
