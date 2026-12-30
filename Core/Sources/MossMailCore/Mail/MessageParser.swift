import Foundation

/// Turns Gmail's `full` message format into `StoredMessage`.
public enum MessageParser {
    public static func parse(_ m: Gmail.Message) -> StoredMessage {
        let headers = m.payload?.headers ?? []
        func header(_ name: String) -> String? {
            headers.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value
        }
        var text: String?
        var html: String?
        var attachments: [StoredAttachment] = []
        if let payload = m.payload { walk(payload, text: &text, html: &html, attachments: &attachments) }

        return StoredMessage(
            id: m.id,
            threadId: m.threadId,
            labelIds: m.labelIds ?? [],
            date: m.date,
            historyId: m.historyId,
            snippet: decodeEntities(m.snippet ?? ""),
            from: EmailAddress.parseList(header("From")).first,
            to: EmailAddress.parseList(header("To")),
            cc: EmailAddress.parseList(header("Cc")),
            bcc: EmailAddress.parseList(header("Bcc")),
            replyTo: EmailAddress.parseList(header("Reply-To")),
            subject: header("Subject") ?? "",
            messageIdHeader: header("Message-ID") ?? header("Message-Id"),
            inReplyTo: header("In-Reply-To"),
            references: header("References"),
            listUnsubscribe: header("List-Unsubscribe"),
            textBody: text,
            htmlBody: html,
            attachments: attachments,
            sizeEstimate: m.sizeEstimate
        )
    }

    /// Depth-first: the first text/plain and text/html that are not attachments become the bodies; everything
    /// with a filename (or an attachment id) is an attachment.
    static func walk(_ part: Gmail.Part, text: inout String?, html: inout String?, attachments: inout [StoredAttachment]) {
        let mime = (part.mimeType ?? "").lowercased()
        let disposition = headerValue(part, "Content-Disposition")?.lowercased() ?? ""
        let filename = part.filename ?? ""
        if let children = part.parts, !children.isEmpty {
            for child in children { walk(child, text: &text, html: &html, attachments: &attachments) }
            return
        }
        let isAttachment = !filename.isEmpty || disposition.hasPrefix("attachment")
        if !isAttachment, mime == "text/plain" || mime == "text/html", let data = part.body?.data.flatMap(Data.init(base64URL:)) {
            let charset = parameter("charset", in: headerValue(part, "Content-Type"))
            let string = decode(data, charset: charset)
            if mime == "text/plain", text == nil { text = string } else if mime == "text/html", html == nil { html = string }
            return
        }
        if isAttachment || part.body?.attachmentId != nil {
            var cid = headerValue(part, "Content-ID")
            cid = cid?.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            attachments.append(StoredAttachment(
                partId: part.partId ?? "", attachmentId: part.body?.attachmentId,
                filename: filename.isEmpty ? "attachment" : filename,
                mimeType: mime.isEmpty ? "application/octet-stream" : mime,
                size: part.body?.size ?? 0, contentId: cid))
        }
    }

    static func headerValue(_ part: Gmail.Part, _ name: String) -> String? {
        part.headers?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value
    }

    static func parameter(_ name: String, in header: String?) -> String? {
        guard let header else { return nil }
        for piece in header.split(separator: ";").dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, kv[0].lowercased() == name {
                return kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    public static func decode(_ data: Data, charset: String?) -> String {
        if let charset, !charset.isEmpty {
            let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: data, encoding: enc) { return s }
            }
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// Gmail's snippets carry HTML entities (`&#39;`, `&amp;`).
    /// One pass: `&name;` and `&#NNN;` decoded where they stand (an entity's result is not decoded again). Works
    /// on Unicode scalars: as Characters, a `;` followed by a joiner (U+200C, common in preheader padding) is one
    /// Character and would not be seen.
    public static func decodeEntities(_ s: String) -> String {
        guard s.utf8.contains(UInt8(ascii: "&")) else { return s }
        let scalars = Array(s.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            guard c == "&" else { out.append(c); i += 1; continue }
            // The name runs to a `;` within 8 scalars.
            var j = i + 1
            while j < scalars.count, j - i <= 8, scalars[j] != ";", scalars[j] != "&" { j += 1 }
            guard j < scalars.count, scalars[j] == ";", j > i + 1 else { out.append(c); i += 1; continue }
            var name = String.UnicodeScalarView()
            name.append(contentsOf: scalars[(i + 1)..<j])
            let key = String(name)
            if let v = namedEntities[key] {
                out.append(contentsOf: v.unicodeScalars)
            } else if key.hasPrefix("#"), (2...7).contains(key.unicodeScalars.count),
                      key.unicodeScalars.dropFirst().allSatisfy({ ("0"..."9").contains($0) }) {
                if let n = UInt32(key.dropFirst()), let u = Unicode.Scalar(n) { out.append(u) }
            } else {
                out.append(c); i += 1; continue
            }
            i = j + 1
        }
        return String(out)
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "#39": "'", "apos": "'", "nbsp": " ",
        // Seen in marketing and Outlook mail.
        "zwnj": "\u{200C}", "zwj": "\u{200D}", "shy": "\u{00AD}", "copy": "©", "reg": "®", "trade": "™",
        "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bull": "•", "middot": "·", "euro": "€", "pound": "£", "laquo": "«", "raquo": "»", "times": "×",
    ]

    /// Everything in an HTML body as text, for the thread view's full view (`v`): quoted and forwarded history
    /// kept, each image shown as `[image: name]` (tracking pixels left out), rules as a line.
    public static func fullText(fromHTML html: String) -> String {
        var s = html.regexReplacing("(?is)<(script|style|head)[^>]*>.*?</\\1>", with: "")
        s = replaceImages(s)
        s = s.regexReplacing("(?i)<hr[^>]*>", with: "\n────────\n")
        s = s.regexReplacing("(?i)</?blockquote[^>]*>", with: "\n")
        return plainText(fromHTML: s)
    }

    /// Names of the images an HTML body shows (not tracking pixels), for "N images not shown".
    public static func imageNames(inHTML html: String) -> [String] {
        guard let re = CachedRegex.get("<img\\b[^>]*>", caseInsensitive: true) else { return [] }
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { imageName(ns.substring(with: $0.range)) }
    }

    private static func replaceImages(_ html: String, with replacement: (String) -> String = { tag in
        imageName(tag).map { "[image: \($0)]" } ?? ""
    }) -> String {
        guard let re = CachedRegex.get("<img\\b[^>]*>", caseInsensitive: true) else { return html }
        let ns = html as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += replacement(ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// An image of an HTML body, for the inline image view (`m`).
    public struct InlineImage: Equatable, Sendable {
        public var src: String
        public var name: String
        /// The tag's own width and height in pixels, when it gives them.
        public var width: Int?
        public var height: Int?

        /// An icon (48 px or less by its tag): logos, social links, decoration. Hiding it loses nothing.
        public var isIcon: Bool { (width != nil || height != nil) && max(width ?? 0, height ?? 0) <= 48 }
    }

    /// Marks an image's place in `textWithImages`: U+FFFC, its index, U+FFFC.
    public static let imageSlot = "\u{FFFC}"

    /// The body as text like `fullText`, with each image's place kept as a slot (`imageSlot` + index +
    /// `imageSlot`) instead of its name. Tracking pixels are dropped.
    public static func textWithImages(fromHTML html: String) -> (text: String, images: [InlineImage]) {
        var images: [InlineImage] = []
        var s = html.regexReplacing("(?is)<(script|style|head)[^>]*>.*?</\\1>", with: "")
        s = replaceImages(s) { tag in
            guard let name = imageName(tag) else { return "" }
            images.append(InlineImage(src: attr("src", in: tag) ?? "", name: name,
                                      width: pixels("width", in: tag), height: pixels("height", in: tag)))
            return imageSlot + "\(images.count - 1)" + imageSlot
        }
        s = s.regexReplacing("(?i)<hr[^>]*>", with: "\n────────\n")
        s = s.regexReplacing("(?i)</?blockquote[^>]*>", with: "\n")
        return (plainText(fromHTML: s), images)
    }

    /// A tag's attribute value: quoted with " or ', or unquoted (`src=https://…`, `width=60px`).
    static func attr(_ name: String, in tag: String) -> String? {
        let pattern = "(?i)(?<![-\\w])\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>\"']+))"
        guard let re = CachedRegex.get(pattern),
              let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for g in 1...3 where m.range(at: g).location != NSNotFound {
            if let r = Range(m.range(at: g), in: tag) { return decodeEntities(String(tag[r])) }
        }
        return nil
    }

    /// An image's width or height in CSS pixels: the attribute (`154`, `60px`; not `100%`), else the inline
    /// style's `width: 24px`.
    static func pixels(_ name: String, in tag: String) -> Int? {
        func number(_ text: String) -> Int? {
            let t = text.trimmingCharacters(in: .whitespaces).lowercased()
            guard !t.hasSuffix("%"), let v = Double(t.hasSuffix("px") ? String(t.dropLast(2)) : t), v > 0 else { return nil }
            return Int(v.rounded())
        }
        if let a = attr(name, in: tag), let v = number(a) { return v }
        guard let style = attr("style", in: tag),
              let re = CachedRegex.get("(?i)(?<![-\\w])\(name)\\s*:\\s*([0-9.]+)px"),
              let m = re.firstMatch(in: style, range: NSRange(style.startIndex..., in: style)),
              let r = Range(m.range(at: 1), in: style) else { return nil }
        return number(String(style[r]))
    }

    /// The content ids an HTML body's images point at (`src="cid:…"`), in order, without repeats.
    public static func contentIds(in html: String) -> [String] {
        var ids: [String] = []
        _ = replaceImages(html) { tag in
            if let src = attr("src", in: tag), src.lowercased().hasPrefix("cid:") {
                let id = String(src.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
                if !ids.contains(id) { ids.append(id) }
            }
            return tag
        }
        return ids
    }

    /// The HTML with each `cid:` image source that `sources` has (content id → URL, e.g. a data: URL) replaced.
    public static func replacingContentIds(in html: String, with sources: [String: String]) -> String {
        guard !sources.isEmpty else { return html }
        return replaceImages(html) { tag in
            guard let src = attr("src", in: tag), src.lowercased().hasPrefix("cid:") else { return tag }
            let id = String(src.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            guard let url = sources[id], let re = CachedRegex.get("(?i)(?<![-\\w])src\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>\"']+)") else { return tag }
            return re.stringByReplacingMatches(in: tag, range: NSRange(tag.startIndex..., in: tag),
                                               withTemplate: NSRegularExpression.escapedTemplate(for: "src=\"\(url)\""))
        }
    }

    /// How many of an HTML body's images load from the internet (blocked until `i`).
    public static func remoteImageCount(in html: String) -> Int {
        var n = 0
        _ = replaceImages(html) { tag in
            if let src = attr("src", in: tag)?.lowercased(), src.hasPrefix("http:") || src.hasPrefix("https:") { n += 1 }
            return tag
        }
        return n
    }

    /// An `<img>` tag's name: its alt text, else the file name in its src. nil for 1×1 tracking pixels.
    static func imageName(_ tag: String) -> String? {
        func attr(_ name: String) -> String? { Self.attr(name, in: tag) }
        if attr("width") == "1" || attr("height") == "1" { return nil }
        if let alt = attr("alt")?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty { return alt }
        guard let src = attr("src"), !src.isEmpty else { return "image" }
        if src.lowercased().hasPrefix("data:") { return "image" }
        let path = src.lowercased().hasPrefix("cid:") ? String(src.dropFirst(4)) : (URL(string: src)?.lastPathComponent ?? src)
        let name = path.components(separatedBy: "@").first ?? path
        return name.isEmpty || name == "/" ? "image" : name
    }

    /// Plain text for display and search when a message has only HTML.
    public static func plainText(fromHTML html: String) -> String {
        var s = html
        s = s.regexReplacing("(?is)<(script|style|head)[^>]*>.*?</\\1>", with: "")
        s = s.regexReplacing("(?i)<br\\s*/?>", with: "\n")
        s = s.regexReplacing("(?i)</(p|div|tr|li|h[1-6]|blockquote)>", with: "\n")
        s = s.regexReplacing("<[^>]+>", with: "")
        s = decodeEntities(s)
        // Blank-looking lines are blank: Outlook fills its HTML with paragraphs of non-breaking and zero-width spaces.
        s = s.regexReplacing("[\\u00A0\\u200B\\u200C\\u200D\\u2060\\uFEFF]", with: " ")
        s = s.regexReplacing("\r\n?", with: "\n")
        s = s.regexReplacing("[ \\t]+\\n", with: "\n")
        s = s.regexReplacing("\\n{3,}", with: "\n\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension StoredMessage {
    /// The body as plain text: the text part, else the HTML stripped.
    public var plainBody: String {
        if let textBody, !textBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return textBody }
        if let htmlBody { return MessageParser.plainText(fromHTML: htmlBody) }
        return snippet
    }
}

extension StoredThread {
    /// Builds the thread record from its messages (oldest first).
    public static func make(id: String, historyId: String?, messages: [StoredMessage], origin: ThreadOrigin,
                            account: String) -> StoredThread {
        let sorted = messages.sorted { $0.date < $1.date }
        var labels: [String] = []
        for m in sorted { for l in m.labelIds where !labels.contains(l) { labels.append(l) } }
        var people: [EmailAddress] = []
        for m in sorted {
            for a in [m.from].compactMap({ $0 }) + m.to + m.cc where !people.contains(where: { $0.email == a.email }) {
                people.append(a)
            }
        }
        let visible = sorted.filter { !$0.isDraft }
        let last = visible.last ?? sorted.last
        let subject = (sorted.first(where: { !$0.subject.isEmpty })?.subject) ?? ""
        return StoredThread(
            id: id, historyId: historyId, subject: subject, snippet: last?.snippet ?? "",
            messageIds: sorted.map(\.id), labelIds: labels, participants: people,
            lastDate: last?.date ?? Date(timeIntervalSince1970: 0), lastFrom: last?.from,
            unread: sorted.contains(where: \.isUnread), hasAttachment: sorted.contains(where: { !$0.attachments.isEmpty }),
            origin: origin, updatedAt: Date())
    }
}
