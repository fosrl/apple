import Foundation

/// Runs shell commands as root after macOS's standard administrator password prompt, shown on
/// behalf of this app.
enum AdministratorShell {
    nonisolated enum Failure: Error {
        case canceled
        case failed(String)
    }

    /// Runs command with /bin/sh as root. prompt is the line macOS shows above the password
    /// field. Blocks until the command finishes or the user cancels.
    static func run(_ command: String, prompt: String) throws {
        let source =
            "do shell script \"\(escape(command))\" with prompt \"\(escape(prompt))\" "
            + "with administrator privileges"
        guard let script = NSAppleScript(source: source) else {
            throw Failure.failed("Couldn't prepare the command.")
        }
        var errorInfo: NSDictionary?
        script.executeAndReturnError(&errorInfo)
        guard let errorInfo else { return }

        if (errorInfo[NSAppleScript.errorNumber] as? Int) == -128 {
            throw Failure.canceled
        }
        let message =
            errorInfo[NSAppleScript.errorMessage] as? String ?? "An unknown error occurred."
        throw Failure.failed(message)
    }

    /// Quotes value as a single shell word.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes text for an AppleScript string literal.
    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
