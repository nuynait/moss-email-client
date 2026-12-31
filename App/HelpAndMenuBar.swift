import AppKit
import MossMailCore
import SwiftUI

/// The menu bar item: the app icon's folded envelope (DESIGN.md "Menu bar icon"), its four folds in one ink at three
/// strengths (flap full, pocket middle, sides faint). With nothing waiting it is a template image, so macOS tints it
/// like its own icons. A state colours only the flap and the count (yellow new responses, orange replies owed, red
/// with a dot while the data folder is missing or fetching has stalled); the rest keeps the menu bar's ink.
struct MenuBarLabel: View {
    /// The one on screen and, through `others`, every other account.
    @ObservedObject var hub: AccountHub

    var body: some View {
        if let m = hub.current { MenuBarCount(hub: hub, model: m, folder: hub.folder, mail: m.mail) }
    }
}

private struct MenuBarCount: View {
    @ObservedObject var hub: AccountHub
    @ObservedObject var model: AppModel
    @ObservedObject var folder: DataFolderMonitor
    @ObservedObject var mail: MailController

    var body: some View {
        let fresh = hub.models.reduce(0) { $0 + $1.tracking.newResponses.count }
        let owed = hub.models.reduce(0) { $0 + $1.tracking.repliesOwed.count }
        let stalled = hub.models.contains { $0.mail.isStalled }
        let alert: MenuBarLabel.Alert = fresh > 0 ? .newResponse(fresh) : (owed > 0 ? .replyOwed(owed) : .none)
        let (ready, shown) = MenuBarLabel.testState ?? (folder.state.isReady && !stalled, alert)
        Image(nsImage: MenuBarLabel.icon(ready: ready, alert: shown))
    }
}

extension MenuBarLabel {

    /// Tests: -menuBarTestAlert clear | new3 | owed12 | problem shows that state in the menu bar (see -menuBarDump).
    fileprivate static let testState: (Bool, Alert)? = {
        switch UserDefaults.standard.string(forKey: "menuBarTestAlert") {
        case "clear": (true, .none)
        case "new3": (true, .newResponse(3))
        case "owed12": (true, .replyOwed(12))
        case "problem": (false, .none)
        default: nil
        }
    }()

    /// Tests (-menuBarDump <folder>): writes the status item as the app draws it — as is, then on a light and a dark
    /// menu bar — and notes on its views and image.
    @MainActor static func dump(to dir: String) {
        var notes: [String] = []
        for w in NSApp.windows where String(describing: type(of: w)).contains("StatusBar") {
            guard let root = w.contentView else { continue }
            func walk(_ v: NSView, _ depth: Int) {
                var line = String(repeating: "  ", count: depth) + "\(type(of: v)) \(v.frame)"
                if let b = v as? NSButton, let img = b.image {
                    line += " image \(img.size) template=\(img.isTemplate) reps=\(img.representations.map { "\(type(of: $0))" })"
                }
                notes.append(line)
                v.subviews.forEach { walk($0, depth + 1) }
            }
            notes.append("\(type(of: w)) appearance \(w.effectiveAppearance.name.rawValue) frame \(w.frame) screen \(w.screen?.frame ?? .zero) scale \(w.backingScaleFactor)")
            walk(root, 1)
            func button(in v: NSView) -> NSButton? { (v as? NSButton) ?? v.subviews.lazy.compactMap { button(in: $0) }.first }
            guard let b = button(in: root) else { continue }
            for (name, look) in [("as-is", nil), ("light", NSAppearance(named: .vibrantLight)), ("dark", NSAppearance(named: .vibrantDark))] {
                w.appearance = look
                b.needsDisplay = true; b.displayIfNeeded()
                guard let rep = b.bitmapImageRepForCachingDisplay(in: b.bounds) else { continue }
                b.cacheDisplay(in: b.bounds, to: rep)
                notes.append("\(name): button appearance \(b.effectiveAppearance.name.rawValue)")
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/menubar-\(name).png"))
            }
            w.appearance = nil
        }
        try? notes.joined(separator: "\n").write(toFile: "\(dir)/menubar.txt", atomically: true, encoding: .utf8)
    }

    /// What the icon tells (DESIGN.md §26): a new response on a tracked thread (yellow) comes first, then replies
    /// owed (orange), each with its count in the corner.
    enum Alert: Equatable {
        case none
        case newResponse(Int)
        case replyOwed(Int)
    }

    /// A state's colour, a shade deeper on a light menu bar so yellow still reads there.
    private enum Tint {
        case yellow, orange, red
        func color(dark: Bool) -> CGColor {
            switch self {
            case .yellow: dark ? rgb(0xF5D547) : rgb(0xDDA200)
            case .orange: dark ? rgb(0xFF9548) : rgb(0xF0701A)
            case .red: dark ? rgb(0xFF5F57) : rgb(0xE0362C)
            }
        }
    }
    private static func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
    }

    /// The same look returns the same image: the label is asked again on every change in the app (each list move),
    /// and the status item isn't given a new picture each time.
    static func icon(ready: Bool, alert: Alert = .none) -> NSImage {
        let key = "\(ready)|\(alert)"
        if let cached = iconCache[key] { return cached }
        let image = drawIcon(ready: ready, alert: alert)
        if iconCache.count > 24 { iconCache.removeAll() }
        iconCache[key] = image
        return image
    }

    @MainActor private static var iconCache: [String: NSImage] = [:]

    // The envelope in an 18 pt image, with the app icon's fold geometry scaled down (design/icon/menubar.swift).
    private static let env = CGRect(x: 1.5, y: 3, width: 17, height: 12)

    private static func roundedPoly(_ pts: [CGPoint], _ r: CGFloat) -> CGPath {
        let p = CGMutablePath(), n = pts.count
        p.move(to: CGPoint(x: (pts[n - 1].x + pts[0].x) / 2, y: (pts[n - 1].y + pts[0].y) / 2))
        for i in 0..<n { p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: r) }
        p.closeSubpath()
        return p
    }

    private static func drawIcon(ready: Bool, alert: Alert) -> NSImage {
        var tint: Tint?
        var count = 0
        switch (ready, alert) {
        case (false, _): tint = .red
        case (true, .newResponse(let n)): tint = .yellow; count = n
        case (true, .replyOwed(let n)): tint = .orange; count = n
        case (true, .none): break
        }
        let label = count > 9 ? "9+" : "\(count)"
        let badgeWidth: CGFloat = count > 0 ? (label.count > 1 ? 13 : 10) : 0
        let width: CGFloat = count > 0 ? env.maxX + badgeWidth - 3.5 : (ready ? 20 : 22)
        let e = env, s = e.height / 456, o = 40 * s
        let c = CGPoint(x: e.midX, y: e.minY + 222 * s), apex = CGPoint(x: e.midX, y: e.minY + 250 * s)
        let tip = CGPoint(x: e.midX, y: e.minY + 166 * s)
        let envelope = CGPath(roundedRect: e, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        let left = roundedPoly([CGPoint(x: e.minX - o, y: e.minY - o), c, CGPoint(x: e.minX - o, y: e.maxY + o)], 30 * s)
        let right = roundedPoly([CGPoint(x: e.maxX + o, y: e.maxY + o), c, CGPoint(x: e.maxX + o, y: e.minY - o)], 30 * s)
        let pocket = roundedPoly([CGPoint(x: e.minX - o, y: e.minY - o), CGPoint(x: e.maxX + o, y: e.minY - o), apex], 34 * s)
        let flap = roundedPoly([CGPoint(x: e.minX - o, y: e.maxY + o), tip, CGPoint(x: e.maxX + o, y: e.maxY + o)], 40 * s)

        // Drawn when shown, so a state's ink matches the menu bar it is drawn on (light or dark).
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // A template is drawn black (macOS tints it); a state draws the menu bar's ink itself.
            let ink = tint == nil ? rgb(0x000000) : (dark ? rgb(0xFFFFFF, 0.92) : rgb(0x000000, 0.85))
            let mark = tint?.color(dark: dark) ?? ink
            // The cuts below clear pixels: inside a layer they clear only the icon.
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            func facet(_ p: CGPath, _ color: CGColor) {
                ctx.saveGState(); ctx.addPath(envelope); ctx.clip(); ctx.setBlendMode(.copy)
                ctx.addPath(p); ctx.setFillColor(color); ctx.fillPath(); ctx.restoreGState()
            }
            facet(left, ink.copy(alpha: ink.alpha * 0.40)!)
            facet(right, ink.copy(alpha: ink.alpha * 0.40)!)
            facet(pocket, ink.copy(alpha: ink.alpha * 0.68)!)
            facet(flap, tint == nil ? ink : mark)
            // The gaps between the folds; the pocket's edges stop at the flap, which lies over it.
            ctx.saveGState()
            ctx.addPath(envelope); ctx.clip()
            ctx.setBlendMode(.clear); ctx.setLineWidth(0.9); ctx.setLineJoin(.round)
            ctx.addPath(flap); ctx.strokePath()
            ctx.addRect(CGRect(x: -10, y: -10, width: 60, height: 40)); ctx.addPath(flap); ctx.clip(using: .evenOdd)
            ctx.addPath(pocket); ctx.strokePath()
            ctx.restoreGState()
            if !ready {
                // Alert dot cut into the top-right corner.
                let c = CGPoint(x: e.maxX - 0.2, y: e.maxY - 0.2), r: CGFloat = 3.2
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: CGRect(x: c.x - r - 1.4, y: c.y - r - 1.4, width: (r + 1.4) * 2, height: (r + 1.4) * 2))
                ctx.setBlendMode(.normal)
                ctx.setFillColor(mark)
                ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            } else if count > 0 {
                // The count in a pill over the top-right corner, cut out of the envelope so it reads at 18 pt.
                let pill = CGRect(x: width - badgeWidth, y: 18 - 10.5, width: badgeWidth, height: 10)
                ctx.setBlendMode(.clear)
                ctx.addPath(CGPath(roundedRect: pill.insetBy(dx: -1.3, dy: -1.3), cornerWidth: 6.3, cornerHeight: 6.3, transform: nil))
                ctx.fillPath()
                ctx.setBlendMode(.normal)
                ctx.setFillColor(mark)
                ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 5, cornerHeight: 5, transform: nil))
                ctx.fillPath()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .heavy),
                    .foregroundColor: NSColor.black,
                ]
                let text = NSAttributedString(string: label, attributes: attrs)
                let size = text.size()
                text.draw(at: CGPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2 + 0.3))
            }
            ctx.endTransparencyLayer()
            return true
        }
        image.isTemplate = tint == nil
        switch (ready, alert) {
        case (false, _): image.accessibilityDescription = "MOSS Mail · needs attention"
        case (true, .newResponse(let n)): image.accessibilityDescription = "MOSS Mail · \(n) new response\(n == 1 ? "" : "s") on tracked threads"
        case (true, .replyOwed(let n)): image.accessibilityDescription = "MOSS Mail · \(n) thread\(n == 1 ? "" : "s") need\(n == 1 ? "s" : "") a reply"
        case (true, .none): image.accessibilityDescription = "MOSS Mail"
        }
        return image
    }
}

/// "inbox N · moss N" in the menu: the same numbers as the 1:inbox and 2:tracked tabs.
private struct TopicCounts: View {
    @EnvironmentObject private var mail: MailController
    @ObservedObject var tracking: TrackingCenter

    var body: some View {
        Text("inbox \(mail.inboxTopics)").foregroundStyle(Theme.text)
        Text("· moss \(tracking.openCount)").foregroundStyle(Theme.text)
    }
}

struct MenuBarView: View {
    @ObservedObject var hub: AccountHub

    var body: some View {
        if let m = hub.current { MenuBarPanel().accountEnvironment(m, hub) }
    }
}

private struct MenuBarPanel: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController

    var body: some View {
        MailLookSwitch(look: model.look) { MailMenuBarView() } terminal: { terminalBody }
    }

    private var terminalBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("› MOSS MAIL").font(Theme.mono(13, .semibold)).tracking(1).foregroundStyle(Theme.amber)
                Spacer()
                Text(mail.account?.email ?? "not signed in").font(Theme.mono(12)).foregroundStyle(Theme.dimmer)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 6) {
                Text("data").foregroundStyle(Theme.dimmer)
                Text(AppModel.tildePath(folder.path)).foregroundStyle(Theme.text)
                Text(folder.state.isReady ? "ok" : "missing")
                    .foregroundStyle(folder.state.isReady ? Theme.green : Theme.red)
            }
            .font(Theme.mono(12)).padding(.horizontal, 14).padding(.vertical, 9)
            if mail.accountState == .ready {
                Rectangle().fill(Theme.border).frame(height: 1)
                HStack(spacing: 6) {
                    // Topics, as the 1:inbox and 2:tracked tabs count them (linked threads once).
                    TopicCounts(tracking: model.tracking)
                    Spacer()
                    FetchStatus()
                }
                .font(Theme.mono(12)).padding(.horizontal, 14).padding(.vertical, 9)
                if hub.several {
                    ForEach(hub.models.filter { $0.attention > 0 }, id: \.accountId) { m in
                        Rectangle().fill(Theme.border).frame(height: 1)
                        Text((m.mail.account?.title ?? "").uppercased()).font(Theme.mono(11.5, .semibold))
                            .foregroundStyle(hub.color(of: m).terminal).padding(.horizontal, 14).padding(.top, 9)
                        TrackedUrgent(tracking: m.tracking) { id in hub.openMainWindow?(); hub.show(m) { m.openThread(id) } }
                    }
                } else {
                    TrackedCounts(tracking: model.tracking) { id in model.showMainWindow(); model.openThread(id) }
                }
            }
            Rectangle().fill(Theme.border).frame(height: 1)
            VStack(spacing: 0) {
                item("Open MOSS Mail", "⌥⌘M") { model.showMainWindow() }
                item("Settings…", "⌘,") { model.openSettings() }
                UpdateMenuItem { title in item(title, "") { model.updateFromMenu() } }
                item("Quit MOSS Mail", "⌘Q") { NSApp.terminate(nil) }
            }
            .padding(.vertical, 4)
        }
        .frame(width: 400)
        .background(Theme.background)
    }

    private func item(_ title: String, _ key: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(Theme.bright)
                Spacer()
                Text(key).foregroundStyle(Theme.dimmer)
            }
            .font(Theme.mono(13))
            .padding(.horizontal, 14).frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The menu bar popover's tracked-thread block (DESIGN.md §26): every status with its count, then the threads that
/// need the person (new responses, then threads that need a reply); a click opens one.
struct TrackedCounts: View {
    @ObservedObject var tracking: TrackingCenter
    let open: (String) -> Void

    /// Tracked: the threads with the tracking label. Finished: Done and Cancelled, which carry their own labels
    /// instead, so they are counted on a line of their own.
    private let tracked: [TrackStatus] = [.newResponse, .replyOwed, .followUp, .waiting]
    private let finished: [TrackStatus] = [.done, .cancelled]

    /// A heading with the sum of its statuses (so the number is what the lines below add up to), then each status.
    private func section(_ title: String, _ statuses: [TrackStatus]) -> some View {
        VStack(alignment: .leading, spacing: 5) { sectionLines(title, statuses) }
    }

    @ViewBuilder private func sectionLines(_ title: String, _ statuses: [TrackStatus]) -> some View {
        Text("\(title) · \(statuses.map(tracking.count).reduce(0, +))").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.faint)
        ForEach(statuses, id: \.self) { s in
            let n = tracking.count(s)
            HStack(spacing: 8) {
                Text("\(n)").font(Theme.mono(12.5, .semibold))
                    .foregroundStyle(n > 0 ? StatusStyle.colors(s).fg : Theme.faint)
                    .frame(width: 26, alignment: .trailing)
                Text(s.title).foregroundStyle(n > 0 ? Theme.text : Theme.faint)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Theme.border).frame(height: 1)
            VStack(alignment: .leading, spacing: 5) {
                section("TRACKED", tracked)
                section("FINISHED", finished).padding(.top, 6)
            }
            .font(Theme.mono(12)).padding(.horizontal, 14).padding(.vertical, 9)
            if !tracking.newResponses.isEmpty || !tracking.repliesOwed.isEmpty {
                Rectangle().fill(Theme.border).frame(height: 1)
                TrackedUrgent(tracking: tracking, open: open)
            }
        }
    }
}

/// The threads that need the person: new responses, then replies owed.
struct TrackedUrgent: View {
    @ObservedObject var tracking: TrackingCenter
    let open: (String) -> Void

    var body: some View {
        let urgent = tracking.newResponses.map { ($0, TrackStatus.newResponse) } + tracking.repliesOwed.map { ($0, TrackStatus.replyOwed) }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(urgent.prefix(8), id: \.0.id) { row, s in
                        HStack(spacing: 8) {
                            Circle().fill(StatusStyle.colors(s).fg).frame(width: 6, height: 6)
                            Text(tracking.state(row.id)?.responseFrom ?? row.lastFrom)
                                .foregroundStyle(Theme.bright).lineLimit(1).frame(width: 110, alignment: .leading)
                            Text(row.subject.isEmpty ? "(no subject)" : row.subject).foregroundStyle(Theme.text).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { open(row.id) }
                    }
                }
                .font(Theme.mono(12)).padding(.horizontal, 14).padding(.vertical, 9)
    }
}
