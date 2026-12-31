import AppKit
import Combine
import MossMailCore
import SwiftUI

// Settings in the Mail look (DESIGN.md §41): a Mac settings window with an icon toolbar, one pane at a time, the
// window sized to the pane. Every control calls the same model and controller functions as the Terminal look's
// Settings; only the look differs. The main window's keys stay on the lists (the window is not a `screen`).

extension AppModel.SettingsTab {
    /// The toolbar's order in the Mail look.
    static let mailOrder: [Self] = [.general, .accounts, .sessions, .integrations, .editor, .diagnostics]

    var mailTitle: String {
        switch self {
        case .general: return "General"
        case .accounts, .account, .notifications, .signatures, .mailFilters, .agentAccess: return "Accounts"
        case .sessions: return "Agents"
        case .integrations: return "Integrations"
        case .editor: return "Editor"
        case .diagnostics: return "Diagnostics"
        }
    }

    var mailIcon: String {
        switch self {
        case .general: return "gearshape"
        case .accounts, .account, .notifications, .signatures, .mailFilters, .agentAccess: return "person.crop.circle"
        case .sessions: return "terminal"
        case .integrations: return "puzzlepiece.extension"
        case .editor: return "doc.text"
        case .diagnostics: return "stethoscope"
        }
    }

    /// The pane's name in test arguments (`-mlSettingsShot accounts=…`).
    var shotName: String {
        switch self {
        case .general: return "general"
        case .accounts: return "accounts"
        case .account: return "account"
        case .agentAccess: return "access"
        case .mailFilters: return "filters"
        case .sessions: return "agents"
        case .notifications: return "notifications"
        case .integrations: return "integrations"
        case .signatures: return "signatures"
        case .editor: return "editor"
        case .diagnostics: return "diagnostics"
        }
    }

    static func named(_ name: String) -> Self? {
        let n = name.lowercased()
        return allCases.first { $0.shotName == n || $0.mailTitle.lowercased() == n || $0.title.lowercased() == n }
    }
}

enum MailSettingsWindow {
    @MainActor private static var controller: MailSettingsController?

    /// Opens the Settings window, or brings it to the front; always true in the Mail look.
    @MainActor static func open(model: AppModel) -> Bool {
        if controller == nil {
            controller = MailSettingsController(model: model) { controller = nil }
        }
        controller?.show()
        return true
    }

    @MainActor static var isOpen: Bool { controller != nil }
    /// The account the window is about.
    @MainActor static var shown: AppModel? { controller?.model }

    /// Another account came on screen: the open window is about that one now, on the same pane.
    @MainActor static func follow(_ model: AppModel) {
        controller?.follow(model)
    }

    @MainActor static func close() { controller?.window.performClose(nil) }

    /// Tests: draws the window into a PNG, like the main window's `-shot`.
    @MainActor static func writeShot(to file: String) { controller?.writeShot(to: file) }
}

/// Esc and ⌘W close the window (esc first ends typing in a field); ⌘[ and ⌘] step through the panes.
final class MailSettingsNSWindow: NSWindow {
    var step: ((Int) -> Void)?
    /// A bare key (with ⇧ at most) while no field takes typing: the pane's own keys. True when it used the key.
    var key: ((String, _ isReturn: Bool) -> Bool)?
    /// Esc for a dialog over the pane; true when one took it.
    var escape: (() -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if escape?() == true { return }
            if let text = firstResponder as? NSTextView, text.isEditable { makeFirstResponder(nil) } else { performClose(nil) }
            return
        }
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           (firstResponder as? NSTextView)?.isEditable != true, let chars = event.characters,
           key?(chars, event.keyCode == 36 || event.keyCode == 76) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil); return true
            case "[": step?(-1); return true
            case "]": step?(1); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Owns the Settings window while it is open; closing it releases everything (the next ⌘, builds it again).
@MainActor
final class MailSettingsController: NSObject, NSWindowDelegate {
    static func width(_ tab: AppModel.SettingsTab) -> CGFloat { tab.pane == .accounts ? 980 : 800 }
    private var width: CGFloat { Self.width(model.settingsTab) }
    /// The icon toolbar under the title.
    static let toolbarHeight: CGFloat = 62

    let window: MailSettingsNSWindow
    private(set) var model: AppModel
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let onClosed: () -> Void
    private var bag = Set<AnyCancellable>()
    /// The window has its first pane's height (set before it shows, without animation).
    private var fitted = false
    private var pendingHeight: CGFloat = 0
    private var fitScheduled = false

    init(model: AppModel, onClosed: @escaping () -> Void) {
        self.model = model
        self.onClosed = onClosed
        window = MailSettingsNSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width(model.settingsTab), height: 560),
                                      styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("mailSettings")
        window.titlebarAppearsTransparent = true
        // The title is drawn centred over the toolbar by the view (AppKit puts it at the left here).
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenNone]
        window.backgroundColor = .dynamic(0xF9F9F9, 0x161616)
        window.delegate = self
        window.step = { [weak self] delta in self?.step(delta) }
        window.key = { [weak self] chars, isReturn in self?.model.settingsWindowKey(chars, isReturn: isReturn) ?? false }
        window.escape = { [weak self] in
            guard let model = self?.model else { return false }
            if model.hub.removedAsk != nil { model.hub.handleRemovedAsk(isEscape: true, isReturn: false); return true }
            guard model.signOutAsk != nil else { return false }
            model.handleSignOut(chars: "", isEscape: true, isReturn: false)
            return true
        }
        host.sizingOptions = []
        window.contentView = host

        if model.mail.previewOnly {
            // A preview draws off to the side, invisible and click-through, like the preview main window.
            window.setFrame(NSRect(x: 0, y: 0, width: width, height: 560), display: false)
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        } else {
            place()
        }
        apply(model.look.appearance)
        bind()
    }

    /// Another account's settings in the same window, on the same pane.
    func follow(_ next: AppModel) {
        guard next !== model else { return }
        window.makeFirstResponder(nil)
        SignatureAutosave.shared.flush()
        next.settingsTab = model.settingsTab
        model = next
        bind()
    }

    private func bind() {
        bag.removeAll()
        let model = model
        host.rootView = AnyView(MailSettingsRoot(fit: { [weak self] height in self?.fit(contentHeight: height) })
            .environmentObject(model.mail.selection).accountEnvironment(model, model.hub).id(ObjectIdentifier(model)))
        window.title = model.settingsTab.mailTitle
        model.look.$appearance.dropFirst().sink { [weak self] a in self?.apply(a) }.store(in: &bag)
        // The Terminal look has its Settings inside the main window.
        model.look.$look.sink { [weak self] look in
            if look == .terminal { DispatchQueue.main.async { self?.window.performClose(nil) } }
        }.store(in: &bag)
        model.$settingsTab.removeDuplicates().sink { [weak self] tab in
            self?.window.title = tab.mailTitle
            // What the Terminal look's tab switch loads (AppModel.stepSettingsTab).
            if tab == .mailFilters { model.mail.filters.keysUsed = false; model.mail.filters.refresh() }
            if tab == .signatures { model.loadSignatures() }
            self?.releaseFieldFocus()
        }.store(in: &bag)
    }

    func show() {
        // Lay the pane out first so the window opens at its height.
        if !fitted { window.contentView?.layoutSubtreeIfNeeded() }
        if model.mail.previewOnly {
            window.orderBack(nil)
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        releaseFieldFocus()
    }

    /// AppKit puts the cursor in the first text field when the window opens; a setting changes only on a click.
    private func releaseFieldFocus() {
        DispatchQueue.main.async { [weak window] in
            guard let window, window.firstResponder is NSTextView else { return }
            window.makeFirstResponder(nil)
        }
    }

    /// Centred over the main window, a little below its title bar; then where the person last left it.
    private func place() {
        let main = NSApp.windows.first { $0.identifier?.rawValue == "main" && $0.isVisible }
        let area = (main?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var frame = window.frame
        if let main {
            frame.origin.x = main.frame.midX - frame.width / 2
            frame.origin.y = main.frame.maxY - 90 - frame.height
        } else {
            frame.origin.x = area.midX - frame.width / 2
            frame.origin.y = area.maxY - 120 - frame.height
        }
        window.setFrame(frame, display: false)
        if window.setFrameUsingName("MossMailSettings") {
            var f = window.frame
            f.size.width = width
            window.setFrame(f, display: false)
        }
        window.setFrameAutosaveName("MossMailSettings")
    }

    private func apply(_ appearance: AppAppearance) {
        window.appearance = appearance.nsAppearance
    }

    private func step(_ delta: Int) {
        let all = AppModel.SettingsTab.mailOrder
        guard let i = all.firstIndex(of: model.settingsTab.pane) else { return }
        let next = all[(i + delta + all.count) % all.count]
        withAnimation(MS.quick) { model.settingsTab = next }
    }

    /// The window takes the pane's height (top edge fixed), up to the screen's; taller panes scroll. Heights that
    /// arrive while SwiftUI lays out are applied right after, once per pass.
    private func fit(contentHeight: CGFloat) {
        pendingHeight = contentHeight
        if !fitted { applyFit(); return }
        guard !fitScheduled else { return }
        fitScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.fitScheduled = false
            self?.applyFit()
        }
    }

    private func applyFit() {
        let contentHeight = pendingHeight
        let titlebar = window.frame.height - window.contentLayoutRect.height
        let area = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let wanted = ceil(titlebar + Self.toolbarHeight + 1 + contentHeight)
        let height = min(max(wanted, 240), area.height - 24)
        guard abs(height - window.frame.height) > 0.5 || window.frame.width != width else { fitted = true; return }
        var frame = window.frame
        // Wider or narrower around its middle, so the toolbar's icons stay where they are.
        frame.origin.x -= ((width - frame.width) / 2).rounded()
        frame.size.width = width
        frame.origin.y += frame.height - height
        frame.size.height = height
        if !model.mail.previewOnly, frame.minY < area.minY + 8 { frame.origin.y = area.minY + 8 }
        if fitted, window.isVisible, !model.mail.previewOnly {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.3, 1)
                ctx.allowsImplicitAnimation = true
                window.animator().setFrame(frame, display: true)
            }
        } else {
            window.setFrame(frame, display: true)
        }
        fitted = true
    }

    func writeShot(to file: String) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }

    func windowWillClose(_ notification: Notification) {
        // A field being edited hands its text over first (the Neovim path), then signature edits are saved.
        window.makeFirstResponder(nil)
        SignatureAutosave.shared.flush()
        bag.removeAll()
        onClosed()
        // Release the SwiftUI views once AppKit is done closing.
        DispatchQueue.main.async { [window] in window.contentView = nil }
    }
}

private struct PaneHeights: PreferenceKey {
    static let defaultValue: [AppModel.SettingsTab: CGFloat] = [:]
    static func reduce(value: inout [AppModel.SettingsTab: CGFloat], nextValue: () -> [AppModel.SettingsTab: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The window's content: the title row (drawn by AppKit), the icon toolbar and the pane.
struct MailSettingsRoot: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub
    let fit: (CGFloat) -> Void
    @Namespace private var ns

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack {
                        Text(model.settingsTab.mailTitle)
                            .font(MS.font(13, .semibold)).foregroundStyle(MS.ink2)
                            .id(model.settingsTab)
                            .transition(.opacity)
                    }
                        .frame(maxWidth: .infinity)
                        .frame(height: geo.safeAreaInsets.top)
                        .allowsHitTesting(false)
                    toolbar.frame(height: MailSettingsController.toolbarHeight)
                }
                .background(MS.titleBg)
                .background(WindowDragArea())
                Rectangle().fill(MS.line).frame(height: 1)
                ZStack(alignment: .top) {
                    MS.bg
                    let tab = model.settingsTab.pane
                    ScrollView(.vertical) {
                        MailSettingsPane(tab: tab)
                            .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 26)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .background(GeometryReader { g in
                                Color.clear.preference(key: PaneHeights.self, value: [tab: g.size.height])
                            })
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(tab)
                    .transition(.opacity)
                }
                .onPreferenceChange(PaneHeights.self) { heights in
                    if let h = heights[model.settingsTab.pane] { fit(h) }
                }
            }
            .overlay {
                if let ask = model.signOutAsk {
                    MailScrim { if !ask.busy { model.signOutAsk = nil } }.transition(.opacity)
                    MailSignOutSheet(ask: ask).modifier(MailPanelPlacement(width: 540))
                } else if let ask = model.hub.removedAsk {
                    MailScrim { if !ask.busy { model.hub.removedAsk = nil } }.transition(.opacity)
                    MailRemovedSheet(ask: ask).modifier(MailPanelPlacement(width: 540))
                }
            }
            .animation(MS.spring, value: model.signOutAsk != nil || hub.removedAsk != nil)
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            ForEach(AppModel.SettingsTab.mailOrder, id: \.self) { tab in
                SettingsToolbarItem(tab: tab, on: tab == model.settingsTab.pane, ns: ns) {
                    withAnimation(MS.quick) { model.settingsTab = tab }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(MS.spring, value: model.settingsTab.pane)
    }
}

private struct SettingsToolbarItem: View {
    let tab: AppModel.SettingsTab
    let on: Bool
    let ns: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: tab.mailIcon)
                    .font(.system(size: 17, weight: .regular))
                    .frame(height: 22)
                Text(tab.mailTitle).font(MS.font(11.5, on ? .semibold : .medium)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(on ? MS.accent : MS.ink3)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(minWidth: 66)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.selBg)
                        .matchedGeometryEffect(id: "toolbarSelection", in: ns)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.hover)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .help("\(tab.mailTitle) · ⌘[ and ⌘] switch panes")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One pane's controls.
struct MailSettingsPane: View {
    let tab: AppModel.SettingsTab

    var body: some View {
        switch tab {
        case .general: MSGeneralPane()
        case .accounts, .account, .notifications, .signatures, .mailFilters, .agentAccess: MSAccountsPane()
        case .sessions: MSAgentsPane()
        case .integrations: MSIntegrationsPane()
        case .editor: MSEditorPane()
        case .diagnostics: MSDiagnosticsPane()
        }
    }
}

/// If the main window is ever asked to show Settings in the Mail look (`screen = .settings`): it goes back to its
/// tab and the Settings window opens on the same pane.
struct MailSettingsInline: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        MS.bg.onAppear {
            DispatchQueue.main.async {
                let tab = model.settingsTab
                model.closeSettings()
                _ = MailSettingsWindow.open(model: model)
                model.settingsTab = tab
            }
        }
    }
}

#if DEBUG
extension MailPreviewHooks {
    /// `-mlSettingsShot general=/tmp/a.png,accounts=/tmp/b.png` opens the Settings window (invisible) and draws
    /// each pane into its PNG, about one a second. `-mlSettingsDemo labels,stopall,cleanup` shows states that need a
    /// click: changed label names, the stop-all question, the new-rule form. Nothing is saved.
    static func settings(_ model: AppModel) {
        let d = UserDefaults.standard
        guard let spec = d.string(forKey: "mlSettingsShot") else { return }
        let jobs: [(AppModel.SettingsTab, String)] = spec.split(separator: ",").compactMap { part in
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, let tab = AppModel.SettingsTab.named(kv[0]) else { return nil }
            return (tab, kv[1])
        }
        guard !jobs.isEmpty else { return }
        let demo = Set((d.string(forKey: "mlSettingsDemo") ?? "").split(separator: ",").map(String.init))
        if demo.contains("labels") { model.labelDraft = ["moss", "moss-finished", "moss-cancelled"] }
        if demo.contains("stopall") { model.stopAllArmed = true }
        if demo.contains("cleanup") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.mail.filters.cleanUp(nil) } }
        model.settingsTab = jobs[0].0
        _ = MailSettingsWindow.open(model: model)
        func shoot(_ i: Int) {
            guard i < jobs.count else { return }
            model.settingsTab = jobs[i].0
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                MailSettingsWindow.writeShot(to: jobs[i].1)
                shoot(i + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { shoot(0) }
    }
}
#endif
