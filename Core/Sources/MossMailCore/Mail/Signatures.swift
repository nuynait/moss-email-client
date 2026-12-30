import Foundation

/// `accounts/<id>/signatures.json`: the account's signatures (DESIGN.md §38). Belongs to the account, so each
/// account of several keeps its own.
public struct Signature: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// A short name to pick it by ("Work", "Short").
    public var name: String
    /// The text added at the end of an email, line by line (no "-- " line unless the person writes one).
    public var text: String

    public init(id: String = "sig-" + UUID().uuidString.prefix(8).lowercased(), name: String, text: String) {
        self.id = id
        self.name = name
        self.text = text
    }
}

public struct SignatureSettings: Codable, Equatable, Sendable {
    public var version = 1
    public var signatures: [Signature] = []
    public var defaultId: String?
    /// New drafts started in the app (new email, reply, forward) begin with the default signature. Off by default.
    public var insertInNewDrafts = false
    /// `mossmail signatures` shows them to agents (the Gmail skill picks one). On by default.
    public var shareWithAgents = true

    public init() {}

    public var defaultSignature: Signature? {
        signatures.first { $0.id == defaultId } ?? signatures.first
    }

    /// The signature the body ends with (the longest that matches), if any.
    public func current(in body: String) -> Signature? {
        let end = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return signatures
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.text.count > $1.text.count }
            .first { end.hasSuffix($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The body with its ending signature replaced by `next` (nil removes it); with no signature at the end, `next`
    /// is added after a blank line. The sign-off line above stays.
    public func swap(in body: String, to next: Signature?) -> String {
        var text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cur = current(in: body) {
            text.removeLast(cur.text.trimmingCharacters(in: .whitespacesAndNewlines).count)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines.subtracting(.newlines))
            while text.hasSuffix("\n") && next == nil { text.removeLast() }
        } else if next != nil {
            // Right under a sign-off line ("Thanks,"); after a blank line otherwise.
            let last = text.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            let signOff = last.hasSuffix(",") && last.count <= 30
            text += signOff ? "\n" : "\n\n"
        }
        guard let next else { return text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" }
        if !text.hasSuffix("\n") { text += "\n" }
        return text + next.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// The signature after `sig` in the list, then none, then the first again.
    public func following(_ sig: Signature?) -> Signature? {
        guard !signatures.isEmpty else { return nil }
        guard let sig, let i = signatures.firstIndex(where: { $0.id == sig.id }) else { return signatures.first }
        return i + 1 < signatures.count ? signatures[i + 1] : nil
    }

    /// A new draft's body: two empty lines to write in, then the signature.
    public static func draftBody(with signature: Signature?) -> String {
        guard let s = signature, !s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        return "\n\n" + s.text.trimmingCharacters(in: .newlines) + "\n"
    }
}

extension MailStore {
    public var signaturesPath: String { root + "/signatures.json" }

    public func loadSignatures() -> SignatureSettings {
        folder.readJSON(SignatureSettings.self, at: signaturesPath) ?? SignatureSettings()
    }

    public func saveSignatures(_ s: SignatureSettings) throws {
        var s = s
        if let d = s.defaultId, !s.signatures.contains(where: { $0.id == d }) { s.defaultId = s.signatures.first?.id }
        if s.defaultId == nil { s.defaultId = s.signatures.first?.id }
        try folder.writeJSON(s, to: signaturesPath)
    }
}
