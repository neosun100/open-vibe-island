import Foundation

public enum CursorTranscriptReader {
    /// Extracts the initial user prompt from a Cursor agent transcript JSONL file.
    /// Reads incrementally until the first newline (bounded), so a long first
    /// line isn't silently truncated and a multibyte UTF-8 char straddling a
    /// read boundary isn't lost.
    public static func initialUserPrompt(at path: String, limit: Int = 200) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { handle.closeFile() }

        let newline = UInt8(ascii: "\n")
        let chunkSize = 32_768
        let maxBytes = 1_024 * 1_024  // bound the first-line read at 1 MB

        var buffer = Data()
        while buffer.count < maxBytes {
            let chunk = handle.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if buffer.firstIndex(of: newline) != nil { break }
        }

        guard !buffer.isEmpty else { return nil }

        // Slice up to the first newline if present, else use the whole buffer.
        let lineBytes: Data
        if let newlineIndex = buffer.firstIndex(of: newline) {
            lineBytes = buffer[buffer.startIndex..<newlineIndex]
        } else {
            lineBytes = buffer
        }

        guard let text = decodeUTF8Tolerant(lineBytes) else { return nil }
        return extractPrompt(from: text, limit: limit)
    }

    /// Decodes UTF-8, tolerating a trailing multibyte sequence truncated at a
    /// read boundary by trimming up to 3 trailing bytes back to a valid
    /// boundary. Returns nil only if the content is genuinely undecodable.
    private static func decodeUTF8Tolerant(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        var trimmed = data
        for _ in 0..<3 {
            guard !trimmed.isEmpty else { break }
            trimmed = trimmed.dropLast()
            if let text = String(data: trimmed, encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    private static func extractPrompt(from jsonLine: String, limit: Int) -> String? {
        guard let lineData = jsonLine.data(using: .utf8),
              let entry = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              entry["role"] as? String == "user",
              let message = entry["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else {
            return nil
        }

        for block in content {
            guard block["type"] as? String == "text",
                  let rawText = block["text"] as? String,
                  !rawText.isEmpty else { continue }

            if let prompt = extractUserQuery(from: rawText) {
                return clipped(prompt, limit: limit)
            }

            return clipped(rawText, limit: limit)
        }

        return nil
    }

    /// Extracts the user's actual query from system-injected content.
    /// Cursor wraps user queries in `<user_query>` tags when system context is present.
    private static func extractUserQuery(from text: String) -> String? {
        guard let startRange = text.range(of: "<user_query>"),
              let endRange = text.range(of: "</user_query>") else {
            return nil
        }

        let query = text[startRange.upperBound..<endRange.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? nil : query
    }

    private static func clipped(_ value: String, limit: Int) -> String? {
        let collapsed = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")

        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > limit else { return collapsed }

        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: limit - 1)
        return "\(collapsed[..<endIndex])\u{2026}"
    }
}
