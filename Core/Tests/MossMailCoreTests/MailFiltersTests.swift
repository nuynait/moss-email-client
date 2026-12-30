import XCTest
@testable import MossMailCore

final class MailFiltersTests: XCTestCase {
    private func mail(_ from: String, to: String = "me@example.com", subject: String = "Hello", labels: [String] = []) -> StoredMessage {
        let headers = [Gmail.Header(name: "From", value: from), Gmail.Header(name: "To", value: to), Gmail.Header(name: "Subject", value: subject)]
        return MessageParser.parse(Gmail.Message(id: "m", threadId: "t", labelIds: labels, payload: Gmail.Part(
            partId: "0", mimeType: "text/plain", filename: "", headers: headers, body: nil, parts: nil)))
    }

    private func matches(_ field: String, _ m: StoredMessage) -> Bool? { MailFilter(id: "x", from: field).matches(m) }

    func testFromFieldLikeGmail() {
        let sentry = mail("Sentry <noreply@md.getsentry.com>")
        XCTAssertEqual(matches("noreply@md.getsentry.com", sentry), true)
        XCTAssertEqual(matches("NoReply@MD.getsentry.com", sentry), true)
        XCTAssertEqual(matches("getsentry.com", sentry), true, "part of the domain")
        XCTAssertEqual(matches("@md.getsentry.com", sentry), true)
        XCTAssertEqual(matches("*@md.getsentry.com", sentry), true)
        XCTAssertEqual(matches("sentry", sentry), true, "the name")
        XCTAssertEqual(matches("entry", sentry), false, "whole words only")
        XCTAssertEqual(matches("support@md.getsentry.com", sentry), false)
        XCTAssertEqual(matches("a@b.com OR noreply@md.getsentry.com", sentry), true)
        XCTAssertEqual(matches("{a@b.com noreply@md.getsentry.com}", sentry), true)
        XCTAssertEqual(matches("(a@b.com | c@d.com)", sentry), false)
        XCTAssertEqual(matches("getsentry.com -noreply", sentry), false)
        let group = mail("\"'Heroku Notifications' via Engineering\" <engineering@x.com>")
        XCTAssertEqual(matches("'Heroku Notifications' via Engineering", group), true)
        XCTAssertEqual(matches("\"via Heroku\"", group), false, "a phrase keeps its order")
        XCTAssertNil(matches("list:abc", group), "an operator only Gmail knows")
        XCTAssertNil(MailFilter(id: "x", query: "unsubscribe").matches(group), "words in the body")
    }

    func testAllFieldsMustMatch() {
        let f = MailFilter(id: "x", from: "robot@x.com", to: "team@x.com", subject: "\"Weekly report\"")
        XCTAssertEqual(f.matches(mail("robot@x.com", to: "Team <team@x.com>", subject: "The weekly report, 12")), true)
        XCTAssertEqual(f.matches(mail("robot@x.com", to: "Team <team@x.com>", subject: "Report of the week")), false)
        XCTAssertEqual(f.matches(mail("robot@x.com", subject: "Weekly report")), false)
        XCTAssertEqual(f.gmailQuery, "(from:(robot@x.com) to:(team@x.com) subject:(\"Weekly report\"))")
        XCTAssertEqual(f.title, "from robot@x.com · to team@x.com · subject “\"Weekly report\"”")
    }

    func testOnlyFiltersThatSkipTheInbox() {
        let labels = [Gmail.Label(id: "L1", name: "robots", type: "user"), Gmail.Label(id: "TRASH", name: "TRASH", type: "system")]
        let skip = Gmail.Filter(id: "1", criteria: .init(from: "a@b.com"), action: .init(addLabelIds: ["L1", "TRASH"], removeLabelIds: ["INBOX"]))
        XCTAssertEqual(MailFilter(skip, labels: labels)?.labelNames, ["robots"])
        let label = Gmail.Filter(id: "2", criteria: .init(from: "a@b.com"), action: .init(addLabelIds: ["L1"]))
        XCTAssertNil(MailFilter(label, labels: labels), "its mail is in the inbox")
        let empty = Gmail.Filter(id: "3", criteria: .init(from: " "), action: .init(removeLabelIds: ["INBOX"]))
        XCTAssertNil(MailFilter(empty, labels: labels), "never 'everything'")
    }

    func testTicksSurviveAnEditInGmail() {
        var set = MailFilterSet()
        let a = MailFilter(id: "1", from: "a@x.com"), b = MailFilter(id: "2", from: "b@x.com")
        XCTAssertEqual(set.update([a, b]), [a, b])
        set.tick("1", false)
        XCTAssertEqual(set.active, [b])
        // Made again in Gmail with the same conditions, and a new one: the new one starts ticked.
        let again = MailFilter(id: "9", from: "a@x.com"), c = MailFilter(id: "3", from: "c@x.com")
        XCTAssertEqual(set.update([again, b, c]), [c])
        XCTAssertEqual(set.active, [b, c])
        XCTAssertEqual(set.gmailExclusions, "-(from:(b@x.com)) -(from:(c@x.com))")
        XCTAssertEqual(set.gmailQuery, "{(from:(b@x.com)) (from:(c@x.com))}")
        set.on = false
        XCTAssertEqual(set.active, [])
        XCTAssertNil(set.gmailQuery)
        set.on = true
        XCTAssertEqual(set.active, [b, c], "the switch keeps the ticks")
    }

    func testJudging() {
        var set = MailFilterSet(filters: [MailFilter(id: "1", from: "robot@x.com", labelIds: ["L1"]), MailFilter(id: "2", query: "abc")])
        XCTAssertEqual(set.judge(mail("robot@x.com")), .matches(set.filters[0]))
        XCTAssertEqual(set.judge(mail("robot@x.com", labels: ["INBOX"])), .no, "in the inbox: wanted")
        XCTAssertEqual(set.judge(mail("robot@x.com", labels: ["SENT"])), .no)
        XCTAssertEqual(set.judge(mail("ann@x.com")), .ask([set.filters[1]]))
        XCTAssertEqual(set.judge(mail("alias@x.com", labels: ["L1"])), .matches(set.filters[0]), "the filter's own label")
        // Another filter with the same label and no tick: the label says nothing.
        set.filters.append(MailFilter(id: "3", from: "alias@x.com", labelIds: ["L1"]))
        set.tick("3", false)
        XCTAssertNil(set.byLabel(["L1"]))
        XCTAssertEqual(set.judge(mail("alias@x.com", labels: ["L1"])), .ask([set.filters[1]]))
    }

    func testAskedDates() {
        func d(_ n: Double) -> Date { Date(timeIntervalSince1970: n) }
        var asked = AskedDates()
        XCTAssertEqual(asked.gap(from: d(10), to: d(20))?.from, d(10))
        asked.add(from: d(10), to: .distantFuture)
        XCTAssertNil(asked.gap(from: d(12), to: .distantFuture))
        XCTAssertEqual(asked.gap(from: d(5), to: d(20))?.to, d(10), "only the part not asked for")
        // Scrolled far down: a stretch of its own, then the one between closes.
        asked.add(from: d(1), to: d(4))
        let g = asked.gap(from: d(2), to: d(30))
        XCTAssertEqual(g?.from, d(4)); XCTAssertEqual(g?.to, d(10))
        asked.add(from: d(4), to: d(10))
        XCTAssertNil(asked.gap(from: d(1), to: .distantFuture))
        XCTAssertEqual(asked.spans.count, 1)
    }
}
