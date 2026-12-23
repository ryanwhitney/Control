import Foundation

/// Helpers for the **legacy (compatibility) transport** only. The streaming
/// transport streams raw AppleScript into a persistent `osascript -i`; the legacy
/// transport instead runs one `osascript` per command, so it wraps the raw
/// AppleScript into a shell command here.
struct ShellCommandUtilities {

    /// Escapes special bash characters in a string to prevent shell injection and parsing errors
    /// - Parameter input: The string to escape
    /// - Returns: The escaped string safe for use in bash commands
    static func escapeBashString(_ input: String) -> String {
        return input
            .replacingOccurrences(of: "\\", with: "\\\\")  // Must be first to avoid double-escaping
            .replacingOccurrences(of: "\"", with: "\\\"")  // Escape double quotes
            .replacingOccurrences(of: "$", with: "\\$")    // Escape variable substitution
            .replacingOccurrences(of: "`", with: "\\`")    // Escape command substitution
    }

    /// Wraps an AppleScript command in a bash command that will work regardless of the user's default shell
    /// - Parameter appleScript: The AppleScript code to execute
    /// - Returns: A bash command string that safely executes the AppleScript
    static func wrapAppleScriptForBash(_ appleScript: String) -> String {
        let escapedScript = escapeBashString(appleScript)

        return """
        bash -c "osascript << 'APPLESCRIPT'
        try
            \(escapedScript)
        on error errMsg
            return errMsg
        end try
        APPLESCRIPT"
        """
    }

    /// The same for JavaScript for Automation, run by `osascript` directly:
    /// ~77 ms a call against ~170 ms through AppleScript's `run script`, which
    /// starts an AppleScript interpreter and then a JavaScript one inside it.
    /// Errors go to stderr, which the channel returns as output.
    static func wrapJavaScriptForBash(_ javaScript: String) -> String {
        """
        bash -c "osascript -l JavaScript << 'JAVASCRIPT'
        \(escapeBashString(javaScript))
        JAVASCRIPT"
        """
    }
}
