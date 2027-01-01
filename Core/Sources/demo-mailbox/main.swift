import Foundation
import MossMailCore

// Makes a data folder with a made-up mailbox, for screenshots (README, the guide) and hands-on tests: no real person,
// company or email is in it. Never part of the app.
//   swift run demo-mailbox <empty folder> [--two] [--asks] [--long] [--many]
//     --two: a second, personal account    --asks: with it, agents that ask to send an email from both
//     --long: a topic of nine long, formatted emails with tables, code and quoted history, for the find (`counter`)
//     --many: 1,500 more small threads in each account, a third of them in the inbox, to measure speed
// Everything is dated relative to now, so the lists always look like today.

let args = CommandLine.arguments
guard args.count >= 2, args.dropFirst(2).allSatisfy({ ["--two", "--asks", "--long", "--many"].contains($0) }) else { print("usage: demo-mailbox <empty folder> [--two] [--asks] [--long] [--many]"); exit(64) }
let folder = DataFolder(path: args[1])
try FileManager.default.createDirectory(atPath: folder.path, withIntermediateDirectories: true)
_ = try folder.initialize(by: "demo-mailbox")

var me = "Robin Hale <robin@juniper.example>"
let tracked = "Label_1", doneLabel = "Label_2", cancelledLabel = "Label_3"
var account = AccountRecord(email: "robin@juniper.example", displayName: "Robin Hale", mossLabelId: tracked, mossLabelName: "tracked")
account.doneLabelId = doneLabel
account.cancelledLabelId = cancelledLabel
account.name = "Work"
account.description = "Juniper Coffee: customers, suppliers and the team"
account.color = .teal
var store = MailStore(folder: folder, accountId: account.id)
try store.saveAccount(account)
try signIn(account.id)

/// Nobody is signed in: the file only says that the account is in the app.
func signIn(_ id: String) throws {
    let dir = TokenFile.dir(folder: folder, accountId: id)
    try DataPaths.makePrivate(dir)
    try folder.write(Data(#"{"madeUp":true}"#.utf8), to: dir + "/sync.json")
}
var sync = SyncRecord()
sync.historyId = "1"; sync.priorityDone = true; sync.backfillDone = true
sync.lastSuccessAt = Date(); sync.lastFullListAt = Date()
try store.saveSync(sync)
let index = try MailIndex(path: folder.path + "/" + MailIndex.fileName)

let priya = "Priya Raman <priya@harborfreight.example>", tomas = "Tomás Vidal <tomas@fincaelsol.example>"
let june = "June Park <june@juniper.example>", felix = "Felix Ortega <felix@juniper.example>"
let anna = "Anna Lindqvist <anna@brightcup.example>", omar = "Omar Haddad <omar@brightcup.example>"
let lena = "Lena Fischer <lena@roastworks.example>", mei = "Mei Tan <mei@paperlane.example>"
let grace = "Grace Whitfield <grace@riverbankhall.example>"

struct Mail {
    var from: String, to: [String], cc: [String] = []
    var hoursAgo: Double
    var text: String
    var files: [(String, String, Int)] = []
    var html: String?
}

var made = 0
func hex(_ n: Int) -> String { String(format: "%016x", 0x19f000000000 + n * 7919) }
func address(_ s: String) -> [String: Any] {
    let a = EmailAddress.parseList(s)[0]
    return ["email": a.email, "name": a.name ?? ""]
}
let iso = ISO8601DateFormatter()

@discardableResult
func thread(_ subject: String, labels: [String], unread: Bool = false, _ mails: [Mail]) throws -> (id: String, messages: [String]) {
    made += 1
    let id = hex(made * 100)
    var ids: [String] = [], messages: [StoredMessage] = []
    var refs: [String] = []
    for (i, m) in mails.enumerated() {
        let mid = i == 0 ? id : hex(made * 100 + i)
        ids.append(mid)
        let mine = m.from == me, last = i == mails.count - 1
        var l = mine ? ["SENT"] : ["INBOX"]
        l += labels.filter { $0 != "INBOX" || !mine }
        if unread && last && !mine { l.append("UNREAD") }
        let header = "<\(mid)@mail.example>"
        var d: [String: Any] = [
            "version": 1, "id": mid, "threadId": id, "labelIds": Array(Set(l)).sorted(),
            "date": iso.string(from: Date().addingTimeInterval(-m.hoursAgo * 3600)),
            "snippet": String(m.text.replacingOccurrences(of: "\n", with: " ").prefix(180)),
            "from": address(m.from), "to": m.to.map(address), "cc": m.cc.map(address), "bcc": [], "replyTo": [],
            "subject": (i == 0 ? "" : "Re: ") + subject, "messageIdHeader": header, "textBody": m.text,
            "attachments": m.files.enumerated().map { n, f -> [String: Any] in
                ["partId": "\(n + 1)", "filename": f.0, "mimeType": f.1, "size": f.2]
            },
        ]
        if !labels.contains("INBOX"), !mine { d["labelIds"] = (d["labelIds"] as! [String]).filter { $0 != "INBOX" } }
        if let h = m.html { d["htmlBody"] = h }
        if let r = refs.last { d["inReplyTo"] = r; d["references"] = refs.joined(separator: " ") }
        refs.append(header)
        messages.append(try JSONCoding.decoder.decode(StoredMessage.self, from: JSONSerialization.data(withJSONObject: d)))
    }
    var people: [EmailAddress] = []
    for a in messages.flatMap({ [$0.from].compactMap { $0 } + $0.to }) where !people.contains(where: { $0.email == a.email }) { people.append(a) }
    let last = messages.last!
    let t: [String: Any] = [
        "version": 1, "id": id, "subject": subject, "snippet": last.snippet, "messageIds": ids,
        "labelIds": Array(Set(messages.flatMap(\.labelIds))).sorted(),
        "participants": people.map { ["email": $0.email, "name": $0.name ?? ""] },
        "lastDate": iso.string(from: last.date), "lastFrom": address(mails.last!.from), "unread": last.isUnread,
        "hasAttachment": messages.contains { !$0.attachments.isEmpty }, "origin": "sync", "updatedAt": iso.string(from: Date()),
    ]
    let record = try JSONCoding.decoder.decode(StoredThread.self, from: JSONSerialization.data(withJSONObject: t))
    try store.save(thread: record, messages: messages)
    try index.upsert(account: account.id, thread: record, messages: messages)
    return (id, ids)
}

/// `--many`: a mailbox of a real size. The last two weeks are full of mail, the rest goes back a year.
func crowd() throws {
    guard args.contains("--many") else { return }
    let what = ["Delivery", "Invoice", "Tasting", "Beans", "Order", "Meeting", "Repair", "Quote"], who = ["Kim", "Sam", "Noor", "Ivo", "Tess", "Lars", "Mina"]
    for i in 0..<1500 {
        let person = who[i % who.count], subject = "\(what[i % what.count]) \(1000 + i)"
        let from = "\(person) Example <\(person.lowercased())\(i % 90)@post.example>"
        var mails = [Mail(from: from, to: [me], hoursAgo: i < 500 ? Double(i) * 0.7 + 3 : Double(i) * 6, text: "Hello Robin,\n\n\(subject) is ready. Please look at it when you have time.\n\n\(person)")]
        if i % 4 == 0 { mails.insert(Mail(from: me, to: [from], hoursAgo: mails[0].hoursAgo + 20, text: "Hello \(person),\n\nHow is \(subject) going?\n\nRobin"), at: 0) }
        try thread(subject, labels: i % 3 == 0 ? ["INBOX"] : [], unread: i % 11 == 0, mails)
    }
}

func summary(_ t: (id: String, messages: [String]), _ headline: String, _ full: String, agent: String = "claude", model: String = "sonnet") throws {
    try store.saveSummary(ThreadSummary(threadId: t.id, headline: headline, full: full, coversMessageId: t.messages.last!,
                                        coversDate: Date(), sessionId: nil, agent: agent, model: model))
}

// MARK: tracked topics

let freight = try thread("Container 4471: new arrival date", labels: ["INBOX", tracked], unread: true, [
    Mail(from: me, to: [priya], cc: [june], hoursAgo: 76, text: """
    Hi Priya,

    Container 4471 was due on Thursday. The port page now says "delayed" and nothing else. Do you have a new date, and can we still make the Saturday delivery slot in Oakport?

    Thanks,
    Robin
    """),
    Mail(from: priya, to: [me], cc: [june], hoursAgo: 51, text: """
    Hi Robin,

    The ship waited two days outside the port because of fog. I asked the terminal for the unloading time and will write as soon as I have it. Saturday is not lost yet.

    Priya
    """),
    Mail(from: me, to: [priya], cc: [june], hoursAgo: 49, text: "Thank you, Priya. If Saturday fails, is Monday before 9:00 possible? The roastery closes its loading door at 9:30.\n\nRobin"),
    Mail(from: priya, to: [me], cc: [june], hoursAgo: 1.4, text: """
    Hi Robin,

    Good news. 4471 is unloaded tomorrow at 14:00, and the truck is booked:

    - Pickup: Friday, 16:30, gate 7
    - Delivery: Saturday, 08:15, Oakport loading door
    - Extra cost: none, the terminal waived the two days

    I need two things from you before Friday noon:
    1. The signed release form (attached)
    2. The name and phone number of the person who opens the door on Saturday

    Best,
    Priya
    """, files: [("release-form-4471.pdf", "application/pdf", 184_320)]),
])
try summary(freight, "Delivery is set for Saturday 08:15 · Priya needs the signed form and a contact by Friday noon",
            "The container waited two days because of fog. It is unloaded tomorrow at 14:00 and delivered on Saturday at 08:15, at no extra cost. Priya needs two things before Friday noon: the signed release form, and the name and phone number of the person who opens the door.")

let harvest = try thread("Samples from the December harvest", labels: ["INBOX", tracked], [
    Mail(from: tomas, to: [me], cc: [felix], hoursAgo: 122, text: """
    Dear Robin,

    The first lots of the December harvest are dry. I sent you four samples of 300 g each by courier today. They should arrive on Monday.

    Lot 12 is the one I am most proud of: 21 days in the shade, very clean.

    Warm regards from the farm,
    Tomás
    """, files: [("lots-december.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 48_200), ("drying-beds.jpg", "image/jpeg", 2_411_000)]),
    Mail(from: felix, to: [me, tomas], hoursAgo: 28, text: "They arrived this morning, all four bags sealed. I will roast them tonight and we can taste on Wednesday.\n\nFelix"),
    Mail(from: me, to: [tomas], cc: [felix], hoursAgo: 5.2, text: """
    Dear Tomás,

    The samples are here and we taste them on Wednesday. Could you keep 40 bags of lot 12 for us until Friday? We will confirm the amount after the tasting.

    Best,
    Robin
    """),
])
try summary(harvest, "Samples arrived · tasting on Wednesday · you asked Tomás to hold 40 bags of lot 12 until Friday",
            "Tomás sent four samples of the December harvest and recommends lot 12. Felix has them and roasts tonight. You asked Tomás to keep 40 bags of lot 12 until Friday, and he hasn't answered yet.", agent: "codex", model: "gpt-6.2-astra")

let grinder = try thread("Quote for two EG-3 grinders", labels: [tracked], [
    Mail(from: me, to: [lena], hoursAgo: 190, text: "Hello Lena,\n\nPlease send me a quote for two EG-3 grinders, 230 V, with delivery to Oakport in January.\n\nRobin"),
    Mail(from: lena, to: [me], hoursAgo: 168, text: """
    Hello Robin,

    Here is the quote. The price holds until the end of the month.

    | Item | Pieces | Price |
    |---|---|---|
    | EG-3 grinder, 230 V | 2 | 4,180.00 |
    | Burr set, steel | 2 | 260.00 |
    | Delivery to Oakport | 1 | 145.00 |

    Delivery takes three weeks from the order.

    Lena
    """, files: [("quote-2291.pdf", "application/pdf", 96_400)]),
    Mail(from: me, to: [lena], hoursAgo: 98, text: "Thank you, Lena. Is a third burr set possible at the same price? Then I can order this week.\n\nRobin"),
])
try summary(grinder, "Lena's quote ends this month · you asked for a third burr set at the same price four days ago",
            "Lena offers two EG-3 grinders with burr sets and delivery, 4,585.00 in all, until the end of the month. You asked whether a third burr set is possible at the same price. No answer for four days.")

let openingA = try thread("Bright Cup opening: coffee list", labels: ["INBOX", tracked], [
    Mail(from: anna, to: [me], cc: [omar], hoursAgo: 70, text: "Hi Robin,\n\nWe open on 18 January. For the first month we would like two espressos and one filter from you. What do you recommend for a neighbourhood with many families?\n\nAnna"),
    Mail(from: me, to: [anna], cc: [omar], hoursAgo: 66, text: "Hi Anna,\n\nI would take Harbour Blend as the house espresso, Lot 9 as the second one, and a decaf filter for the evenings. I can bring all three next week.\n\nRobin"),
    Mail(from: anna, to: [me], cc: [omar], hoursAgo: 26, text: "Perfect. Tuesday at 10:00 in the shop works for us. Omar brings the machine up to temperature.\n\nAnna"),
])
let openingB = try thread("Bright Cup: machine and water filter", labels: ["INBOX", tracked], unread: true, [
    Mail(from: omar, to: [me], cc: [anna], hoursAgo: 30, text: "Hi Robin,\n\nThe machine is in. Our water is hard (17 °dH). Which filter do you use in Oakport, and how often do you change it?\n\nOmar"),
    Mail(from: me, to: [omar], cc: [anna], hoursAgo: 27, text: "Hi Omar,\n\nWe use a softening filter with bypass at 30 % and change it every 10,000 litres. I will send you the model.\n\nRobin"),
    Mail(from: omar, to: [me], cc: [anna], hoursAgo: 3.1, text: "Thanks! Could you send the model today? The plumber comes tomorrow morning and can fit it right away.\n\nOmar"),
])
try summary(openingA, "Tasting with Anna and Omar on Tuesday at 10:00 in the shop", "Bright Cup opens on 18 January with two espressos and one filter. Anna agreed to your list. You bring all three on Tuesday at 10:00.")
try summary(openingB, "Omar needs the filter model today · the plumber comes tomorrow morning", "Their water is hard. You recommended a softening filter with 30 % bypass. Omar asks for the exact model today, because the plumber can fit it tomorrow morning.")
var group = ThreadGroup(threadIds: [openingA.id, openingB.id])
group.title = "Bright Cup opening"
group.headline = "Opens 18 January · tasting on Tuesday 10:00 · the water filter model is due today"
group.full = "Bright Cup opens on 18 January. The coffee list is agreed and tasted on Tuesday at 10:00 in the shop. Omar still needs the model of the water filter today, before the plumber comes tomorrow."
group.coversMessageIds = [openingA.messages.last!, openingB.messages.last!].sorted()
group.summarizedAt = Date(); group.agent = "claude"; group.model = "sonnet"
try store.saveGroup(group)

let hall = try thread("Riverbank Hall: Friday tasting for 40 people", labels: ["INBOX", tracked], [
    Mail(from: grace, to: [me], hoursAgo: 46, text: "Dear Robin,\n\nWe have 40 people for the tasting on Friday. Do you bring cups, or shall we rent them? And is 17:00 early enough for you to set up?\n\nKind regards,\nGrace"),
])
try summary(hall, "Grace asks who brings the cups and whether 17:00 is early enough to set up", "Forty people come to the tasting on Friday. Grace wants to know whether you bring cups or the hall rents them, and whether you can set up from 17:00.")

let labelsDone = try thread("Labels for the winter bags", labels: [doneLabel], [
    Mail(from: mei, to: [me], hoursAgo: 260, text: "Hi Robin,\n\nThe proof for the winter labels is attached. Please check the weight line.\n\nMei", files: [("winter-label-proof.pdf", "application/pdf", 612_000)]),
    Mail(from: me, to: [mei], hoursAgo: 240, text: "All good. Please print 2,000.\n\nRobin"),
    Mail(from: mei, to: [me], hoursAgo: 118, text: "Printed and on their way. Thank you!\n\nMei"),
])
try summary(labelsDone, "2,000 winter labels printed and shipped", "You approved the proof, and Mei printed and shipped 2,000 labels.")
try store.saveTracking(TrackingRecord(threadId: labelsDone.id, manual: .done))

// MARK: the rest of the inbox

func news(_ title: String, _ lines: [String]) -> String {
    "<html><body style=\"font-family:Helvetica,Arial;color:#222;max-width:600px;margin:auto\"><h2 style=\"color:#7a4a2b\">\(title)</h2>"
        + lines.map { "<p style=\"font-size:15px;line-height:1.5\">\($0)</p>" }.joined() + "</body></html>"
}
try thread("Team lunch on Thursday?", labels: ["INBOX"], unread: true, [
    Mail(from: june, to: [me, felix], hoursAgo: 0.6, text: "The new noodle place opened next door. Thursday at 12:30? I book a table for five if everyone is in.\n\nJune"),
])
try thread("Roast log, week 52", labels: ["INBOX"], unread: true, [
    Mail(from: felix, to: [me], cc: [june], hoursAgo: 2.2, text: "Hi both,\n\nThis week's log:\n\n- Harbour Blend: 14 batches, all within 2 °C\n- Lot 9: 6 batches, one thrown away (too dark)\n- Decaf: 3 batches\n\nThe afterburner needs its yearly service in January.\n\nFelix",
         files: [("roast-log-w52.csv", "text/csv", 21_400)]),
])
try thread("Your order 88213 has shipped", labels: ["INBOX"], [
    Mail(from: "Paper Lane <orders@paperlane.example>", to: [me], hoursAgo: 7, text: "Your order 88213 (500 kraft bags, 250 g) has shipped and arrives on Wednesday.",
         html: news("Your order has shipped", ["Order <b>88213</b>: 500 kraft bags, 250 g", "Arrives on <b>Wednesday</b>"])),
])
try thread("The Weekly Bean: what frost means for prices", labels: ["INBOX"], [
    Mail(from: "The Weekly Bean <hello@weeklybean.example>", to: [me], hoursAgo: 20, text: "Frost in the south, a record auction, and three recipes for cold mornings.",
         html: news("The Weekly Bean", ["Frost in the south: what it means for prices in spring.", "A record auction in Oakport.", "Three recipes for cold mornings."])),
])
try thread("Invoice 2026-1187", labels: ["INBOX"], [
    Mail(from: "Oakport Energy <billing@oakportenergy.example>", to: [me], hoursAgo: 33, text: "Your invoice for December is attached. It is paid by direct debit on 5 January.", files: [("invoice-2026-1187.pdf", "application/pdf", 88_100)]),
])
try thread("Question about your subscription boxes", labels: ["INBOX"], [
    Mail(from: "Noor Aziz <noor@example.com>", to: [me], hoursAgo: 38, text: "Hello,\n\nCan I pause my box for February? I am away for four weeks and don't want the coffee to get old.\n\nNoor"),
    Mail(from: me, to: ["Noor Aziz <noor@example.com>"], hoursAgo: 36, text: "Hello Noor,\n\nYes, of course. Your box is paused for February and starts again on 1 March.\n\nRobin"),
])
try thread("Minutes: planning for next year", labels: ["INBOX"], [
    Mail(from: june, to: [me, felix], hoursAgo: 55, text: "Hi both,\n\nThe short version:\n\n1. Second roaster in spring, if the grinder quote works out\n2. Two new cafés in January\n3. The web shop gets gift cards\n\nJune"),
])
let robots: [(String, String, String, [String])] = [
    ("Shop Monitor <alerts@shopmonitor.example>", "Checkout slower than usual", "The checkout page took 4.1 s at 09:20. It is back to normal.", ["Label_10"]),
    ("Shop Monitor <alerts@shopmonitor.example>", "Nightly backup finished", "The backup finished in 6 minutes.", ["Label_10"]),
    ("Code Host <noreply@codehost.example>", "[web-shop] Build passed on main", "Build 1204 passed in 3 min 12 s.", ["Label_11"]),
    ("Code Host <noreply@codehost.example>", "[web-shop] Gift cards: ready for review", "Ivo asked for your review.", ["Label_11"]),
    ("Calendar <no-reply@calendar.example>", "Reminder: tasting, Wednesday 15:00", "Tasting of the December samples, Wednesday 15:00.", []),
]
for (i, r) in robots.enumerated() {
    try thread(r.1, labels: r.3, [Mail(from: r.0, to: [me], hoursAgo: 9 + Double(i) * 11, text: r.2)])
}
for i in 0..<18 {
    let subjects = ["Delivery note", "Opening hours over the holidays", "New price list", "Photo from the tasting", "Your parcel is on its way", "Meeting moved to 14:00"]
    let who = [mei, lena, anna, june, "Parcel Point <info@parcelpoint.example>", felix]
    try thread(subjects[i % 6] + (i >= 6 ? " (\(i / 6 + 1))" : ""), labels: [], [
        Mail(from: who[i % 6], to: [me], hoursAgo: 80 + Double(i) * 29, text: "Hello Robin,\n\nplease find the details below. Nothing to do on your side.\n\nBest regards"),
    ])
}

// MARK: a long topic

if args.contains("--long") {
    let filler = ["The walls are painted on Monday, and the floor gets two days to dry before anybody walks on it.",
                  "The electrician needs the final plan for the lamps over the tables, with the heights.",
                  "Water and waste are on the left side; moving them would cost a week.",
                  "The shelves for the bags are made of the same oak as the tables, and the lower one is deep enough for the grinders."]
    /// What was written, with the emails before it quoted under it.
    func body(_ n: Int, _ quoted: String) -> String {
        var h = "<div style=\"display:none\">hidden counter preheader</div><p>Hi Robin,</p>"
        for k in 0..<(3 + n % 3) { h += "<p>\(filler[(n + k) % 4])</p>" }
        switch n {
        case 1: h += "<p>The new <b>coun</b>ter is 3.40 m long. The <b>counter</b> top comes in two pieces:</p><ul><li>Counter, left: 1.90 m</li><li>Counter, right: 1.50 m</li></ul>"
        case 3: h += "<table border=1><tr><th>Part</th><th>Size</th><th>Price</th></tr><tr><td>Counter top</td><td>3.40 m</td><td>€ 2,900</td></tr><tr><td>Lamps</td><td>6</td><td>€ 540</td></tr><tr><td>Shelf</td><td>2.10 m, next to the counter</td><td>€ 760</td></tr></table>"
        case 5: h += "<pre>room:\n  counter: 3.40\n  tables: 9\n  a very long line that says where the counter stands, measured from the door on the street side to the first table at the window: 2.85</pre>"
        case 6: h += "<div style=\"background:#f4efe6;border:1px solid #ddd;padding:16px\"><p>Agreed on the phone: the counter comes on Thursday.</p></div>"
        case 8: h += "<p>One last thing about the coun\u{00AD}ter: the <a href=\"https://oak.example/counter\">counter drawing</a> is final.</p>"
        default: break
        }
        for k in 0..<(2 + n % 2) { h += "<p>\(filler[(n + k + 2) % 4])</p>" }
        return h + "<p>Best,<br>Lena</p>" + quoted
    }
    var quoted = "", mails: [Mail] = []
    for n in 0..<9 {
        let own = body(n, "")
        // One earlier email isn't in the topic itself: it is only quoted.
        let old = n == 7 ? "<div class=gmail_quote><div>On Mon, 14 Dec 2026 at 09:12, Omar Haddad wrote:</div><blockquote><p>Forwarding what the carpenter said: the counter can be 20 cm shorter.</p></blockquote></div>" : quoted
        let html = "<html><body>" + own + old + "</body></html>"
        mails.append(Mail(from: n % 3 == 2 ? me : "Lena Fischer <lena@fischerandoak.example>", to: [n % 3 == 2 ? "Lena Fischer <lena@fischerandoak.example>" : me],
                          hoursAgo: 60 - Double(n) * 7, text: MessageParser.plainText(fromHTML: html), html: html))
        quoted = "<div class=gmail_quote><div>On Tue, \(15 + n) Dec 2026 at 10:3\(n), Lena Fischer wrote:</div><blockquote>\(own)\(quoted)</blockquote></div>"
    }
    try thread("Café fit-out: the whole plan", labels: ["INBOX"], mails)
}

// MARK: Gmail's side (DemoGmail): filters that skip the inbox, and the mail they keep off this Mac

let gmailLabels = [("Label_1", "tracked"), ("Label_2", "tracked-done"), ("Label_3", "tracked-cancelled"), ("Label_10", "shop alerts"), ("Label_11", "code")]
    .map { ["id": $0.0, "name": $0.1, "type": "user"] }
func filter(_ n: Int, _ criteria: [String: Any], label: String? = nil) -> [String: Any] {
    ["id": "filter-\(n)", "criteria": criteria, "action": ["addLabelIds": label.map { [$0] } ?? [], "removeLabelIds": ["INBOX"]]]
}
let gmailFilters = [
    filter(1, ["from": "alerts@shopmonitor.example"], label: "Label_10"),
    filter(2, ["from": "noreply@codehost.example"], label: "Label_11"),
    filter(3, ["from": "no-reply@calendar.example", "subject": "Reminder"]),
    filter(4, ["from": "offers@supplydepot.example OR offers@cupworld.example"]),
]
var remote: [[String: Any]] = []
let kinds: [(String, [String], String, String?)] = [
    ("Shop Monitor <alerts@shopmonitor.example>", ["Checkout slower than usual", "Nightly backup finished", "Error rate back to normal", "Certificate renews in 14 days"], "All checks ran. Nothing for you to do.", "Label_10"),
    ("Code Host <noreply@codehost.example>", ["[web-shop] Build passed on main", "[web-shop] Ivo pushed 2 commits", "[labels] Release 1.4 is out"], "See the details on the project page.", "Label_11"),
    ("Calendar <no-reply@calendar.example>", ["Reminder: tasting, Wednesday 15:00", "Reminder: call with Bright Cup"], "This event starts in 30 minutes.", nil),
    ("Supply Depot <offers@supplydepot.example>", ["20% off filters this week", "New: compostable cup lids"], "Our offers for cafés and roasters.", nil),
]
for i in 0..<90 {
    let k = kinds[[0, 1, 0, 2, 0, 1, 3][i % 7]]
    let id = hex(900_000 + i * 10)
    let date = Date().addingTimeInterval(-(1.4 + Double(i) * 6.3) * 3600)
    let headers = [("From", k.0), ("To", me), ("Subject", k.1[i % k.1.count]), ("Message-ID", "<\(id)@mail.example>")].map { ["name": $0.0, "value": $0.1] }
    let labels = [k.3].compactMap { $0 } + (i % 3 == 0 ? ["UNREAD"] : [])
    let body: [String: Any] = ["size": k.2.utf8.count, "data": Data(k.2.utf8).base64URLEncodedString()]
    remote.append(["id": id, "threadId": id, "labelIds": labels, "snippet": k.2, "historyId": "1",
                   "internalDate": String(Int(date.timeIntervalSince1970 * 1000)),
                   "payload": ["partId": "", "mimeType": "text/plain", "filename": "", "headers": headers, "body": body] as [String: Any]])
}
let gmail = try JSONSerialization.data(withJSONObject: ["filters": gmailFilters, "labels": gmailLabels, "messages": remote])
try gmail.write(to: URL(fileURLWithPath: folder.path + "/" + DemoGmail.fileName))
let demo = try JSONDecoder().decode(DemoGmail.File.self, from: gmail)
_ = try MailFilterStore(folder: folder, accountId: account.id).change(by: "demo-mailbox") { set in
    _ = set.update(demo.filters.compactMap { MailFilter($0, labels: demo.labels) })
}

// MARK: message summaries, drafts, signatures

try store.saveMessageSummary(MessageSummary(threadId: freight.id, messageId: freight.messages[3],
    headline: "Delivery Saturday 08:15 · needs the signed form and a contact by Friday noon",
    full: "Priya booked the truck: pickup Friday 16:30, delivery Saturday 08:15, no extra cost. Before Friday noon Priya needs the signed release form and the name and phone number of the person at the door.",
    automatic: true, sessionId: nil, agent: "claude", model: "sonnet"))

let drafts = DraftStore(folder: folder, accountId: account.id)
if let t = store.loadThread(freight.id), let m = store.loadMessages(of: t).last {
    var d = ReplyBuilder.reply(to: m, all: true, me: account.email, createdBy: "claude")
    d.lastEditedBy = "claude"
    try drafts.create(d, body: """
    Hi Priya,

    Thank you, that is great news. The two things you need:

    1. The signed release form is attached.
    2. At the door on Saturday: Felix Ortega, 555 0142. Felix is there from 07:45.

    Could the driver call Felix ten minutes before arriving?

    Best,
    Robin
    """)
}
let new = DraftRecord(kind: .new, from: account.email, to: ["Grace Whitfield <grace@riverbankhall.example>"], subject: "Friday tasting: cups and setup", createdBy: "user")
try drafts.create(new, body: "Dear Grace,\n\nWe bring 50 cups, so there is no need to rent any. 17:00 is early enough.\n\nKind regards,\nRobin")

try crowd()
print("made \(made) threads for \(account.email) in \(folder.path)")

// MARK: a second account

if args.contains("--two") {
    let before = made
    me = "Robin Hale <robin.hale@gmail.example>"
    account = AccountRecord(email: "robin.hale@gmail.example", displayName: "Robin Hale", mossLabelId: tracked, mossLabelName: "tracked",
                            createdAt: Date().addingTimeInterval(60))
    account.doneLabelId = doneLabel
    account.cancelledLabelId = cancelledLabel
    account.clientKind = .personal
    account.name = "Personal"
    account.description = "Doctor, bank and family. No shopping and no newsletters."
    account.color = .purple
    store = MailStore(folder: folder, accountId: account.id)
    try store.saveAccount(account)
    try store.saveSync(sync)
    try signIn(account.id)
    let nadia = "Nadia Hale <nadia@hale.example>", clinic = "Elm Street Clinic <hello@elmstreetclinic.example>"
    let bank = "Northfield Bank <service@northfieldbank.example>", grace2 = "Grace Whitfield <grace.whitfield@gmail.example>"
    let checkup = try thread("Your check-up on 14 January", labels: ["INBOX", tracked], unread: true, [
        Mail(from: clinic, to: [me], hoursAgo: 5, text: "Dear Robin Hale,\n\nYour check-up is on Thursday, 14 January, at 9:40. Please tell us by Monday if you can come, and bring your list of medicines.\n\nElm Street Clinic"),
    ])
    try summary(checkup, "Check-up on 14 January, 9:40", "The clinic wants an answer by Monday, and a list of your medicines.")
    _ = try thread("Grandma's birthday", labels: ["INBOX"], unread: true, [
        Mail(from: nadia, to: [me], hoursAgo: 9, text: "Hi Robin,\n\nShe turns 80 on the 23rd. I booked the back room at the Lantern for 14 people. Can you bring the coffee and make the photo book?\n\nNadia"),
    ])
    _ = try thread("Coffee on Sunday?", labels: ["INBOX", tracked], [
        Mail(from: me, to: [grace2], hoursAgo: 40, text: "Hi Grace,\n\nAre you in town on Sunday? I have a new coffee you should try.\n\nRobin"),
        Mail(from: grace2, to: [me], hoursAgo: 28, text: "I am! 15:00 at yours? I bring cake.\n\nGrace"),
    ])
    _ = try thread("Your statement for December", labels: ["INBOX"], [
        Mail(from: bank, to: [me], hoursAgo: 60, text: "Your statement for December is ready in the app.", files: [("statement-december.pdf", "application/pdf", 88_212)]),
    ])
    try DraftStore(folder: folder, accountId: account.id).create(
        DraftRecord(kind: .new, from: account.email, to: [nadia], subject: "The photo book", createdBy: "user"),
        body: "Hi Nadia,\n\nI have 40 photos already. Can you send me the ones from the lake?\n\nRobin")
    try crowd()
    print("made \(made - before) threads for \(account.email)")

    if args.contains("--asks") {
        // The first belongs in the other account.
        for (id, r, minutes, text) in [
            (AccountRecord(email: "robin@juniper.example").id,
             DraftRecord(kind: .new, from: "robin@juniper.example", to: [clinic], subject: "Moving my check-up on January 14", createdBy: "claude"), 2.0,
             "Hello,\n\nI have a check-up on Thursday, January 14 at 9:30. Could I move it to the week after, any morning except Tuesday?\n\nThank you, Robin Hale"),
            (account.id, DraftRecord(kind: .reply, threadId: checkup.id, from: account.email, to: [clinic], subject: "Re: Your check-up on 14 January", createdBy: "codex"), 1.0,
             "Hello,\n\nYes, I will be there. My medicines are on the list below.\n\nRobin Hale"),
        ] {
            var r = r
            r.status = .sendRequested
            r.sendRequestedBy = r.createdBy
            r.quotedMessageId = r.kind == .reply ? checkup.messages.last : nil
            r.updatedAt = Date().addingTimeInterval(-minutes * 60)
            try DraftStore(folder: folder, accountId: id).create(r, body: text)
        }
    }

    // Removed from the app, and its mail stayed.
    me = "Robin Hale <robin@teahouse.example>"
    account = AccountRecord(email: "robin@teahouse.example", displayName: "Robin Hale", mossLabelId: tracked, mossLabelName: "tracked",
                            createdAt: Date().addingTimeInterval(-86400 * 200))
    account.name = "Tea house"
    account.description = "The tea house on Elm Street, closed in autumn"
    account.color = .bronze
    account.removedAt = Date().addingTimeInterval(-86400 * 48)
    store = MailStore(folder: folder, accountId: account.id)
    try store.saveAccount(account)
    _ = try thread("Thank you for six good years", labels: ["INBOX"], [
        Mail(from: "Lena Fischer <lena@harbourmill.example>", to: [me], hoursAgo: 24 * 55, text: "Dear Robin,\n\nWe will miss the Tuesdays. Come by for a coffee.\n\nLena"),
    ])
    try DraftStore(folder: folder, accountId: account.id).create(
        DraftRecord(kind: .new, from: account.email, to: ["Lena Fischer <lena@harbourmill.example>"], subject: "Thank you", createdBy: "user"),
        body: "Dear Lena,\n\nI will!\n\nRobin")
}
