import Foundation

/// Shared, behavior-preserving helpers for the per-agent hook/status-line
/// installation managers.
///
/// These were previously copy-pasted byte-for-byte across
/// `ClaudeHookInstallationManager`, `CodexHookInstallationManager`,
/// `CursorHookInstallationManager`, `GeminiHookInstallationManager`,
/// `KimiHookInstallationManager`, and `ClaudeStatusLineInstallationManager`.
/// The implementations here are identical to the originals — moving them into
/// one place changes nothing about file paths, backup naming, or I/O flags.
enum ManagedConfigInstaller {
    /// Copy `url` to a timestamped `.backup.<ISO8601>` sibling before mutation.
    ///
    /// Identical to the former private `backupFile(at:)` in every manager:
    /// - No-op when the source file is absent.
    /// - Timestamp is ISO8601 (`.withInternetDateTime`) with `:` replaced by `-`.
    /// - An existing backup at the same path is removed first, then a copy is made.
    static func backupFile(at url: URL, using fileManager: FileManager) throws {
        guard fileManager.fileExists(atPath: url.path) else {
            return
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let timestamp = formatter.string(from: .now).replacingOccurrences(of: ":", with: "-")
        let backupURL = url.appendingPathExtension("backup.\(timestamp)")
        if fileManager.fileExists(atPath: backupURL.path) {
            try fileManager.removeItem(at: backupURL)
        }
        try fileManager.copyItem(at: url, to: backupURL)
    }

    /// Resolve the hooks binary URL used for status/command derivation.
    ///
    /// Identical to the former private `resolvedHooksBinaryURL(explicitURL:)`
    /// shared by the five hook managers:
    /// - An explicit URL wins and is standardized.
    /// - Otherwise the managed binary is returned only when it is executable.
    static func resolvedManagedBinaryURL(
        explicit explicitURL: URL?,
        managed managedHooksBinaryURL: URL,
        using fileManager: FileManager
    ) -> URL? {
        if let explicitURL {
            return explicitURL.standardizedFileURL
        }

        guard fileManager.isExecutableFile(atPath: managedHooksBinaryURL.path) else {
            return nil
        }

        return managedHooksBinaryURL
    }
}
