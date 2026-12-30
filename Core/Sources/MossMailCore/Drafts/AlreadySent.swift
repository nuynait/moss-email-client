import Foundation

// A library restored from a backup still has the drafts that were sent after the backup was made (DESIGN.md §44). Gmail
// knows better: such a draft is taken off the drafts, so nobody sends it a second time.

extension DraftStore {
    /// Drafts whose email is already among the sent ones: the same recipients, subject, text and attachments, sent after
    /// the draft was last changed. Anything that differs stays a draft.
    public func alreadySent(in index: MailIndex, except open: Set<String> = []) -> [(draft: DraftRecord, sent: StoredMessage)] {
        let drafts = list().filter { ($0.status == .draft || $0.status == .sendInterrupted) && !open.contains($0.draftId) && $0.recipientCount > 0 }
        guard let oldest = drafts.map(\.updatedAt).min() else { return [] }
        let mail = MailStore(folder: folder, accountId: accountId)
        let rows = (try? index.list(account: accountId, mailbox: .sent, mossLabel: nil)) ?? []
        var sent = rows.filter { $0.lastDate >= oldest }.compactMap { mail.loadThread($0.id) }.flatMap(mail.loadMessages)
            .filter { $0.isSent && $0.date >= oldest }
        guard !sent.isEmpty else { return [] }
        return drafts.compactMap { d in
            let text = Self.words(MarkdownLite.plain(body(d.draftId)))
            guard let i = sent.firstIndex(where: { Self.same(d, text, $0) }) else { return nil }
            return (d, sent.remove(at: i))
        }
    }

    /// Records those as sent, as a send from here does. Returns how many.
    public func settleAlreadySent(in index: MailIndex, except open: Set<String> = []) throws -> Int {
        let found = alreadySent(in: index, except: open)
        for (d, m) in found { try recordSent(d, body: body(d.draftId), gmailMessageId: m.id, threadId: m.threadId, now: m.date) }
        return found.count
    }

    private static func same(_ d: DraftRecord, _ text: String, _ m: StoredMessage) -> Bool {
        func emails(_ a: [EmailAddress]) -> Set<String> { Set(a.map { $0.email.lowercased() }) }
        guard m.date >= d.updatedAt, !text.isEmpty, words(m.subject) == words(d.subject),
              emails(m.to) == emails(d.toAddresses), emails(m.cc) == emails(d.ccAddresses),
              m.attachments.filter({ $0.contentId == nil }).map(\.filename).sorted() == d.attachments.map({ ($0 as NSString).lastPathComponent }).sorted()
        else { return false }
        let whole = words(m.plainBody)
        guard whole.hasPrefix(text) else { return false }
        // After the draft's text comes nothing, or the quoted email.
        let rest = whole.dropFirst(text.count).drop(while: { $0 == " " })
        return rest.isEmpty || rest.hasPrefix("---------- Forwarded message") || (rest.hasPrefix("On ") && rest.prefix(300).contains(" wrote:"))
    }

    private static func words(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
