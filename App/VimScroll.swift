import AppKit
import SwiftUI

/// `zz` `zt` `zb` (DESIGN.md §36): where the selected row goes in its list.
enum ScrollPlace: Equatable {
    case center, top, bottom

    var anchor: UnitPoint {
        switch self {
        case .center: return .center
        case .top: return .top
        case .bottom: return .bottom
        }
    }
}

struct ScrollCommand: Equatable {
    var place: ScrollPlace
    var tick: Int
}

/// Room under a list's last row so `zz` and `zt` can put any row, the last one too, in the middle or at the top.
/// The room shrinks as the person scrolls back up: only the part that has gone off the bottom of the window
/// is taken away, so nothing on screen jumps. `zb` adds none.
@MainActor
final class ScrollTail: ObservableObject {
    @Published private(set) var height: CGFloat = 0
    private weak var scrollView: NSScrollView?
    private var observer: NSObjectProtocol?
    /// While `z` scrolls, the room stays whole.
    private var hold = false

    func attach(_ sv: NSScrollView) {
        guard sv !== scrollView else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        scrollView = sv
        sv.contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: sv.contentView,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trim() }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// Takes away the room below the window's bottom edge.
    func trim() {
        guard !hold, height > 0, let sv = scrollView, let doc = sv.documentView else { return }
        let clip = sv.contentView.bounds
        // The room is the last `height` points of the document.
        let shown = doc.isFlipped ? clip.maxY - (doc.frame.height - height) : height - clip.minY
        let next = max(0, min(height, shown.rounded(.up)))
        if next < height - 0.5 {
            height = next
            Self.testLog("trimmed to \(Int(next))")
        }
    }

    /// Tests: scroll the list by `points` (negative: up), as a person would.
    func nudge(_ points: CGFloat) {
        guard let sv = scrollView else { return }
        var o = sv.contentView.bounds.origin
        o.y += (sv.documentView?.isFlipped ?? true) ? points : -points
        o.y = max(0, o.y)
        sv.contentView.setBoundsOrigin(o)
        sv.reflectScrolledClipView(sv.contentView)
    }

    /// Tests: -testScrollLog <file> appends what the room does.
    static func testLog(_ line: String) {
        guard let path = UserDefaults.standard.string(forKey: "testScrollLog"), path.hasPrefix("/") else { return }
        let text = line + "\n"
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    func run(_ place: ScrollPlace, to id: AnyHashable, proxy: ScrollViewProxy) {
        hold = true
        // The window's height; before the list's end has been drawn (lists build rows lazily) the scroll view
        // isn't known yet: the tallest screen is enough, and the extra is trimmed once the scroll settles.
        let window = scrollView?.contentView.bounds.height ?? NSScreen.screens.map(\.frame.height).max() ?? 1200
        if place != .bottom { height = max(height, window) }
        // Scroll once the room is laid out.
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(id, anchor: place.anchor) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self else { return }
                self.hold = false
                self.trim()
                Self.testLog("after \(place): room \(Int(self.height)) · window \(Int(self.scrollView?.contentView.bounds.height ?? 0))")
                // Tests: -testScrollUp <points> scrolls up by that much 2 s later.
                let up = UserDefaults.standard.double(forKey: "testScrollUp")
                if up > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        self.nudge(-up)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Self.testLog("after scrolling up \(Int(up)): room \(Int(self.height))") }
                    }
                }
            }
        }
    }
}

/// The last view in a list's stack: the room, and a probe that finds the scroll view.
struct ScrollTailSpacer: View {
    @ObservedObject var tail: ScrollTail

    var body: some View {
        Color.clear.frame(height: tail.height)
            .background(TailProbe(tail: tail))
    }

    private struct TailProbe: NSViewRepresentable {
        let tail: ScrollTail

        final class Probe: NSView {
            var found: ((NSScrollView) -> Void)?
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let sv = enclosingScrollView { found?(sv) }
            }
        }

        func makeNSView(context: Context) -> Probe {
            let p = Probe()
            p.found = { [weak tail] sv in tail?.attach(sv) }
            return p
        }

        func updateNSView(_ v: Probe, context: Context) {
            if let sv = v.enclosingScrollView { tail.attach(sv) }
        }
    }
}

extension View {
    /// Runs `zz` `zt` `zb` on this list: `selected` is the id of the row under the cursor.
    func vimScroll(_ tail: ScrollTail, proxy: ScrollViewProxy, command: ScrollCommand, selected: @escaping () -> AnyHashable?) -> some View {
        onChange(of: command) { _, c in
            if let id = selected() { tail.run(c.place, to: id, proxy: proxy) }
        }
    }
}
