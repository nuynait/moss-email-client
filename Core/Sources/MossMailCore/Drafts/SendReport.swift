import Foundation

/// What `mossmail send` and `mossmail draft status` tell an agent about a draft it asked to send (DESIGN.md §23.4),
/// so it never has to guess whether the user changed or sent it.
public enum SendReport {
    /// `18:09` today, `Dec 18 18:09` on another day, in the Mac's time zone.
    public static func clock(_ d: Date, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : "MMM d HH:mm"
        return f.string(from: d)
    }

    /// One line per header that differs between the email the agent asked to send and the one now (or sent).
    public static func headerChanges(asked: DraftRecord, to: [String], cc: [String], bcc: [String], subject: String) -> [String] {
        var out: [String] = []
        func list(_ name: String, _ a: [String], _ b: [String]) {
            guard a != b else { return }
            let was = a.isEmpty ? "(none)" : a.joined(separator: ", ")
            let now = b.isEmpty ? "(none)" : b.joined(separator: ", ")
            out.append("\(name) was: \(was)")
            out.append("\(name) now: \(now)")
        }
        list("To", asked.to, to)
        list("Cc", asked.cc, cc)
        list("Bcc", asked.bcc, bcc)
        if asked.subject != subject {
            out.append("Subject was: \(asked.subject)")
            out.append("Subject now: \(subject)")
        }
        return out
    }

    /// The answer after the app sent it. `lastBody` is the text last read from the draft before it went; it is
    /// shown only when its hash matches what was sent.
    public static func sent(_ s: SentRecord, asked: DraftRecord, askedBody: String, lastBody: String?) -> [String] {
        let headers = headerChanges(asked: asked, to: s.to, cc: s.cc, bcc: s.bcc, subject: s.subject)
        let bodyChanged = s.bodySHA256 != sha256Hex(Data(askedBody.utf8))
        guard bodyChanged || !headers.isEmpty else { return ["sent \(s.gmailMessageId)"] }
        var out = ["sent \(s.gmailMessageId) · the user edited it before sending (rev \(asked.rev) → \(s.rev))"]
        out += headers
        if bodyChanged {
            if let lastBody, sha256Hex(Data(lastBody.utf8)) == s.bodySHA256 {
                out += ["The text that went out:", "-----", lastBody, "-----"]
            } else {
                let where_ = s.threadId.map { "mossmail thread \($0)" } ?? "the sent message"
                out.append("The text changed; read what went out with \(where_).")
            }
        } else {
            out.append("The text is the one you asked to send.")
        }
        return out
    }

    /// The answer when time runs out after the user took the draft back to edit it.
    public static func stillEditing(_ r: DraftRecord?, asked: DraftRecord, askedBody: String, body: String?) -> [String] {
        guard let r else { return ["deleted"] }
        var line = "still a draft · the user took it back from the send review"
        if let at = r.declinedAt { line += " at \(clock(at))" }
        line += " to edit it and has not sent it"
        var out = [line]
        let changed = r.rev != asked.rev || body != askedBody
        if changed {
            out.append("The user changed it (rev \(asked.rev) → \(r.rev), last saved \(clock(r.updatedAt)) by \(r.lastEditedBy)).")
            out += headerChanges(asked: asked, to: r.to, cc: r.cc, bcc: r.bcc, subject: r.subject)
        } else {
            out.append("Nothing in it has changed yet.")
        }
        out.append("Read it with mossmail draft show \(r.draftId) before saying anything about it. Ask the app to send it again only when the user says so.")
        return out
    }

    /// `draft status` beyond the first word: who changed it and how the last send request ended.
    public static func statusDetail(_ r: DraftRecord) -> String {
        var parts: [String] = []
        switch r.declined {
        case "edit": parts.append("taken back from the send review to edit" + (r.declinedAt.map { " at \(clock($0))" } ?? ""))
        case "no": parts.append("send declined" + (r.declinedAt.map { " at \(clock($0))" } ?? ""))
        default: break
        }
        if r.youEdited { parts.append("edited by the user after \(r.createdBy) (last saved \(clock(r.updatedAt)), rev \(r.rev))") }
        else if r.agentEdited { parts.append("the user's draft, last changed by \(r.lastEditedBy) (rev \(r.rev))") }
        return parts.map { " · " + $0 }.joined()
    }

    public static func sentDetail(_ s: SentRecord) -> String {
        var line = " · at \(clock(s.sentAt))"
        if s.createdBy != "user" && s.lastEditedBy == "user" { line += " · the user edited it before sending" }
        return line
    }
}
