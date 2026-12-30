import AppKit
import MossMailCore
import SwiftUI

// The Mail look's larger sheets: stop downloading from a sender (⇧E), the new agent session, and the image preview.

// MARK: new agent session

/// Every new agent session asks which agent, model and effort first (DESIGN.md §25). Keys: 1–3 agent, j k move,
/// h l or tab change the row, ↩ start, esc cancel.
struct MailAgentPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var look: LookPrefs
    @ObservedObject var picker: AgentPicker

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Start an agent session").font(MS.title).foregroundStyle(MS.ink)
            Text("One session per task; it keeps its context, so you can come back to it.")
                .font(MS.body).foregroundStyle(MS.muted).padding(.top, 3)
            HStack(spacing: 10) {
                ForEach(Array(picker.agents.enumerated()), id: \.offset) { i, a in card(a, index: i) }
            }
            .padding(.top, 16)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    label("Model")
                    modelMenu
                }
                GridRow {
                    label("Effort")
                    if picker.efforts.isEmpty {
                        Text("This model has no effort setting").font(MS.small).foregroundStyle(MS.muted)
                    } else {
                        MSSegmented(options: picker.efforts.enumerated().map { ($0.offset, Self.effort($0.element)) },
                                    selection: Binding(get: { picker.effortIndex }, set: { picker.effortIndex = $0; picker.column = 2 }))
                            .fixedSize()
                            .overlay(focusRing(picker.column == 2, radius: 11))
                    }
                }
                GridRow {
                    label("Task")
                    // An email subject can be long: it shortens instead of widening the panel.
                    Chip(text: picker.title.capitalizedFirst, fg: MS.accent, bg: MS.selBg, icon: "sparkle", shrinks: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 18)
            Text(note)
                .font(MS.small).foregroundStyle(picker.canStart ? MS.muted : MS.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            HStack(spacing: 8) {
                Spacer()
                MButton("Cancel", small: false, help: "Cancel (esc)") { MailKeys.press(model, "⎋") }
                MButton("Start", icon: "play.fill", kind: .primary, small: false, help: "Start (↩)") { MailKeys.press(model, "↩") }
                    .disabled(!picker.canStart)
            }
            .padding(.top, 16)
        }
        .padding(EdgeInsets(top: 22, leading: 24, bottom: 20, trailing: 24))
        .animation(MS.quick, value: picker.column)
    }

    private var note: String {
        picker.canStart
            ? "\(picker.agent.title) starts with this model and effort; its own saved defaults don't change."
            : "\(picker.agent.title) isn't installed on this Mac (\(picker.agent.binary) wasn't found)."
    }

    /// "xhigh" reads "X-High".
    private static func effort(_ e: String) -> String {
        e.lowercased() == "xhigh" ? "X-High" : e.capitalizedFirst
    }

    private static func detail(_ a: AgentSessionRecord.Agent) -> String {
        switch a {
        case .claude: return "Anthropic"
        case .codex: return "OpenAI"
        case .antigravity: return "Google"
        }
    }

    private func card(_ a: AgentSessionRecord.Agent, index: Int) -> some View {
        let on = a == picker.agent
        let installed = picker.installed.contains(a)
        return VStack(spacing: 0) {
            Avatar(name: a.title, size: 40).saturation(installed ? 1 : 0)
            Text(a.title).font(MS.font(13, .bold)).foregroundStyle(MS.ink).padding(.top, 8)
            Text(installed ? Self.detail(a) : "Not installed").font(MS.small).foregroundStyle(installed ? MS.muted : MS.danger)
                .padding(.top, 1)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? MS.selBg : MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? MS.btn : MS.line2, lineWidth: 1.5))
        .overlay(alignment: .topTrailing) { Kbd("\(index + 1)").padding(8) }
        .overlay(focusRing(on && picker.column == 0, radius: 17))
        .opacity(installed ? 1 : 0.7)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { withAnimation(MS.quick) { picker.select(a); picker.column = 0 } }
        .simultaneousGesture(TapGesture(count: 2).onEnded { MailKeys.press(model, "\(index + 1)"); MailKeys.press(model, "↩") })
        .help("\(a.title) (\(index + 1)) · a double-click starts it")
    }

    private var modelMenu: some View {
        MailPopUpButton(items: picker.models.enumerated().map { i, m in
            MailPopUpItem(title: m.label, checked: i == picker.modelIndex) { pickModel(i) }
        }) {
            HStack(spacing: 8) {
                Text(picker.model?.label ?? "No models").font(MS.body).foregroundStyle(MS.ink).lineLimit(1)
                if let m = picker.model, Self.idAddsInfo(m) {
                    Text(m.id).font(MS.mono(11)).foregroundStyle(MS.faint).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(MS.font(10, .semibold)).foregroundStyle(MS.muted)
            }
            .padding(.horizontal, 10).frame(width: 300, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
            .overlay(focusRing(picker.column == 1, radius: 10))
        }
        .disabled(picker.models.isEmpty)
        .help("The model (h l or tab to this row, then j k)")
    }

    /// "GPT-6-Sol" and "gpt-6-sol" are the same name: the id shows only when it says something the name doesn't.
    private static func idAddsInfo(_ m: AgentCatalog.Model) -> Bool {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        return plain(m.label) != plain(m.id)
    }

    /// The keyboard's row (h l, tab): a soft indigo ring around it, only while the keyboard is in use (a click
    /// picks directly, so the ring would only add a second outline).
    private func focusRing(_ shown: Bool, radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(MS.selLine, lineWidth: 3)
            .padding(-3)
            .opacity(shown && look.keyboardActive ? 1 : 0)
            .allowsHitTesting(false)
    }

    /// A model keeps the effort when the new one has it, else takes its default.
    private func pickModel(_ i: Int) {
        let keep = picker.efforts.indices.contains(picker.effortIndex) ? picker.efforts[picker.effortIndex] : nil
        picker.modelIndex = i
        picker.effortIndex = picker.efforts.firstIndex { $0 == keep } ?? picker.efforts.firstIndex { $0 == picker.model?.defaultEffort } ?? 0
        picker.column = 1
    }

    private func label(_ s: String) -> some View {
        Text(s).font(MS.body).foregroundStyle(MS.muted).frame(width: 64, alignment: .leading)
    }
}

// MARK: image preview

/// An inline image, opened: zoom, rotate, save to Downloads. Pinch, scroll and the keys (+ − 0 1 [ ] s) still work.
struct MailImagePreviewSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var preview: InlineImagePreview

    var body: some View {
        GeometryReader { geo in
            let w = max(420, min(geo.size.width - 80, 1120))
            let h = max(320, min(geo.size.height - 72, 840))
            VStack(spacing: 0) {
                header
                Rectangle().fill(MS.line).frame(height: 1)
                ImagePreviewSurface(preview: preview, dismiss: close)
                    .id(ObjectIdentifier(preview))
                    .background(MS.card)
            }
            .frame(width: w, height: h)
            .background(MS.popBg)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .msFloating(radius: 16)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Image(systemName: "photo").font(MS.font(13)).foregroundStyle(MS.muted).padding(.trailing, 4)
            Text(preview.asset.filename).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                .lineLimit(1).truncationMode(.middle)
            Text("· \(Int(preview.asset.picture.size.width)) × \(Int(preview.asset.picture.size.height))")
                .font(MS.body).foregroundStyle(MS.muted).lineLimit(1).fixedSize()
            if let s = preview.status {
                Text("· \(s)").font(MS.body).foregroundStyle(s.hasPrefix("Saved") ? MS.ok : MS.danger).lineLimit(1)
                    .transition(.opacity)
            }
            Spacer(minLength: 12)
            IconButton(icon: "minus.magnifyingglass", help: "Zoom out (−)") { preview.canvas?.perform(.zoomOut) }
            IconButton(icon: "plus.magnifyingglass", help: "Zoom in (+)") { preview.canvas?.perform(.zoomIn) }
            IconButton(icon: "arrow.up.left.and.arrow.down.right", help: "Fit (0)") { preview.canvas?.perform(.fit) }
            IconButton(icon: "1.magnifyingglass", help: "Actual size (1)") { preview.canvas?.perform(.actualPixels) }
            IconButton(icon: "rotate.left", help: "Rotate left ([)") { preview.canvas?.perform(.rotateLeft) }
            IconButton(icon: "rotate.right", help: "Rotate right (])") { preview.canvas?.perform(.rotateRight) }
            Rectangle().fill(MS.line2).frame(width: 1, height: 18).padding(.horizontal, 6)
            MButton(preview.saving ? "Saving…" : "Save", icon: "arrow.down.to.line", help: "Save to Downloads (s)") { preview.save() }
                .disabled(preview.saving)
            IconButton(icon: "xmark", help: "Close (esc)", action: close).padding(.leading, 4)
        }
        .padding(.horizontal, 14).frame(height: 50)
        .animation(MS.quick, value: preview.status)
    }

    private func close() { model.imagePreview = nil }
}

// MARK: pop-up button

/// A button that opens a native menu under itself. (SwiftUI's Menu draws a custom label plainly on the Mac.)
struct MailPopUpItem {
    let title: String
    var checked = false
    let action: () -> Void
}

struct MailPopUpButton<Label: View>: View {
    let items: [MailPopUpItem]
    @ViewBuilder let label: () -> Label
    @State private var holder = ViewHolder()
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        label()
            .background(ViewCapture(holder: holder))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            .onTapGesture { if enabled { open() } }
    }

    private func open() {
        guard let view = holder.view else { return }
        let menu = NSMenu()
        for item in items {
            let m = ClosureMenuItem(title: item.title, handler: item.action)
            m.state = item.checked ? .on : .off
            menu.addItem(m)
        }
        menu.minimumWidth = view.bounds.width
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
    }

    final class ViewHolder {
        weak var view: NSView?
    }

    private struct ViewCapture: NSViewRepresentable {
        let holder: ViewHolder
        func makeNSView(context: Context) -> NSView {
            let v = NSView()
            holder.view = v
            return v
        }
        func updateNSView(_ nsView: NSView, context: Context) { holder.view = nsView }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}
