import Foundation

extension PermissionRequest {
    /// One part of what a tool would be given.
    public struct Detail: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case plain
            /// Text an edit takes out.
            case removed
            /// Text an edit or a new file puts in.
            case added
        }

        public let label: String
        public let text: String
        public let kind: Kind

        public init(label: String, text: String, kind: Kind) {
            self.label = label
            self.text = text
            self.kind = kind
        }

        public var lineCount: Int { text.split(separator: "\n", omittingEmptySubsequences: false).count }

        /// How much of a long text the preview leaves out.
        public var hidden: String? {
            guard let preview else { return nil }
            let lines = lineCount - preview.split(separator: "\n", omittingEmptySubsequences: false).count
            let characters = text.count - preview.count
            if lines > 0 { return "\(lines) more line\(lines == 1 ? "" : "s") (\(characters) characters) not shown" }
            return "\(characters) more characters not shown"
        }

        /// The start of a long text, or nil when the whole of it is short enough to show at once.
        public var preview: String? {
            let start = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(40).joined(separator: "\n").prefix(3000)
            return start.count < text.count ? String(start) : nil
        }
    }

    /// Everything the tool would be given, so nothing is approved unseen. A plan is left out: it
    /// has a view of its own.
    public var details: [Detail] {
        Self.details(of: input).filter { !(toolName == "ExitPlanMode" && $0.label == "plan") }
    }

    /// Fields that read best first, in this order. The rest follow by name.
    private static let leading = ["command", "file_path", "notebook_path", "old_string", "new_string", "content", "new_source"]

    private static func details(of input: JSON) -> [Detail] {
        let fields = input.object ?? [:]
        let rest = fields.keys.filter { !leading.contains($0) }.sorted()
        return (leading.filter { fields[$0] != nil } + rest).flatMap { key -> [Detail] in
            guard let value = fields[key] else { return [] }
            if key == "edits", let edits = value.array, edits.allSatisfy({ $0.object != nil }) {
                return edits.flatMap(details(of:))
            }
            let kind: Detail.Kind = switch key {
            case "old_string": .removed
            case "new_string", "content", "new_source": .added
            default: .plain
            }
            return [Detail(label: visible(key), text: visible(text(of: value)), kind: kind)]
        }
    }

    private static func text(of value: JSON) -> String {
        if let string = value.string { return string }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? String(describing: value)
    }

    /// What "always allow" would add, one line for each rule.
    public var ruleDescriptions: [String] {
        suggestedRules.flatMap { update -> [String] in
            let destination = update["destination"]?.string ?? "an unnamed place"
            let place = Self.places[destination] ?? destination
            return (update["rules"]?.array ?? []).map { rule in
                let tool = rule["toolName"]?.string ?? "Unknown tool"
                let use = rule["ruleContent"]?.string.map { "\(tool)(\($0))" } ?? "\(tool), any use"
                return Self.visible("\(use), in \(place)")
            }
        }
    }

    private static let places = [
        "session": "this session",
        "localSettings": "this project's local settings",
        "projectSettings": "this project's shared settings",
        "userSettings": "your settings for every project",
    ]

    /// Spells out characters that could hide text, pass for a space or change the order it's shown in.
    public static func visible(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let isHidden = switch scalar.properties.generalCategory {
            case .control: scalar != "\n" && scalar != "\t"
            case .spaceSeparator: scalar != " "
            case .format, .lineSeparator, .paragraphSeparator: true
            default: scalar.properties.isDefaultIgnorableCodePoint
            }
            if isHidden {
                result.append(contentsOf: String(format: "⟨U+%04X⟩", scalar.value).unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }
}
