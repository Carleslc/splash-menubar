import Foundation

/// A name for the Splash servers it matches: those on `port`, or those whose parent's command line contains `parent`.
struct NameRule: Codable, Equatable {
    var port: Int?
    var parent: String?
    var name: String

    func matches(port: Int, parentCommand: String) -> Bool {
        if let rulePort = self.port, rulePort != port { return false }
        if let text = parent, !text.isEmpty, !parentCommand.contains(text) { return false }
        return self.port != nil || !(parent ?? "").isEmpty
    }
}

/// The user's names for their servers, in ~/Library/Application Support/Splash Menu Bar/names.json:
///
///     { "names": [ { "port": 8080, "name": "Chat" }, { "parent": "my-launcher.js", "name": "Agents" } ] }
///
/// The first rule that matches wins. The file is read again whenever it changes, so it can be edited by hand.
@MainActor
final class Names {
    private struct File: Codable { var names: [NameRule] }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Splash Menu Bar/names.json")

    private(set) var rules: [NameRule] = []
    private var loadedDate: Date?

    init() { reload() }

    /// Reads the file again if it changed since the last read.
    func reload() {
        let date = (try? FileManager.default.attributesOfItem(atPath: Names.url.path))?[.modificationDate] as? Date
        guard date != loadedDate else { return }
        loadedDate = date
        guard let data = try? Data(contentsOf: Names.url) else { rules = []; return }
        rules = (try? JSONDecoder().decode(File.self, from: data))?.names ?? rules
    }

    func name(port: Int, parentCommand: String) -> String? {
        rules.first { $0.matches(port: port, parentCommand: parentCommand) }?.name
    }

    /// Names the servers on `port`: renames the rule that matches them if there is one, otherwise adds a rule for
    /// the port. An empty name removes that rule.
    func setName(_ name: String, port: Int, parentCommand: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = rules.firstIndex(where: { $0.matches(port: port, parentCommand: parentCommand) }) {
            if name.isEmpty { rules.remove(at: index) } else { rules[index].name = name }
        } else if !name.isEmpty {
            rules.append(NameRule(port: port, parent: nil, name: name))
        }
        try FileManager.default.createDirectory(at: Names.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(File(names: rules)).write(to: Names.url, options: .atomic)
        loadedDate = (try? FileManager.default.attributesOfItem(atPath: Names.url.path))?[.modificationDate] as? Date
    }
}
