import Foundation

enum AppLanguage: String {
    case english = "en"
    case german = "de"

    static var current: Self {
        let stored = UserDefaults.standard.string(forKey: "interfaceLanguage") ?? ""
        return Self(rawValue: stored) ?? .english
    }

    var locale: Locale { Locale(identifier: rawValue) }

    var displayName: String { locale.localizedString(forLanguageCode: rawValue)?.capitalized(with: locale) ?? rawValue }

    func text(_ key: String) -> String {
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

struct ServerFailure: LocalizedError, Codable {
    let key: String
    let arguments: [String]

    init(_ key: String, _ arguments: String...) {
        self.key = key
        self.arguments = arguments
    }

    func description(in language: AppLanguage) -> String {
        String(format: language.text(key), locale: language.locale, arguments: arguments)
    }

    var errorDescription: String? { description(in: .current) }
}

extension Report {
    var isActive: Bool {
        message == "running" || message.hasPrefix(AppLanguage.german.text("Running") + " · TCP ")
    }

    func title(in language: AppLanguage) -> String {
        if let failure { return failure.description(in: language) }
        switch message {
        case "stopped", AppLanguage.german.text("Stopped"):
            return language.text("Stopped")
        case "starting", AppLanguage.german.text("Starting Samba…"):
            return language.text("Starting Samba…")
        default:
            if isActive {
                let number = port.map(String.init) ?? String(message.split(separator: " ").last ?? "")
                return language.text("Running") + " · TCP " + number
            }
            return language == .english ? englishMessage ?? message : message
        }
    }
}
