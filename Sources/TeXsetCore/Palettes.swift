import Foundation

/// One symbol in a LaTeX palette.
public struct PaletteItem: Hashable, Sendable, Identifiable {
    public static let placeholder = "\u{2026}"

    public var id: String { palette + "/" + name }
    public var palette: String
    public var name: String
    public var latexCode: String
    public var isEnvironment: Bool
    public var numberOfArguments: Int
    public var requires: String?
    public var argumentToken: String?
    public var argumentTokenDefault: String?
    public var argumentTokenRemoveBraces: Bool
    /// The PDF picture of the symbol.
    public var imageURL: URL?

    public init(palette: String, name: String, latexCode: String? = nil, isEnvironment: Bool = false, numberOfArguments: Int = 0,
                requires: String? = nil, argumentToken: String? = nil, argumentTokenDefault: String? = nil,
                argumentTokenRemoveBraces: Bool = false, imageURL: URL? = nil) {
        self.palette = palette
        self.name = name
        self.isEnvironment = isEnvironment
        self.numberOfArguments = numberOfArguments
        self.requires = requires.flatMap { $0.isEmpty ? nil : $0 }
        self.argumentToken = argumentToken
        self.argumentTokenDefault = argumentTokenDefault
        self.argumentTokenRemoveBraces = argumentTokenRemoveBraces
        self.imageURL = imageURL
        var code = latexCode ?? (isEnvironment ? "\\begin{\(name)}...\\end{\(name)}" : "\\\(name)")
        // Add a `{…}` for each argument not already written in the code.
        if !isEnvironment {
            let preset = code.matches(of: /\{[^{}]*(\{[^{}]*\})*[^{}]*\}/).count
            if preset < numberOfArguments {
                code += String(repeating: "{\(Self.placeholder)}", count: numberOfArguments - preset)
            }
        }
        self.latexCode = code
    }

    /// The text to insert, wrapping `selection` where the item takes an argument, and the range
    /// to select afterwards (relative to the inserted text, in UTF-16 units).
    public func insertion(wrapping selection: String) -> (text: String, selection: NSRange?) {
        if isEnvironment {
            guard let begin = latexCode.range(of: "\\begin{"), let close = latexCode[begin.upperBound...].firstIndex(of: "}"),
                  let end = latexCode.range(of: "\\end{", range: close..<latexCode.endIndex) else { return (latexCode, nil) }
            let inner = latexCode.index(after: close)..<end.lowerBound
            var text = latexCode
            if !selection.isEmpty { text.replaceSubrange(inner, with: selection) }
            let start = text.index(after: text[begin.upperBound...].firstIndex(of: "}")!)
            let finish = text.range(of: "\\end{", range: start..<text.endIndex)!.lowerBound
            return (text, NSRange(start..<finish, in: text))
        }
        let token = argumentToken ?? Self.placeholder
        let pattern = "{" + token + "}"
        guard latexCode.contains(pattern) || (argumentTokenRemoveBraces && latexCode.contains(token)) else {
            return (latexCode, nil)
        }
        var text = latexCode
        let target = latexCode.contains(pattern) ? pattern : token
        if !selection.isEmpty, let range = text.range(of: target) {
            let replacement = argumentTokenRemoveBraces ? selection : "{" + selection + "}"
            text.replaceSubrange(range, with: replacement)
        } else if let defaultValue = argumentTokenDefault, let range = text.range(of: target) {
            text.replaceSubrange(range, with: argumentTokenRemoveBraces ? defaultValue : "{" + defaultValue + "}")
        }
        // Select the next placeholder left to fill, if any.
        if let next = text.range(of: Self.placeholder) {
            return (text, NSRange(next, in: text))
        }
        return (text, NSRange(location: (text as NSString).length, length: 0))
    }
}

public struct Palette: Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var localizedName: String
    public var author: String
    public var itemsPerRow: Int
    public var items: [PaletteItem]

    /// Loads a LaTeXiT `.latexpalette` bundle: `Info.plist` with items, and `Resources/<name>.pdf` pictures.
    public static func load(from url: URL) -> Palette? {
        let info = url.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = plist["name"] as? String, let rawItems = plist["items"] as? [[String: Any]] else { return nil }
        let resources = url.appendingPathComponent("Resources")
        let defaults = plist["itemDefault"] as? [String: Any] ?? [:]
        func localized(_ key: String) -> String {
            for folder in ["English.lproj", "en.lproj", "Base.lproj"] {
                let strings = resources.appendingPathComponent(folder).appendingPathComponent("Localizable.strings")
                if let table = NSDictionary(contentsOf: strings) as? [String: String], let value = table[key] { return value }
            }
            return key
        }
        let items = rawItems.compactMap { raw -> PaletteItem? in
            guard let itemName = raw["name"] as? String else { return nil }
            let resource = raw["resourceName"] as? String ?? itemName
            let image = ["pdf", "png", "tiff"].map { resources.appendingPathComponent("\(resource).\($0)") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
            return PaletteItem(
                palette: name, name: itemName, latexCode: raw["latexCode"] as? String,
                isEnvironment: (raw["isEnvironment"] as? Bool) ?? false,
                numberOfArguments: (raw["numberOfArguments"] as? Int) ?? (defaults["numberOfArguments"] as? Int) ?? 0,
                requires: raw["requires"] as? String,
                argumentToken: raw["argumentToken"] as? String ?? defaults["argumentToken"] as? String,
                argumentTokenDefault: raw["argumentTokenDefaultReplace"] as? String ?? defaults["argumentTokenDefaultReplace"] as? String,
                argumentTokenRemoveBraces: (raw["argumentTokenRemoveBraces"] as? Bool) ?? false,
                imageURL: image)
        }
        let display = localized(name)
        return Palette(name: name, localizedName: display.prefix(1).uppercased() + display.dropFirst(),
                       author: plist["author"] as? String ?? "", itemsPerRow: plist["numberOfItemsPerRow"] as? Int ?? 4, items: items)
    }

    /// Every palette in the given folders, sorted by name.
    public static func loadAll(from folders: [URL]) -> [Palette] {
        var palettes: [Palette] = []
        for folder in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "latexpalette" {
                if let palette = load(from: url), !palettes.contains(where: { $0.name == palette.name }) { palettes.append(palette) }
            }
        }
        return palettes.sorted { $0.localizedName.localizedStandardCompare($1.localizedName) == .orderedAscending }
    }
}

/// LaTeX command names for completion, from LaTeXiT's `latex-keywords.plist`.
public enum LaTeXKeywords {
    public struct Keyword: Hashable, Sendable {
        public enum Kind: String, Sendable { case normal, braces, braces2, environment }
        public var word: String
        public var package: String
        public var kind: Kind

        /// What is inserted: `\frac{}{}` for two-argument commands, a whole environment for environments.
        public var completion: String {
            switch kind {
            case .normal: word
            case .braces: word + "{}"
            case .braces2: word + "{}{}"
            case .environment: "\\begin{\(word)}\n\n\\end{\(word)}"
            }
        }

        public var label: String { kind == .environment ? "\\begin{\(word)}" : word }
    }

    public static func load(from url: URL) -> [Keyword] {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let packages = plist["packages"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var result: [Keyword] = []
        for package in packages {
            let name = package["name"] as? String ?? ""
            for entry in package["keywords"] as? [[String: Any]] ?? [] {
                guard let word = entry["word"] as? String, !word.isEmpty else { continue }
                let kind = Keyword.Kind(rawValue: entry["type"] as? String ?? "normal") ?? .normal
                guard seen.insert(kind.rawValue + word).inserted else { continue }
                result.append(Keyword(word: word, package: name, kind: kind))
            }
        }
        return result
    }

    /// Completions for a partial command such as `\fra` (or an environment name after `\begin{`), shortest first.
    public static func completions(for prefix: String, in keywords: [Keyword], limit: Int = 50) -> [Keyword] {
        let environment = !prefix.hasPrefix("\\")
        guard !prefix.isEmpty else { return [] }
        return keywords.filter { ($0.kind == .environment) == environment && $0.word.hasPrefix(prefix) && $0.word != prefix }
            .sorted { $0.word.count == $1.word.count ? $0.word < $1.word : $0.word.count < $1.word.count }
            .prefix(limit).map { $0 }
    }
}
