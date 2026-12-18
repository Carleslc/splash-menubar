import Foundation

/// The interface is in English, or in Spanish when Spanish is the user's first preferred language.
enum Language {
    static let spanish = (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("es")
}

/// The text in the interface's language: `tr("Stop", "Detener")`.
func tr(_ english: String, _ spanish: String) -> String {
    Language.spanish ? spanish : english
}
