import AppKit
import WebKit

/// The HTML view's web views (DESIGN.md §6.3). WebKit renders in its own processes, which take a moment to start:
/// one web view is started when a thread opens, so `h` only hands it the message. While the main window is open
/// that one view is kept (back in reserve when a message closes); closing the window lets it and its processes go.
@MainActor
enum HTMLWeb {
    /// The web view: hands scroll events to the thread (the view is as tall as its content), re-measures when its
    /// width changes, and ignores clicks while it waits in reserve.
    final class View: WKWebView {
        var onResize: (() -> Void)?, onTaller: (() -> Void)?
        var inReserve = false
        override func scrollWheel(with event: NSEvent) {
            if let outer = enclosingScrollView { outer.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
        }
        override func setFrameSize(_ newSize: NSSize) {
            let widthChanged = abs(newSize.width - frame.width) > 1, taller = newSize.height > frame.height + 1
            super.setFrameSize(newSize)
            if widthChanged { onResize?() }
            if taller { onTaller?() }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { inReserve ? nil : super.hitTest(point) }
    }

    /// One private store for every HTML view: nothing on disk, one network process.
    private static let store = WKWebsiteDataStore.nonPersistent()
    private static var blockRemote: WKContentRuleList?
    private static var rulesFailed = false
    private static var waiting: [() -> Void] = []
    private static var compiling = false
    private static var reserve: View?
    private static weak var window: NSWindow?

    /// The message's HTML with the app's frame: white page, images no wider than the view, long words and
    /// addresses wrap instead of widening the page.
    static func page(_ html: String) -> String {
        "<meta charset=utf-8><style>html{overflow:hidden}body{background:#fff;margin:16px;font:14px -apple-system,Helvetica,sans-serif;overflow-wrap:anywhere}img{max-width:100%;height:auto}\(WebFind.style)</style>" + html
    }

    /// A thread opened: start a web view now, in the window (a view off screen doesn't start everything it needs
    /// to draw), 2 points in a corner, invisible, not clickable.
    static func prepare(in window: NSWindow?) {
        guard let window, let content = window.contentView else { return }
        self.window = window
        guard reserve == nil else { return }
        let view = make()
        park(view, in: content)
        reserve = view
        whenRulesReady { blockRemote(view, true); view.loadHTMLString(page(""), baseURL: nil) }
    }

    /// The window closed: the reserve view goes, and with it WebKit's processes.
    static func release() {
        reserve?.removeFromSuperview()
        reserve = nil
        window = nil
    }

    /// The view for a message: the reserve one if there is one, else a new one.
    static func take() -> View {
        if let view = reserve {
            reserve = nil
            view.inReserve = false
            view.alphaValue = 1
            return view
        }
        return make()
    }

    /// A message closed: its view goes back in reserve (blank, remote content blocked) if there is none.
    static func giveBack(_ view: View) {
        view.navigationDelegate = nil
        view.onResize = nil
        view.onTaller = nil
        DispatchQueue.main.async {
            guard reserve == nil, let content = window?.contentView else { view.removeFromSuperview(); return }
            park(view, in: content)
            reserve = view
            blockRemote(view, true)
            view.loadHTMLString(page(""), baseURL: nil)
        }
    }

    /// Remote content (http, https, ftp) blocked or allowed for this view.
    static func blockRemote(_ view: WKWebView, _ block: Bool) {
        let rules = view.configuration.userContentController
        rules.removeAllContentRuleLists()
        if block, let list = blockRemote { rules.add(list) }
    }

    /// Runs `then` once the block list is compiled (once per launch; a few ms). `canBlock` says whether it
    /// compiled: without it, HTML with remote content blocked isn't shown.
    static func whenRulesReady(_ then: @escaping () -> Void) {
        if blockRemote != nil || rulesFailed { then(); return }
        waiting.append(then)
        guard !compiling else { return }
        compiling = true
        // One trigger per scheme: WebKit's rule patterns have no `|`.
        let json = #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "mossmail-block-remote-v2",
                                                                encodedContentRuleList: json) { list, _ in
            DispatchQueue.main.async {
                blockRemote = list
                rulesFailed = list == nil
                compiling = false
                let run = waiting
                waiting = []
                run.forEach { $0() }
            }
        }
    }

    static var canBlock: Bool { blockRemote != nil }

    private static func make() -> View {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = store
        return View(frame: NSRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
    }

    private static func park(_ view: View, in content: NSView) {
        view.inReserve = true
        view.alphaValue = 0.01
        view.frame = NSRect(x: 0, y: 0, width: 2, height: 2)
        content.addSubview(view, positioned: .below, relativeTo: nil)
    }
}
