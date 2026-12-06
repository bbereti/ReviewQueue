import Foundation

/// The first message of a local review session, from a template in Settings.
public enum ReviewPrompt {
    /// Triggers the bouncer skill. A template starting with "/" runs a slash command instead.
    public static let defaultTemplate = "{url} BOUNCER"

    public static func render(_ template: String, for request: ReviewRequest) -> String {
        template
            .replacingOccurrences(of: "{url}", with: request.url.absoluteString)
            .replacingOccurrences(of: "{number}", with: String(request.number))
            .replacingOccurrences(of: "{repo}", with: request.repository)
            .replacingOccurrences(of: "{title}", with: request.title)
    }
}

public enum Verdict {
    /// The score from a "## Verdict: 82/100 — …" line, the bouncer skill's output format.
    /// The last one wins, so a re-check later in the conversation updates it.
    public static func score(in text: String) -> Int? {
        let matches = text.matches(of: /Verdict:\W*(\d{1,3})\s*\/\s*100/)
        guard let last = matches.last, let score = Int(last.output.1), score <= 100 else { return nil }
        return score
    }

    /// The latest score in a Claude Code transcript (.jsonl, one event per line). Only the
    /// assistant's own text counts, so a prompt or a tool result can't fake a verdict.
    public static func latestScore(inTranscript data: Data) -> Int? {
        var latest: Int?
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  event["type"] as? String == "assistant",
                  let message = event["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { continue }
            for item in content where item["type"] as? String == "text" {
                if let text = item["text"] as? String, let score = score(in: text) { latest = score }
            }
        }
        return latest
    }

    /// True when the last message is Claude Code's "[Request interrupted by user]" marker:
    /// the review was stopped. A stopped first turn never counts as completed in the app.
    public static func wasStopped(transcript data: Data) -> Bool {
        var stopped = false
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = event["type"] as? String, type == "user" || type == "assistant",
                  let message = event["message"] as? [String: Any] else { continue }
            let texts: [String] = if let text = message["content"] as? String { [text] } else {
                (message["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
            }
            stopped = type == "user" && texts.contains { $0.hasPrefix("[Request interrupted by user") }
        }
        return stopped
    }
}

public enum GitRemote {
    /// "owner/name", lowercased, for a GitHub remote URL in any of its usual forms
    /// (git@github.com:o/n.git, https://github.com/o/n, ssh://git@github.com/o/n.git).
    public static func repository(fromRemoteURL url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.firstMatch(of: /github\.com[:\/]([^\/\s]+)\/([^\/\s]+?)(?:\.git)?\/?$/) else {
            return nil
        }
        return "\(match.output.1)/\(match.output.2)".lowercased()
    }

    /// The `origin` remote's URL from a repository's .git/config.
    public static func originURL(fromGitConfig config: String) -> String? {
        var inOrigin = false
        for rawLine in config.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inOrigin = line == #"[remote "origin"]"#
            } else if inOrigin, line.hasPrefix("url") {
                return line.split(separator: "=", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}
