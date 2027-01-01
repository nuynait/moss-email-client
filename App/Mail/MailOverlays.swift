import AppKit
import MossMailCore
import SwiftUI

// The Mail look's pickers, dialogs and sheets (DESIGN.md §41): the status and defer menus, the archive question, the
// new-session picker, Google's approval, the yes/no question, the image preview, the help sheet and
// the ⌘K commands. Every one works with the mouse, and the keys stay as they are: a click runs the key it stands for
// through AppModel.handle (MailKeys), so a click and a key always do the same thing.

struct MailOverlayLayer: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var preview = MailOverlayPreview.shared

    var body: some View {
        let approval = model.agentAccess.approval
        GeometryReader { geo in
            let space = geo.frame(in: .global)
            ZStack {
                if let p = model.imagePreview {
                    MailScrim(strong: true) { model.imagePreview = nil }.transition(.opacity)
                    MailImagePreviewSheet(preview: p)
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                if model.showHelp {
                    MailScrim { model.showHelp = false }.transition(.opacity)
                    MailHelpSheet(help: model.help) { model.showHelp = false }
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                if model.paletteOpen {
                    MailScrim { model.paletteOpen = false }.transition(.opacity)
                    MailPaletteView(palette: MailPalette.shared)
                        .modifier(MailPanelPlacement(width: 600, top: 104, radius: 14))
                }
                if let p = model.statusPicker {
                    if p.archiving {
                        MailScrim { MailKeys.press(model, "⎋") }.transition(.opacity)
                        MailArchiveAsk(picker: p).modifier(MailPanelPlacement(width: 520))
                    } else {
                        MailScrim(clear: true) { MailKeys.press(model, "⎋") }
                        MailStatusMenu(picker: p).modifier(MailPopoverPlacement(anchor: "status", width: 272, space: space))
                    }
                }
                if let p = model.deferPicker {
                    MailScrim(clear: true) { MailKeys.press(model, "⎋") }
                    MailDeferMenu(picker: p).modifier(MailPopoverPlacement(anchor: "defer", width: 336, space: space))
                }
                if let p = model.agentPicker {
                    MailScrim { MailKeys.press(model, "⎋") }.transition(.opacity)
                    MailAgentPickerSheet(picker: p).modifier(MailPanelPlacement(width: 600))
                }
                if let q = model.question {
                    MailQuestionBar(question: q)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        // Sessions asks (delete, stop all) sit above the session's message field, not over it.
                        .padding(.bottom, model.currentTab == 7 ? 64 : 22)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let a = approval ?? preview.approval {
                    MailScrim {}.transition(.opacity)
                    MailApprovalSheet(request: a, waiting: approval == nil ? 1 : model.agentAccess.waitingCount) { choice in
                        if approval != nil { model.agentAccess.answer(choice) } else { preview.approval = nil }
                    }
                    .modifier(MailPanelPlacement(width: 560))
                }
                if preview.menuBar {
                    MailMenuBarView()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .msFloating(radius: 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 58).padding(.trailing, 150)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .animation(MS.spring, value: Shown(model, preview: preview))
    }

    /// What is open, so opening and closing animate whichever way it happened (a key or a click).
    private struct Shown: Equatable {
        var flags: [Bool]
        var picker: ObjectIdentifier?

        @MainActor init(_ m: AppModel, preview: MailOverlayPreview) {
            flags = [m.imagePreview != nil, m.showHelp, m.paletteOpen, m.statusPicker != nil,
                     m.deferPicker != nil, m.agentPicker != nil, m.question != nil,
                     m.agentAccess.approval != nil || preview.approval != nil, preview.menuBar]
            picker = m.statusPicker.map { ObjectIdentifier($0) } ?? m.deferPicker.map { ObjectIdentifier($0) }
        }
    }
}

// MARK: keys from clicks

/// Runs a key through the app's own key handling, as if it was pressed in the main window with no text field in
/// front. Menus, the ⌘K commands and clicks in the pickers use it, so they can never drift from the keys.
@MainActor
enum MailKeys {
    /// `spec` is written as in KeySheetData: `r`, `R` (⇧R), `⌘↩`, `⎋`, `↩`, `⌃⌘s`.
    @discardableResult
    static func press(_ model: AppModel, _ spec: String) -> Bool {
        guard let e = event(spec) else { return false }
        return model.handle(e)
    }

    static func event(_ spec: String) -> NSEvent? {
        guard let s = KeyStroke.sequence(spec).first else { return nil }
        let codes: [String: (UInt16, String)] = [
            "esc": (53, "\u{1b}"), "tab": (48, "\t"), "space": (49, " "), "return": (36, "\r"), "delete": (51, "\u{7f}"),
            "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
        ]
        var flags: NSEvent.ModifierFlags = []
        if s.cmd { flags.insert(.command) }
        if s.opt { flags.insert(.option) }
        if s.ctrl { flags.insert(.control) }
        if s.shift { flags.insert(.shift) }
        let (code, chars) = codes[s.key] ?? (0, s.shift ? s.key.uppercased() : s.key)
        return typed(chars, flags: flags, keyCode: code)
    }

    /// A key press of `chars` (also a typed character for the defer field's test argument).
    static func typed(_ chars: String, flags: NSEvent.ModifierFlags = [], keyCode: UInt16 = 0) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                         isARepeat: false, keyCode: chars == " " ? 49 : keyCode)
    }

    /// How a key spec reads in a list: `r`, `⇧R`, `⌘↩`, `esc`.
    static func shown(_ spec: String) -> String {
        KeyStroke.sequence(spec).map(\.text).joined(separator: " ")
    }
}

// MARK: shared parts

/// The backdrop behind a dialog: dimmed (or clear behind a popover menu); a click outside closes.
struct MailScrim: View {
    var clear = false
    var strong = false
    let dismiss: () -> Void

    private static let dark = Color(nsColor: .dynamic(0x000000, 0x000000, alpha: 0.5, darkAlpha: 0.72))

    var body: some View {
        Group {
            if clear { Color.clear } else { strong ? Self.dark : MS.scrim }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .ignoresSafeArea()
    }
}

/// A floating dialog panel: centred (or `top` points from the window's top), scaling in from 97 %.
struct MailPanelPlacement: ViewModifier {
    let width: CGFloat
    var top: CGFloat?
    var radius: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .frame(width: width)
            .background(MS.popBg)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .msFloating(radius: radius)
            .padding(.top, top ?? 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: top == nil ? .center : .top)
            .transition(.scale(scale: 0.97, anchor: top == nil ? .center : .top).combined(with: .opacity))
    }
}

/// Where Mail look popovers open from: a view marked `.mailAnchor("status")` has its status menu open under it.
/// Without a marked view on screen the menu opens under the title bar, in the middle.
@MainActor
final class MailAnchors: ObservableObject {
    static let shared = MailAnchors()
    @Published private(set) var rects: [String: CGRect] = [:]

    func set(_ id: String, _ rect: CGRect?) {
        if rects[id] != rect { rects[id] = rect }
    }
}

extension View {
    /// Marks the button a Mail look popover belongs to ("status", "defer"), so the popover opens under it.
    func mailAnchor(_ id: String) -> some View {
        background(GeometryReader { geo in
            Color.clear
                .onAppear { MailAnchors.shared.set(id, geo.frame(in: .global)) }
                .onChange(of: geo.frame(in: .global)) { _, r in MailAnchors.shared.set(id, r) }
                .onDisappear { MailAnchors.shared.set(id, nil) }
        })
    }
}

/// A popover menu: under its anchor when one is on screen, else under the title bar, scaling out of that point.
struct MailPopoverPlacement: ViewModifier {
    let anchor: String
    let width: CGFloat
    /// The overlay layer's frame in window coordinates.
    let space: CGRect
    @ObservedObject private var anchors = MailAnchors.shared

    func body(content: Content) -> some View {
        let a = anchors.rects[anchor].map { $0.offsetBy(dx: -space.minX, dy: -space.minY) }
        let x = a.map { min(max(12, $0.midX - width / 2), space.width - width - 12) } ?? (space.width - width) / 2
        let y = a.map { $0.maxY + 6 } ?? mailTitleBarHeight + 34
        let point = UnitPoint(x: (x + width / 2) / max(space.width, 1), y: y / max(space.height, 1))
        return content
            .frame(width: width)
            .background(MS.popBg)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
            // A menu sits closer to the page than a sheet: a shorter, softer shadow.
            .shadow(color: MS.shadow.opacity(0.8), radius: 16, y: 8)
            .shadow(color: MS.shadow.opacity(0.35), radius: 2, y: 1)
            .padding(.leading, x).padding(.top, y)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transition(.scale(scale: 0.94, anchor: point).combined(with: .opacity))
    }
}

/// A small upper-case heading inside a menu ("STATUS").
struct MailMenuHead: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(MS.font(11, .semibold)).kerning(0.3).foregroundStyle(MS.muted)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MailMenuSeparator: View {
    var body: some View { Rectangle().fill(MS.line).frame(height: 1).padding(.horizontal, 8).padding(.vertical, 5) }
}

/// A menu row: the highlighted row is indigo with white text, as in the Mac's own menus.
struct MailMenuRow<Label: View>: View {
    let on: Bool
    var key: String?
    let action: () -> Void
    var hover: (() -> Void)?
    @ViewBuilder let label: (Bool) -> Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                label(on)
                Spacer(minLength: 10)
                if let key {
                    Text(key).font(MS.font(12)).foregroundStyle(on ? Color.white.opacity(0.8) : MS.faint)
                }
            }
            .padding(.horizontal, 10).frame(minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? MS.btn : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { hover?() } }
    }
}

/// The day and time as the Mail look writes them: "Wed, 23 Dec, 9:00 AM".
enum MailDates {
    static func full(_ d: Date) -> String {
        d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}

// MARK: status menu (t)

/// `t`: Automatic, the four open statuses, then Done and Cancelled (DESIGN.md §26), as a menu under the Status button.
struct MailStatusMenu: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var picker: StatusPicker

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                MailMenuHead(text: "Status").fixedSize()
                Text(picker.subject).font(MS.font(11.5)).foregroundStyle(MS.faint).lineLimit(1).padding(.top, 3)
                Spacer(minLength: 0)
            }
            ForEach(Array(picker.choices.enumerated()), id: \.offset) { i, s in
                if s == .done {
                    MailMenuSeparator()
                    MailMenuHead(text: "Finish")
                } else if i == 1 {
                    MailMenuSeparator()
                }
                MailMenuRow(on: picker.row == i, key: picker.key(s), action: { choose(i) }, hover: { picker.row = i }) { on in
                    check(current == s, on: on)
                    if let s {
                        StatusChip(status: s)
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Automatic").font(MS.font(13, .medium)).foregroundStyle(on ? .white : MS.ink)
                            Text("Now: \(picker.state.map { MailStatus.label($0.auto) } ?? "—")")
                                .font(MS.font(11.5)).foregroundStyle(on ? Color.white.opacity(0.8) : MS.muted)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            MailMenuSeparator()
            MailMenuRow(on: false, action: untrack) { _ in
                Image(systemName: "bookmark.slash").font(MS.font(11.5, .medium)).foregroundStyle(MS.ink3).frame(width: 13)
                Text("Stop tracking").font(MS.font(13)).foregroundStyle(MS.ink)
            }
            .help("The tracking label comes off in Gmail (L)")
        }
        .padding(6)
    }

    /// The status picked by hand, or Automatic.
    private var current: TrackStatus? {
        guard let st = picker.state, st.setByHand else { return nil }
        return st.status
    }

    private func check(_ shown: Bool, on: Bool) -> some View {
        Image(systemName: "checkmark").font(MS.font(11, .bold))
            .foregroundStyle(on ? .white : MS.accent)
            .opacity(shown ? 1 : 0)
            .frame(width: 13)
    }

    private func choose(_ i: Int) {
        picker.row = i
        MailKeys.press(model, "↩")
    }

    private func untrack() {
        let id = picker.threadId
        MailKeys.press(model, "⎋")
        model.toggleTracked(id)
    }
}

// MARK: archive ask (e on an open tracked thread)

/// `e` on a tracked thread that is still open: Done or Cancelled, then it is archived and stays in Finished.
struct MailArchiveAsk: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var picker: StatusPicker

    var body: some View {
        let batch = picker.batch
        VStack(alignment: .leading, spacing: 0) {
            Text(batch.isEmpty ? "Archive “\(picker.subject)”?" : "Archive \(batch.total) conversation\(batch.total == 1 ? "" : "s")?")
                .font(MS.title).foregroundStyle(MS.ink).lineLimit(2)
            Text(detail)
                .font(MS.body).foregroundStyle(MS.muted).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            HStack(spacing: 12) {
                option(0, icon: "checkmark", title: "Done", text: "It's dealt with.", fg: MS.ok, bg: MS.okBg)
                option(1, icon: "xmark", title: "Cancelled", text: "No longer needed.", fg: MS.muted, bg: MS.subtle)
            }
            .padding(.top, 16)
            HStack(spacing: 8) {
                Spacer()
                MButton("Keep it open", small: false, help: "Keep it open (esc)") { MailKeys.press(model, "⎋") }
                MButton("Archive as \(picker.row == 0 ? "Done" : "Cancelled")", icon: "archivebox", kind: .primary, small: false,
                        help: "Archive (↩)") { MailKeys.press(model, "↩") }
            }
            .padding(.top, 18)
        }
        .padding(EdgeInsets(top: 22, leading: 24, bottom: 20, trailing: 24))
    }

    private var detail: String {
        if !picker.batch.isEmpty {
            return "The tracked ones get the status you pick. They stay in Finished so you can find them later."
        }
        let now = picker.state.map { " (\(MailStatus.label($0.status)))" } ?? ""
        return "It's still open\(now). How did it end? It stays in Finished so you can find it later."
    }

    private func option(_ i: Int, icon: String, title: String, text: String, fg: Color, bg: Color) -> some View {
        let on = picker.row == i
        let key = i == 0 ? "d" : "c"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Image(systemName: icon).font(MS.font(16, .semibold)).foregroundStyle(fg)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bg))
                Spacer()
                Kbd(key)
            }
            Text(title).font(MS.font(13, .bold)).foregroundStyle(MS.ink).padding(.top, 8)
            Text(text).font(MS.small).foregroundStyle(MS.muted).padding(.top, 3)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? MS.selBg : MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? MS.btn : MS.line2, lineWidth: 1.5))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { withAnimation(MS.quick) { picker.row = i } }
        .simultaneousGesture(TapGesture(count: 2).onEnded { picker.row = i; MailKeys.press(model, "↩") })
        .help("\(title) (\(key)) · a double-click archives")
    }
}

// MARK: defer menu (d)

/// `d`: keep waiting until a preset or a typed day (DESIGN.md §26).
struct MailDeferMenu: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var picker: DeferPicker

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Keep waiting until…").font(MS.font(13, .bold)).foregroundStyle(MS.ink)
                Text("The topic goes back to “Waiting for a reply” and asks again then.")
                    .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
            ForEach(Array(picker.presets.enumerated()), id: \.offset) { i, p in
                MailMenuRow(on: picker.row == i && !picker.typing, key: "\(i + 1)", action: { pick(i) },
                            hover: { if !picker.typing { picker.row = i } }) { on in
                    Text(p.label).font(MS.font(13, .medium)).foregroundStyle(on ? .white : MS.ink)
                    Spacer(minLength: 8)
                    Text(MailDates.full(p.date)).font(MS.font(12.5)).foregroundStyle(on ? Color.white.opacity(0.85) : MS.muted)
                }
            }
            MailMenuSeparator()
            typed.padding(.horizontal, 10).padding(.bottom, 2)
            HStack(spacing: 8) {
                Spacer()
                MButton("Cancel", kind: .ghost, help: "Cancel (esc)") { cancel() }
                MButton("Defer", icon: "clock", kind: .primary, help: "Defer (↩)") { MailKeys.press(model, "↩") }
                    .disabled(picker.chosen == nil)
            }
            .padding(.horizontal, 4).padding(.top, 8).padding(.bottom, 4)
        }
        .padding(6)
    }

    private var typed: some View {
        let on = picker.row == picker.presets.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "calendar").font(MS.font(12)).foregroundStyle(MS.muted)
                HStack(spacing: 1) {
                    if picker.text.isEmpty {
                        if picker.typing { caret }
                        Text("3d · fri 3pm · dec 18 · 12/18 15:00").foregroundStyle(MS.faint)
                    } else {
                        Text(picker.text).foregroundStyle(MS.ink)
                        if picker.typing { caret }
                    }
                }
                .font(MS.body).lineLimit(1)
                Spacer(minLength: 0)
                Text("c").font(MS.font(12)).foregroundStyle(MS.faint)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(picker.typing ? MS.btn : (on ? MS.selLine : MS.line2), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MS.selBg, lineWidth: picker.typing ? 3 : 0).padding(-3))
            .contentShape(Rectangle())
            .onTapGesture { if !picker.typing { MailKeys.press(model, "c") } }
            .help("Type a day: 3d · fri 3pm · dec 18 · 12/18 15:00 (c)")
            if !picker.text.isEmpty {
                if let d = picker.parsed {
                    Label(MailDates.full(d), systemImage: "arrow.right").font(MS.small).foregroundStyle(MS.ok)
                } else {
                    Text("Not a date yet").font(MS.small).foregroundStyle(MS.danger)
                }
            }
        }
        .animation(MS.quick, value: picker.typing)
    }

    private var caret: some View {
        RoundedRectangle(cornerRadius: 1).fill(MS.btn).frame(width: 1.5, height: 16)
    }

    private func pick(_ i: Int) {
        if picker.typing { MailKeys.press(model, "⎋") }
        MailKeys.press(model, "\(i + 1)")
    }

    /// esc leaves the typed day first, then closes; Cancel does both.
    private func cancel() {
        let typing = picker.typing
        MailKeys.press(model, "⎋")
        if typing { MailKeys.press(model, "⎋") }
    }
}

// MARK: yes / no question

/// A yes/no question over the bottom of the window (e.g. L on a partly tracked topic). y is yes, any other key no.
struct MailQuestionBar: View {
    @EnvironmentObject private var model: AppModel
    let question: Question

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "questionmark").font(MS.font(13, .bold)).foregroundStyle(MS.orange)
                .frame(width: 30, height: 30)
                .background(Circle().fill(MS.orangeBg))
            VStack(alignment: .leading, spacing: 2) {
                Text(question.text.capitalizedFirst).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                Text(question.detail.capitalizedFirst).font(MS.small).foregroundStyle(MS.muted).lineLimit(2)
            }
            Spacer(minLength: 16)
            MButton("No", small: false, help: "No (esc or any other key)") { MailKeys.press(model, "⎋") }
            MButton("Yes", kind: .primary, small: false, help: "Yes (y)") { MailKeys.press(model, "y") }
        }
        .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 10)
        .frame(width: 600)
        .msFloating(radius: 14)
    }
}

// MARK: Google's approval

/// Google asks before an agent reads mail from outside the organization. Only the person can answer; the agent waits.
struct MailApprovalSheet: View {
    @EnvironmentObject private var model: AppModel
    let request: AgentAccess.ApprovalRequest
    let waiting: Int
    let answer: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.shield").font(MS.font(19, .medium)).foregroundStyle(MS.accent)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.selBg))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Google asks: allow this agent request?").font(MS.font(16, .bold)).foregroundStyle(MS.ink)
                    Text(subtitle).font(MS.body).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    label("Agent")
                    Text(request.by.capitalizedFirst).foregroundStyle(MS.ink)
                }
                if model.hub.several {
                    GridRow {
                        label("Account")
                        MailFromAccount()
                    }
                }
                GridRow {
                    label("Tool")
                    Text("gmail · \(request.tool)").font(MS.mono(12)).foregroundStyle(MS.ink)
                }
                if !request.approval.message.isEmpty {
                    GridRow(alignment: .top) {
                        label("Details")
                        ScrollView {
                            Text(ApprovalOverlay.markdown(request.approval.message))
                                .foregroundStyle(MS.ink2).lineSpacing(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxHeight: 150)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(MS.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .msCard(padding: 14, radius: 12)
            .padding(.top, 14)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Only you can answer. If you don't allow it, nothing is sent to Google and the agent is told to stop.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Label(Format.countdown(max(0, request.deadline.timeIntervalSince(ctx.date))), systemImage: "timer")
                        .monospacedDigit().foregroundStyle(MS.warn).fixedSize()
                        .help("Google waits this long, then the agent is told no")
                }
                .font(MS.small).foregroundStyle(MS.muted)
            }
            .padding(.top, 12)
            // Google can offer four choices: in one row when they fit, else one under another on the right (a row
            // wider than the panel pushed its content off the left edge).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    waitingNote
                    Spacer()
                    choiceButtons
                }
                VStack(alignment: .trailing, spacing: 8) {
                    choiceButtons
                    waitingNote
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.top, 16)
        }
        .padding(EdgeInsets(top: 22, leading: 24, bottom: 20, trailing: 24))
    }

    @ViewBuilder private var waitingNote: some View {
        if waiting > 1 { Text("\(waiting - 1) more waiting").font(MS.small).foregroundStyle(MS.orange) }
    }

    private var choiceButtons: some View {
        ForEach(ordered, id: \.offset) { item in
            let key = ApprovalOverlay.key(for: item.element.id, index: item.offset)
            MButton(title(item.element), kind: item.element.id == "ALLOW_ONCE" ? .primary : .normal, small: false,
                    help: "\(title(item.element)) (\(key))", logName: "Google's question, answer \(key)") { answer(item.element.id) }
        }
    }

    private var subtitle: String {
        let q = request.approval.question.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? "\(request.by.capitalizedFirst) wants to read mail from outside your organization." : q
    }

    /// Don't allow first, Allow once last (the default, ↩); each keeps its key from Google's order.
    private var ordered: [(offset: Int, element: GmailMCPClient.Approval.Choice)] {
        func rank(_ id: String) -> Int { id == "DENY_ONCE" ? 0 : (id == "ALLOW_ONCE" ? 2 : 1) }
        return request.approval.choices.enumerated().map { (offset: $0.offset, element: $0.element) }
            .sorted { rank($0.element.id) < rank($1.element.id) }
    }

    private func title(_ c: GmailMCPClient.Approval.Choice) -> String {
        switch c.id {
        case "ALLOW_ONCE": return "Allow once"
        case "DENY_ONCE": return "Don't allow"
        case "ALLOW_TOOL_ALWAYS": return "Always allow this tool"
        case "ALLOW_OWNER_ALWAYS": return "Always allow these senders"
        default: return c.label.capitalizedFirst
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(MS.muted).frame(width: 64, alignment: .leading)
    }
}

// MARK: preview arguments

/// Screenshot-only state (`-previewOnly`): a pretend approval that is never sent to Google, and the menu bar menu drawn
/// in the window.
@MainActor
final class MailOverlayPreview: ObservableObject {
    static let shared = MailOverlayPreview()
    @Published var approval: AgentAccess.ApprovalRequest?
    @Published var menuBar = false
}

#if DEBUG
extension MailPreviewHooks {
    /// Pickers, dialogs, help, commands and menus (`scripts/preview-shot.sh … -look mail <argument>`):
    ///   -mlRow <n>                the list cursor on row n first (for the commands' actions); -mlOpen YES opens it
    ///   -mlStatus first|<id>      the status menu on the first open tracked topic (or that thread)
    ///   -mlDefer first|<id>       the defer menu; -mlDeferText "fri 3pm" types a day into it
    ///   -mlArchiveAsk first|<id>  `e`'s Done / Cancelled question
    ///   -mlAgentPicker YES        the new-session picker (a choice starts nothing); -mlAgentTitle its task
    ///   -mlApproval YES           a pretend Google approval (nothing is asked of or answered to Google)
    ///   -mlQuestion YES           the yes/no bar (yes does nothing)
    ///   -mlImage YES              the image preview with a drawn picture
    ///   -mlHelp YES               the help sheet; -mlHelpKey r looks up a key, -mlHelpSearch re filters
    ///   -mlPalette YES            the ⌘K commands; -mlPaletteQuery re types into it
    ///   -mlMenuBar YES            the menu bar menu, drawn in the window
    ///   -mlMenus <file>           writes the main menu (titles, keys, enabled) to the file
    static func overlays(_ model: AppModel) {
        let d = UserDefaults.standard
        func target(_ key: String) -> String? {
            guard let v = d.string(forKey: key) else { return nil }
            if v != "first" { return v }
            return model.tracking.trackedRows.first { model.tracking.state($0.id).map { !$0.status.isFinished } ?? false }?.id
        }
        // -mlRow <n>: the cursor on the list's nth row first (0 is the top).
        let row = d.integer(forKey: "mlRow")
        if row > 0, model.mail.visibleRows.indices.contains(row) { model.mail.selectedId = model.mail.visibleRows[row].id }
        // -mlOpen YES: open the row under the cursor (a thread for the menus and the commands).
        if d.bool(forKey: "mlOpen"), let id = model.mail.selectedId { model.openThread(id) }
        if let id = target("mlStatus") { model.openStatusPicker(id) }
        if let id = target("mlDefer") {
            model.openDeferPicker(id)
            if let text = d.string(forKey: "mlDeferText") {
                MailKeys.press(model, "c")
                for ch in text { if let e = MailKeys.typed(String(ch)) { _ = model.handle(e) } }
            }
        }
        if let id = target("mlArchiveAsk") { model.archiveTracked(id) }
        if d.bool(forKey: "mlAgentPicker") {
            let title = d.string(forKey: "mlAgentTitle") ?? "Friday tasting · preview, a choice starts nothing"
            model.agentPicker = AgentPicker(title: title) { _ in }
        }
        if d.bool(forKey: "mlApproval") { MailOverlayPreview.shared.approval = previewApproval() }
        if d.bool(forKey: "mlQuestion") {
            model.question = Question(text: "Track every thread of this topic?", detail: "2 of 5 are tracked · y tracks the other 3",
                                      noNotice: "preview · tracking unchanged") {}
        }
        if d.bool(forKey: "mlImage"), let asset = previewImage() { model.imagePreview = InlineImagePreview(asset) }
        if d.bool(forKey: "mlHelp") {
            model.openHelp()
            if let k = d.string(forKey: "mlHelpKey"), let e = MailKeys.event(k) { _ = model.help.handle(e) }
            if let q = d.string(forKey: "mlHelpSearch"), let slash = MailKeys.event("/") {
                _ = model.help.handle(slash)
                model.help.query = q
            }
        }
        if d.bool(forKey: "mlPalette") {
            model.openPalette()
            if let q = d.string(forKey: "mlPaletteQuery") { MailPalette.shared.query = q }
        }
        if d.bool(forKey: "mlMenuBar") { MailOverlayPreview.shared.menuBar = true }
        if let path = d.string(forKey: "mlMenus") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MailMenus.dump(to: path) }
        }
    }

    private static func previewApproval() -> AgentAccess.ApprovalRequest? {
        let json = """
        {"message": "The agent wants to read **Quote for two grinders** to quote the supplier's price in the reply. \
        The thread has messages from people outside your organization.",
         "question": "Claude (Friday tasting) wants to read mail from outside your organization.",
         "requestState": "PENDING",
         "choices": [{"id": "ALLOW_ONCE", "label": "Allow once"}, {"id": "DENY_ONCE", "label": "Deny"},
                     {"id": "ALLOW_TOOL_ALWAYS", "label": "Always allow"}]}
        """
        guard let approval = try? JSONDecoder().decode(GmailMCPClient.Approval.self, from: Data(json.utf8)) else { return nil }
        return AgentAccess.ApprovalRequest(id: "preview", tool: "get_thread", by: "claude · Friday tasting", approval: approval,
                                           at: Date(), deadline: Date().addingTimeInterval(272))
    }

    /// A drawn timeline, so the preview never needs a real attachment.
    private static func previewImage() -> LoadedInlineImage? {
        let size = NSSize(width: 1440, height: 860)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40, weight: .bold),
                                                        .foregroundColor: NSColor(rgb: 0x202020)]
            NSAttributedString(string: "Key rotation · timeline", attributes: title).draw(at: NSPoint(x: 70, y: 60))
            let rows: [(String, CGFloat, UInt32, String)] = [
                ("Dec 28", 240, 0xC1D0FF, "Freeze changes"), ("Jan 4", 400, 0x3E63DD, "Test rotation in staging"),
                ("Jan 8", 320, 0xC2298A, "Rotate in production"), ("Jan 11", 200, 0x46A758, "Verify all stores"),
            ]
            let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor(rgb: 0x646464)]
            let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor(rgb: 0x202020)]
            for (i, r) in rows.enumerated() {
                let y = 200 + CGFloat(i) * 150
                NSAttributedString(string: r.0, attributes: label).draw(at: NSPoint(x: 70, y: y))
                NSColor(rgb: r.2).setFill()
                NSBezierPath(roundedRect: NSRect(x: 270, y: y + 6, width: r.1, height: 28), xRadius: 14, yRadius: 14).fill()
                NSAttributedString(string: r.3, attributes: text).draw(at: NSPoint(x: 300 + r.1, y: y))
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return LoadedInlineImage(data: png, suggestedName: "rollout-timeline.png")
    }
}
#endif
