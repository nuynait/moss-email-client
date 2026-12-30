import Foundation

/// What an agent's terminal screen says (DESIGN.md §43.3): is it working, does it wait for the person, or is it done
/// with an empty input box? Read from the text on screen, the only thing all three agents have in common.
public enum AgentScreen {
    public enum State: String, Equatable, Sendable {
        /// Nothing drawn yet: the agent is starting.
        case starting
        case working
        /// A question, a permission prompt, a sign-in: anything that shows instead of the input box.
        case needsYou
        /// The input box shows and nothing runs.
        case idle
    }

    public static func state(_ lines: [String], agent: AgentSessionRecord.Agent) -> State {
        let rows = lines.map(plain)
        let filled = rows.filter { !$0.isEmpty }
        if filled.isEmpty { return .starting }
        if isWorking(rows, agent: agent) { return .working }
        // Without the input box the agent shows a dialog. That is also the safe answer for a screen this code doesn't
        // know: the session is then kept, not stopped.
        return inputRows(lines, agent: agent) == nil ? .needsYou : .idle
    }

    private static func isWorking(_ rows: [String], agent: AgentSessionRecord.Agent) -> Bool {
        let tail = Array(rows.filter { !$0.isEmpty }.suffix(14))
        switch agent {
        case .claude:
            // "✻ Thinking… (4s · esc to interrupt)", or the hint below the box. A draft hides the hint, so the moving
            // line counts by itself: a star, then a word that ends with "…".
            return tail.contains { row in
                if row.localizedCaseInsensitiveContains("esc to interrupt") { return true }
                guard let first = row.first, "✢✳✶✻✽·∗".contains(first) else { return false }
                return row.contains("…")
            } || tail.suffix(3).contains { $0.range(of: #"\b\d+ shells?\b"#, options: .regularExpression) != nil }
        case .codex:
            // "• Working (12s • esc to interrupt)", or a command it left running in the background.
            return tail.contains {
                $0.localizedCaseInsensitiveContains("esc to interrupt") || $0.contains("background terminal running")
                    || $0.contains("background terminals running")
            }
        case .antigravity:
            // Footer "esc to cancel" (a question shows it too, but without the input box), or a braille spinner line.
            if tail.contains(where: { r in r.unicodeScalars.first.map { (0x2801...0x28FF).contains($0.value) } ?? false }) { return true }
            guard let footer = tail.last else { return false }
            if footer.range(of: #"\b\d+ (task|subagent)\(s\)"#, options: .regularExpression) != nil { return true }
            return (footer.hasPrefix("esc to cancel") || footer.hasPrefix("Press up to edit queued"))
                && inputRows(rows, agent: agent) != nil
        }
    }

    /// The rows of the input box, or nil when it isn't on screen (a dialog shows instead).
    static func inputRows(_ lines: [String], agent: AgentSessionRecord.Agent) -> ClosedRange<Int>? {
        let rows = lines.map(plain)
        switch agent {
        case .claude, .antigravity:
            // Between two full-width rules; the first row starts with the prompt marker.
            let markers: Set<Character> = agent == .claude ? ["❯", ">"] : [">"]
            let rules = rows.indices.filter { isRule(rows[$0]) }
            guard rules.count >= 2 else { return nil }
            for i in stride(from: rules.count - 1, to: 0, by: -1) {
                let top = rules[i - 1] + 1, bottom = rules[i] - 1
                guard top <= bottom, let m = rows[top].first, markers.contains(m) else { continue }
                // "❯ 1. Yes": a choice in a dialog, not the input box.
                if isChoice(rows[top]) { return nil }
                return top...bottom
            }
            return nil
        case .codex:
            // The last "›" row; the status line ("model · Context 8% used · …") sits under a blank row below it.
            guard let first = rows.lastIndex(where: { $0.first == "›" }), !isChoice(rows[first]) else { return nil }
            var end = first
            while end + 1 < rows.count, !rows[end + 1].isEmpty { end += 1 }
            guard rows[(end + 1)...].contains(where: { $0.contains("·") }) || rows[(first + 1)...].contains(where: { $0.contains("·") })
            else { return nil }
            return first...end
        }
    }

    /// Text in the input box that was not sent. `faint` says that a row's first letter after the marker is drawn dim
    /// or grey: that is the agent's own hint ("Ask Codex to do anything"), not the person's text.
    public static func unsent(_ lines: [String], faint: (Int) -> Bool, agent: AgentSessionRecord.Agent) -> String? {
        guard let box = inputRows(lines, agent: agent), !faint(box.lowerBound) else { return nil }
        var text = box.map { i -> String in
            let row = plain(lines[i])
            return i == box.lowerBound ? String(row.dropFirst()).trimmingCharacters(in: .whitespaces) : row
        }
        while text.last?.isEmpty == true { text.removeLast() }
        let joined = text.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // agy's grey line about its mode, right after it starts.
        if joined.isEmpty || (agent == .antigravity && joined.hasSuffix("(shift+tab to cycle)")) { return nil }
        return joined
    }

    private static func isChoice(_ row: String) -> Bool {
        row.dropFirst().trimmingCharacters(in: .whitespaces).range(of: #"^\d+\. "#, options: .regularExpression) != nil
    }

    /// A full-width line of "─" (it may carry a label, as Claude's "↑ 3 more" does).
    private static func isRule(_ row: String) -> Bool {
        row.count >= 10 && row.hasPrefix("───") && row.filter { $0 == "─" }.count * 2 > row.count
    }

    private static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{0}", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}
