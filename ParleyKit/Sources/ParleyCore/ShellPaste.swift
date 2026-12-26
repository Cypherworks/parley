import Foundation

/// Puts a command at a shell's prompt without running it.
public enum ShellPaste {
    /// The command without control characters, which could end a paste early or act as keys.
    public static func clean(_ command: String) -> String {
        let lines = command
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var kept = String.UnicodeScalarView()
        for scalar in lines.unicodeScalars {
            if scalar == "\n" || scalar == "\t" || scalar.properties.generalCategory != .control {
                kept.append(scalar)
            }
        }
        return String(kept).trimmingCharacters(in: .newlines)
    }

    /// The bytes to send, or nil if nothing can go in safely. A shell with bracketed paste holds
    /// several lines until Return is pressed; any other would run them, so it only gets a single line.
    public static func bytes(for command: String, bracketed: Bool) -> [UInt8]? {
        let text = clean(command)
        guard !text.isEmpty else { return nil }
        if bracketed { return Array("\u{1B}[200~\(text)\u{1B}[201~".utf8) }
        guard !text.contains("\n") else { return nil }
        return Array(text.replacingOccurrences(of: "\t", with: " ").utf8)  // A tab asks for completion.
    }
}
