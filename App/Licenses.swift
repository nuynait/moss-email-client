import Foundation

// Help → Licenses (DESIGN.md §43.10): what MOSS Mail is made with, and each license text as its project wrote it. The
// texts are in Contents/Resources/Licenses (scripts/embed-tools.sh).

extension GuideDoc {
    private static let projects: [(title: String, what: String, link: String, file: String)] = [
        ("Neovim", "The editor behind ⌘E, when Vim editing is on. Apache License 2.0, and the Vim license for parts from Vim.", "https://neovim.io", "neovim"),
        ("In Neovim", "Libraries inside Neovim's official build.", "https://github.com/neovim/neovim", "neovim-libraries"),
        ("tmux", "Keeps agents running while you look at something else. ISC license.", "https://github.com/tmux/tmux", "tmux"),
        ("libevent", "Used by tmux. BSD license.", "https://libevent.org", "libevent"),
        ("utf8proc", "Used by tmux and Neovim. MIT license.", "https://github.com/JuliaStrings/utf8proc", "utf8proc"),
        ("jemalloc", "Used by tmux. BSD license.", "https://jemalloc.net", "jemalloc"),
        ("Sparkle", "Finds and installs updates. MIT license, with others for the parts it contains.", "https://sparkle-project.org", "sparkle"),
        ("SwiftTerm", "Draws the agents' terminal and the editor. MIT license.", "https://github.com/migueldeicaza/SwiftTerm", "swiftterm"),
        ("agent-browser", "How an agent works in Chrome during the setup. Apache License 2.0.", "https://github.com/vercel-labs/agent-browser", "agent-browser"),
        ("In agent-browser", "Libraries inside agent-browser's official build.", "https://github.com/vercel-labs/agent-browser", "agent-browser-libraries"),
        ("IBM Plex", "The typeface of the Terminal look. SIL Open Font License 1.1.", "https://github.com/IBM/plex", "ibm-plex"),
    ]

    /// Read when the window opens: nothing of it stays in memory after.
    static func licenses() -> GuideDoc {
        var doc = GuideDoc()
        var count = 0
        func block(_ kind: Block.Kind) -> Block { count += 1; return Block(id: count, kind: kind) }
        for p in projects {
            guard let url = Bundle.main.resourceURL?.appendingPathComponent("Licenses/\(p.file).txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var c = Chapter(id: p.file, title: p.title)
            let intro = (try? AttributedString(markdown: "\(p.what)\n[\(p.link.replacingOccurrences(of: "https://", with: ""))](\(p.link))",
                                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(p.what)
            c.blocks.append(block(.text(intro)))
            // By paragraph, so a long text is laid out as it comes on screen.
            for part in text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n\n") {
                let t = part.trimmingCharacters(in: .newlines)
                if t.hasPrefix("==== ") {
                    let name = t.trimmingCharacters(in: CharacterSet(charactersIn: "= "))
                    c.blocks.append(block(.heading(id: Self.slug(name), name)))
                } else if !t.isEmpty { c.blocks.append(block(.plain(t))) }
            }
            doc.chapters.append(c)
        }
        return doc
    }
}
