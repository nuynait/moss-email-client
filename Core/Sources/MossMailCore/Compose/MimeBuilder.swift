import Foundation

/// Builds the RFC 2822 message the app sends (DESIGN.md §11): `multipart/alternative` (plain + HTML), wrapped in
/// `multipart/mixed` when there are attachments. Replies quote the message they answer the Gmail way.
public struct OutgoingMessage: Sendable {
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var subject: String
    /// Markdown-lite body as stored in `draft.md`.
    public var body: String
    public var inReplyTo: String?
    public var references: String?
    /// The message being answered or forwarded, quoted under the body.
    public var quoted: StoredMessage?
    public var forward = false
    public var attachments: [(filename: String, data: Data)]
    public var date: Date

    public init(from: EmailAddress, to: [EmailAddress], cc: [EmailAddress] = [], bcc: [EmailAddress] = [], subject: String,
                body: String, inReplyTo: String? = nil, references: String? = nil, quoted: StoredMessage? = nil,
                forward: Bool = false, attachments: [(filename: String, data: Data)] = [], date: Date = Date()) {
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.inReplyTo = inReplyTo
        self.references = references
        self.quoted = quoted
        self.forward = forward
        self.attachments = attachments
        self.date = date
    }
}

public enum MimeBuilder {
    public static func build(_ m: OutgoingMessage, boundarySeed: String = UUID().uuidString) -> Data {
        let alt = "alt-" + boundarySeed
        let mixed = "mix-" + boundarySeed
        var headers: [String] = []
        headers.append("From: " + encodeAddresses([m.from]))
        if !m.to.isEmpty { headers.append("To: " + encodeAddresses(m.to)) }
        if !m.cc.isEmpty { headers.append("Cc: " + encodeAddresses(m.cc)) }
        // Gmail reads Bcc from the raw message and removes it before delivery.
        if !m.bcc.isEmpty { headers.append("Bcc: " + encodeAddresses(m.bcc)) }
        headers.append("Subject: " + encodeHeader(m.subject))
        headers.append("Date: " + rfc2822(m.date))
        if let r = m.inReplyTo, !r.isEmpty { headers.append("In-Reply-To: " + r) }
        if let r = m.references, !r.isEmpty { headers.append("References: " + r) }
        headers.append("MIME-Version: 1.0")

        let plain = plainText(m)
        let html = htmlText(m)
        var altPart = "Content-Type: multipart/alternative; boundary=\"\(alt)\"\r\n\r\n"
        altPart += "--\(alt)\r\n" + textPart("text/plain", plain)
        altPart += "--\(alt)\r\n" + textPart("text/html", html)
        altPart += "--\(alt)--\r\n"

        var out = headers.joined(separator: "\r\n") + "\r\n"
        if m.attachments.isEmpty {
            out += altPart
        } else {
            out += "Content-Type: multipart/mixed; boundary=\"\(mixed)\"\r\n\r\n"
            out += "--\(mixed)\r\n" + altPart
            for a in m.attachments {
                out += "--\(mixed)\r\n"
                out += "Content-Type: \(mimeType(a.filename)); name=\(filenameParam(a.filename))\r\n"
                out += "Content-Disposition: attachment; filename=\(filenameParam(a.filename))\r\n"
                out += "Content-Transfer-Encoding: base64\r\n\r\n"
                out += base64Lines(a.data)
            }
            out += "--\(mixed)--\r\n"
        }
        return Data(out.utf8)
    }

    // MARK: bodies

    static func plainText(_ m: OutgoingMessage) -> String {
        var text = MarkdownLite.plain(m.body)
        if let q = m.quoted {
            if m.forward {
                text += "\n\n---------- Forwarded message ---------\n" + forwardHeaderLines(q).joined(separator: "\n") + "\n\n" + q.plainBody
            } else {
                text += "\n\n" + attribution(q) + "\n" + q.plainBody.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
                    .joined(separator: "\n")
            }
        }
        return text
    }

    static func htmlText(_ m: OutgoingMessage) -> String {
        var html = MarkdownLite.html(m.body)
        if let q = m.quoted {
            let original = q.htmlBody.map(bodyContent) ?? "<div dir=\"ltr\">" + MarkdownLite.escape(q.plainBody)
                .replacingOccurrences(of: "\n", with: "<br>") + "</div>"
            if m.forward {
                let head = forwardHeaderLines(q).map(MarkdownLite.escape).joined(separator: "<br>")
                html += "<br><div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">---------- Forwarded message ---------<br>"
                    + head + "<br></div><br><br>" + original + "</div>"
            } else {
                html += "<br><div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">" + MarkdownLite.escape(attribution(q))
                    + "<br></div><blockquote class=\"gmail_quote\" style=\"margin:0px 0px 0px 0.8ex;border-left:1px solid rgb(204,204,204);padding-left:1ex\">"
                    + original + "</blockquote></div>"
            }
        }
        return html
    }

    /// "On Wed, Dec 9, 2026 at 11:29 AM Dave Smith <dave@example.com> wrote:"
    static func attribution(_ q: StoredMessage) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, MMM d, yyyy 'at' h:mm a"
        let who = q.from.map { a in a.name.map { "\($0) <\(a.email)>" } ?? a.email } ?? "someone"
        return "On \(f.string(from: q.date)) \(who) wrote:"
    }

    static func forwardHeaderLines(_ q: StoredMessage) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, MMM d, yyyy 'at' h:mm a"
        var lines = ["From: " + (q.from?.headerValue ?? ""), "Date: " + f.string(from: q.date), "Subject: " + q.subject]
        if !q.to.isEmpty { lines.append("To: " + q.to.map(\.headerValue).joined(separator: ", ")) }
        if !q.cc.isEmpty { lines.append("Cc: " + q.cc.map(\.headerValue).joined(separator: ", ")) }
        return lines
    }

    /// The inside of `<body>` when the stored HTML is a whole document.
    static func bodyContent(_ html: String) -> String {
        guard let open = html.range(of: "<body[^>]*>", options: [.regularExpression, .caseInsensitive]) else { return html }
        let rest = html[open.upperBound...]
        if let close = rest.range(of: "</body>", options: .caseInsensitive) { return String(rest[..<close.lowerBound]) }
        return String(rest)
    }

    // MARK: encoding

    static func textPart(_ type: String, _ text: String) -> String {
        "Content-Type: \(type); charset=\"UTF-8\"\r\nContent-Transfer-Encoding: base64\r\n\r\n" + base64Lines(Data(text.utf8))
    }

    static func base64Lines(_ data: Data) -> String {
        let s = data.base64EncodedString()
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 76, limitedBy: s.endIndex) ?? s.endIndex
            out += s[i..<j] + "\r\n"
            i = j
        }
        return out
    }

    /// RFC 2047 encoded-word when the value is not plain ASCII.
    static func encodeHeader(_ value: String) -> String {
        let clean = value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        guard clean.unicodeScalars.contains(where: { !$0.isASCII }) else { return clean }
        return "=?UTF-8?B?" + Data(clean.utf8).base64EncodedString() + "?="
    }

    static func encodeAddresses(_ list: [EmailAddress]) -> String {
        list.map { a in
            guard let name = a.name, !name.isEmpty else { return a.email }
            if name.unicodeScalars.contains(where: { !$0.isASCII }) { return encodeHeader(name) + " <\(a.email)>" }
            return a.headerValue
        }.joined(separator: ", ")
    }

    static func filenameParam(_ name: String) -> String {
        let clean = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        if clean.unicodeScalars.allSatisfy(\.isASCII) { return "\"\(clean)\"" }
        return "\"" + encodeHeader(clean) + "\""
    }

    static func rfc2822(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }

    static func mimeType(_ filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "txt", "log", "md": return "text/plain"
        case "csv": return "text/csv"
        case "json": return "application/json"
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "zip": return "application/zip"
        case "html", "htm": return "text/html"
        default: return "application/octet-stream"
        }
    }
}
