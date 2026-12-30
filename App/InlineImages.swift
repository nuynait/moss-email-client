import AppKit
import ImageIO
import UniformTypeIdentifiers
import MossMailCore
import SwiftUI

/// Inline images in the text view (`m`, DESIGN.md §28): the body text with each image drawn where it stood in the
/// HTML. Images that travel with the email (`cid:` parts, `data:` URLs) load at once; remote images only after `i`,
/// since fetching them tells the sender the email was opened.
struct InlineBody: View {
    let text: String
    let images: [MessageParser.InlineImage]
    let message: StoredMessage
    let threadId: String
    let allowRemote: Bool

    enum Segment {
        case text(String)
        /// Images next to each other on one line (icons in a signature): drawn in a row.
        case images([Int])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.segments(text, images: images).enumerated()), id: \.offset) { _, seg in
                switch seg {
                case .text(let t):
                    Text(LinkedBody.attributed(t, html: message.htmlBody))
                        .font(Theme.mono(14)).foregroundStyle(Theme.text).lineSpacing(5)
                        .textSelection(.enabled)
                case .images(let ids):
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(ids, id: \.self) { i in
                            InlineImageView(image: images[i], message: message, threadId: threadId, allowRemote: allowRemote)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 900, alignment: .leading)
    }

    /// Splits the text at image slots. Images with only spaces between them form one row; text around them is
    /// trimmed of the blank lines that held them.
    static func segments(_ text: String, images: [MessageParser.InlineImage]) -> [Segment] {
        let count = images.count
        // Icons (≤ 48 px by the tag) stay in one row even when the HTML put each on its own line.
        func small(_ i: Int) -> Bool {
            guard i < count else { return false }
            let side = max(images[i].width ?? 999, images[i].height ?? 999)
            return side <= 48
        }
        let slot = MessageParser.imageSlot
        var out: [Segment] = []
        var pendingText = ""
        var row: [Int] = []
        func flushText() {
            let t = pendingText.trimmingCharacters(in: .newlines)
            if !t.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.text(QuoteSplitter.squeeze(t.components(separatedBy: "\n")[...]))) }
            pendingText = ""
        }
        func flushRow() {
            if !row.isEmpty { out.append(.images(row)) }
            row = []
        }
        let parts = text.components(separatedBy: slot)
        // parts alternate: text, index, text, index, …
        for (k, part) in parts.enumerated() {
            let nextImage = k + 1 < parts.count ? Int(parts[k + 1]) : nil
            if k % 2 == 0, let last = row.last, let next = nextImage, small(last), small(next),
               part.allSatisfy({ $0.isWhitespace }) {
                continue // icons on their own lines: same row
            }
            if k % 2 == 1, let i = Int(part), i < count {
                if row.isEmpty { flushText() }
                row.append(i)
            } else if k % 2 == 1 {
                pendingText += part
            } else if !row.isEmpty && part.allSatisfy({ $0 == " " || $0 == "\t" }) {
                continue // only spaces between two images: same row
            } else {
                flushRow()
                pendingText += part
            }
        }
        flushRow()
        flushText()
        return out
    }
}

/// Keep the source bytes with the displayed image so saving preserves its format and never repeats a remote request.
final class LoadedInlineImage {
    let picture: NSImage
    let data: Data
    let filename: String

    init?(data: Data, suggestedName: String) {
        guard let picture = NSImage(data: data) else { return nil }
        self.picture = picture
        self.data = data
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let type = source.flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) }
        let leaf = (suggestedName as NSString).lastPathComponent
        let base = (leaf as NSString).deletingPathExtension
            .components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: ":/\\"))).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let ext = (leaf as NSString).pathExtension.lowercased()
        let suffix = !ext.isEmpty && type?.tags[.filenameExtension]?.contains(ext) == true ? ext : type?.preferredFilenameExtension
        self.filename = String((base.isEmpty ? "image" : base).prefix(60)) + "." + (suffix ?? "img")
    }
}

@MainActor
enum InlineImageCache {
    private static let images: NSCache<NSString, LoadedInlineImage> = {
        let cache = NSCache<NSString, LoadedInlineImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static subscript(key: String) -> LoadedInlineImage? {
        get { images.object(forKey: key as NSString) }
        set {
            if let asset = newValue { images.setObject(asset, forKey: key as NSString, cost: asset.data.count) }
        }
    }

    static func key(_ image: MessageParser.InlineImage, message: StoredMessage) -> String {
        // Two replies in a thread can both call different pictures "cid:image001".
        let owner = image.src.lowercased().hasPrefix("cid:") ? message.id : message.threadId
        return owner + "|" + image.src
    }
}

struct InlineImageView: View {
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var model: AppModel
    let image: MessageParser.InlineImage
    let message: StoredMessage
    let threadId: String
    let allowRemote: Bool
    @State private var failed = false
    @State private var loaded: (key: String, asset: LoadedInlineImage)?

    private var key: String { InlineImageCache.key(image, message: message) }
    private var isRemote: Bool { image.src.lowercased().hasPrefix("http") }

    var body: some View {
        Group {
            if let asset = loaded?.key == key ? loaded?.asset : InlineImageCache[key] {
                let size = Self.displaySize(asset.picture, for: image)
                Button {
                    model.imagePreview = InlineImagePreview(asset)
                } label: {
                    Image(nsImage: asset.picture)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size.width, height: size.height)
                        .padding(size.width <= 48 ? 3 : 6)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0xF4F1EA)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Preview " + image.name)
                .help("Click to enlarge " + image.name)
            } else {
                placeholder
            }
        }
        .task(id: "\(key)|\(allowRemote)") { await load() }
    }

    private var placeholder: some View {
        HStack(spacing: 6) {
            if isRemote && !allowRemote {
                Text("▢ \(image.name)").foregroundStyle(Theme.dim)
                Text("remote · i loads").foregroundStyle(Theme.faint)
            } else if failed {
                Text("▢ \(image.name)").foregroundStyle(Theme.dim)
                Text("could not load").foregroundStyle(Theme.redSoft)
            } else {
                Spinner()
                Text(image.name).foregroundStyle(Theme.dimmer)
            }
        }
        .font(Theme.mono(12)).lineLimit(1)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.separator, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
    }

    /// The tag's own size (attribute or inline CSS) when it gives one, else the image's own size, halved for a
    /// `@2x` file (a third for `@3x`) and no wider than 600; never wider than the text column.
    static func displaySize(_ img: NSImage, for image: MessageParser.InlineImage) -> CGSize {
        var natural = img.size.width > 0 ? img.size : CGSize(width: 120, height: 40)
        let src = image.src.lowercased()
        let scale: CGFloat = src.contains("@3x") ? 3 : src.contains("@2x") ? 2 : 1
        if scale > 1, let rep = img.representations.first, rep.pixelsWide > 0 {
            // From the pixel count, so a file that already says 144 dpi isn't halved twice.
            natural = CGSize(width: CGFloat(rep.pixelsWide) / scale, height: CGFloat(rep.pixelsHigh) / scale)
        }
        var w = CGFloat(image.width ?? 0), h = CGFloat(image.height ?? 0)
        var maxW: CGFloat = 900
        if w <= 0 && h <= 0 { w = natural.width; h = natural.height; maxW = 600 }
        else if w <= 0 { w = h * natural.width / max(1, natural.height) }
        else if h <= 0 { h = w * natural.height / max(1, natural.width) }
        if w > maxW { h = h * maxW / w; w = maxW }
        return CGSize(width: max(1, w), height: max(1, h))
    }

    private func load() async {
        failed = false
        if isRemote && !allowRemote { return }
        let requestedKey = key
        let asset = await Self.fetch(image, message: message, threadId: threadId, allowRemote: allowRemote, mail: mail)
        guard !Task.isCancelled else { return }
        if let asset {
            loaded = (requestedKey, asset)
        } else {
            failed = true
        }
    }

    /// An image's picture: from the cache, the message's own parts (`cid:`), a `data:` URL, or (with
    /// `allowRemote`) the internet without cookies. Cached by message and source.
    static func fetch(_ image: MessageParser.InlineImage, message: StoredMessage, threadId: String, allowRemote: Bool,
                      mail: MailController) async -> LoadedInlineImage? {
        let key = InlineImageCache.key(image, message: message)
        if let cached = InlineImageCache[key] { return cached }
        let src = image.src
        let lower = src.lowercased()
        var result: LoadedInlineImage?
        if lower.hasPrefix("cid:") {
            let id = String(src.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            let part = message.attachments.first { ($0.contentId ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) == id }
                ?? message.attachments.first { $0.filename == id }
            if let part, let path = try? await mail.attachmentFile(thread: threadId, message: message, attachment: part),
               let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) {
                result = LoadedInlineImage(data: data, suggestedName: part.filename)
            }
        } else if lower.hasPrefix("data:"), let comma = src.firstIndex(of: ",") {
            let meta = src[..<comma]
            let payload = String(src[src.index(after: comma)...])
            if meta.contains(";base64") {
                result = Data(base64Encoded: payload, options: .ignoreUnknownCharacters).flatMap {
                    LoadedInlineImage(data: $0, suggestedName: image.name)
                }
            }
        } else if lower.hasPrefix("http"), allowRemote, let url = URL(string: src) {
            // No cookies, no cache shared with anything else.
            let session = URLSession(configuration: .ephemeral)
            if let (data, response) = try? await session.data(from: url),
               (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 {
                result = LoadedInlineImage(data: data, suggestedName: response.suggestedFilename ?? image.name)
            }
        }
        if let result { InlineImageCache[key] = result }
        return result
    }
}

@MainActor
final class InlineImagePreview: ObservableObject {
    let asset: LoadedInlineImage
    weak var canvas: ImagePreviewCanvas?
    @Published private(set) var saving = false
    @Published private(set) var status: String?

    init(_ asset: LoadedInlineImage) { self.asset = asset }

    func save() {
        guard !saving else { return }
        saving = true
        let filename = asset.filename
        let data = asset.data
        Task {
            do {
                let destination = try await Task.detached(priority: .userInitiated) {
                    let destination = URL(fileURLWithPath: ThreadViewModel.uniqueDownloadPath(filename))
                    try data.write(to: destination, options: .withoutOverwriting)
                    return destination
                }.value
                status = "Saved to Downloads as " + destination.lastPathComponent
            } catch {
                status = "Couldn’t save: " + error.localizedDescription
                AppLog.error("attachment", "image not saved: \(error)")
            }
            saving = false
        }
    }
}

struct InlineImagePreviewOverlay: View {
    @ObservedObject var preview: InlineImagePreview
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.82).onTapGesture(perform: dismiss)
            VStack(spacing: 0) {
                ImagePreviewSurface(preview: preview, dismiss: dismiss)
                    .id(ObjectIdentifier(preview))
                    .padding(16)
                Divider()
                HStack(spacing: 20) {
                    Text(preview.status ?? preview.asset.filename)
                        .font(Theme.mono(13)).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button(action: preview.save) { KeyHint("S", label: preview.saving ? "Saving…" : "Save to Downloads") }
                        .accessibilityLabel("Save to Downloads")
                        .disabled(preview.saving)
                    Button(action: dismiss) { KeyHint("esc", label: "Close") }
                        .accessibilityLabel("Close preview")
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 18).padding(.vertical, 12)
            }
            .frame(maxWidth: 1200, maxHeight: 900)
            .background(Theme.panel)
            .overlay(Rectangle().strokeBorder(Theme.separator).allowsHitTesting(false))
            .padding(36)
        }
    }
}
