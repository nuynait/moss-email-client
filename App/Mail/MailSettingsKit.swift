import AppKit
import MossMailCore
import SwiftUI

// The Settings window's building blocks in the Mail look (DESIGN.md §41):
// a titled group of rows in a soft card, a row with a label, a line of explanation and a control on the right, a
// switch, a pop-up button, a path box and a status line.

/// "Data folder" above a card of rows, with an optional note under it.
struct SGroup<Content: View>: View {
    let title: String?
    var note: String?
    @ViewBuilder let content: () -> Content

    init(_ title: String? = nil, note: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.note = note
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink2)
                    .padding(.horizontal, 4).padding(.bottom, 7)
            }
            _VariadicView.Tree(SDividedLayout()) { content() }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            if let note {
                Text(note).font(MS.small).foregroundStyle(MS.muted).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.top, 7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The rows of a group, a hairline between each two.
private struct SDividedLayout: _VariadicView_MultiViewRoot {
    @ViewBuilder func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        VStack(spacing: 0) {
            ForEach(children) { child in
                child
                if child.id != last { Rectangle().fill(MS.line).frame(height: 1) }
            }
        }
    }
}

/// A row: a label with an optional line under it, and a control at the right.
struct SRow<Trailing: View>: View {
    let label: String
    var sub: String?
    var subColor: Color = MS.muted
    var dimmed = false
    @ViewBuilder let trailing: () -> Trailing

    init(_ label: String, sub: String? = nil, subColor: Color = MS.muted, dimmed: Bool = false,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.label = label
        self.sub = sub
        self.subColor = subColor
        self.dimmed = dimmed
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(MS.body).foregroundStyle(MS.ink)
                if let sub, !sub.isEmpty {
                    Text(sub).font(MS.small).foregroundStyle(subColor).lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .opacity(dimmed ? 0.55 : 1)
        .animation(MS.quick, value: dimmed)
    }
}

extension SRow where Trailing == EmptyView {
    init(_ label: String, sub: String? = nil, subColor: Color = MS.muted, dimmed: Bool = false) {
        self.init(label, sub: sub, subColor: subColor, dimmed: dimmed) { EmptyView() }
    }
}

/// A row whose whole width is the content (lists, editors, the look cards).
struct SBlock<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: () -> Content

    var body: some View {
        content().padding(.horizontal, padding).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Mail look's switch: indigo when on, the knob slides.
struct MSSwitch: View {
    @Binding var isOn: Bool
    var label = ""
    var disabled = false

    var body: some View {
        let on = isOn
        Capsule()
            .fill(on ? MS.btn : MS.line3)
            .frame(width: 34, height: 20)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
            .contentShape(Capsule())
            .onTapGesture { guard !disabled else { return }; withAnimation(MS.spring) { isOn.toggle() } }
            .opacity(disabled ? 0.45 : 1)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(on ? "on" : "off")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { guard !disabled else { return }; isOn.toggle() }
            .help(label)
    }
}

extension MSSwitch {
    /// A switch over a value that is read and written elsewhere (a store, the model).
    init(_ value: Bool, label: String = "", disabled: Bool = false, set: @escaping (Bool) -> Void) {
        self.init(isOn: Binding(get: { value }, set: set), label: label, disabled: disabled)
    }
}

/// A pop-up button in the field style: the choice and ⌃⌄; a click opens a menu under it with a check on the current
/// one. (SwiftUI's Menu drops a custom label's box on the Mac, so this opens an NSMenu itself.)
struct MSPopUp<T: Hashable>: View {
    let options: [(T, String)]
    let selection: T
    var width: CGFloat?
    let onSelect: (T) -> Void

    @State private var anchor = MenuAnchor.Ref()
    @State private var hovering = false

    var body: some View {
        Button(action: show) {
            HStack(spacing: 8) {
                Text(options.first { $0.0 == selection }?.1 ?? "—").font(MS.body).foregroundStyle(MS.ink).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(MS.font(9.5, .bold)).foregroundStyle(MS.muted)
            }
            .padding(.leading, 10).padding(.trailing, 8)
            .frame(width: width, height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? MS.hover : MS.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
            .background(MenuAnchor(ref: anchor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
    }

    private func show() {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let actions = MenuActions { [options, onSelect] i in onSelect(options[i].0) }
        for (i, option) in options.enumerated() {
            let item = NSMenuItem(title: option.1, action: #selector(MenuActions.pick(_:)), keyEquivalent: "")
            item.target = actions
            item.tag = i
            item.state = option.0 == selection ? .on : .off
            menu.addItem(item)
        }
        menu.minimumWidth = view.bounds.width
        // The menu's top-left just under the control; popUp returns when the menu closes.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
        withExtendedLifetime(actions) {}
    }
}

/// The NSView a pop-up menu opens from (flipped, so y grows down like SwiftUI).
struct MenuAnchor: NSViewRepresentable {
    final class Ref { weak var view: NSView? }
    final class Flipped: NSView { override var isFlipped: Bool { true } }
    let ref: Ref

    func makeNSView(context: Context) -> NSView {
        let v = Flipped()
        ref.view = v
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) { ref.view = nsView }
}

final class MenuActions: NSObject {
    let picked: (Int) -> Void
    init(_ picked: @escaping (Int) -> Void) { self.picked = picked }
    @objc func pick(_ item: NSMenuItem) { picked(item.tag) }
}

/// The Mail look's slider: an indigo track and a white knob; `done` when the drag ends.
struct MSSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var label = ""
    let done: () -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let span = range.upperBound - range.lowerBound
            let travel = max(1, g.size.width - 16)
            let f = CGFloat((min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span)
            ZStack(alignment: .leading) {
                Capsule().fill(MS.line2).frame(height: 4)
                Capsule().fill(MS.btn).frame(width: 8 + travel * f, height: 4)
                Circle().fill(Color.white)
                    .frame(width: 16, height: 16)
                    .shadow(color: .black.opacity(0.28), radius: 1.5, y: 1)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5))
                    .scaleEffect(dragging ? 1.12 : 1)
                    .offset(x: travel * f)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if !dragging { withAnimation(MS.quick) { dragging = true } }
                    let x = min(max(0, drag.location.x - 8), travel)
                    let raw = range.lowerBound + Double(x / travel) * span
                    value = min(range.upperBound, max(range.lowerBound, (raw / step).rounded() * step))
                }
                .onEnded { _ in
                    withAnimation(MS.quick) { dragging = false }
                    done()
                })
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(value))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(range.upperBound, value + step)
            case .decrement: value = max(range.lowerBound, value - step)
            @unknown default: break
            }
            done()
        }
    }
}

/// A path in a quiet box (monospaced, the middle cut when long).
struct MSPathBox: View {
    let path: String
    var placeholder = "Not set"

    var body: some View {
        Text(path.isEmpty ? placeholder : path)
            .font(MS.mono(12)).foregroundStyle(path.isEmpty ? MS.faint : MS.ink2)
            .lineLimit(1).truncationMode(.middle)
            .textSelection(.enabled)
            .padding(.horizontal, 10).frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.code))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }
}

/// "✓ ready · 870 GB free" / "⚠︎ not found": a small coloured line.
struct SStatus: View {
    enum Kind { case ok, warn, bad, info }
    let kind: Kind
    let text: String

    init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: icon).font(MS.font(10.5, .bold))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(MS.small)
        .foregroundStyle(color)
    }

    private var icon: String {
        switch kind {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.octagon.fill"
        case .info: return "info.circle"
        }
    }

    private var color: Color {
        switch kind {
        case .ok: return MS.ok
        case .warn: return MS.warn
        case .bad: return MS.danger
        case .info: return MS.muted
        }
    }
}

/// A one-line callout inside a pane: a question with buttons, a problem, a result.
struct SCallout<Content: View>: View {
    var tint: Color = MS.accent
    var fill: Color = MS.selBg
    var icon: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if let icon { Image(systemName: icon).font(MS.font(13, .semibold)).foregroundStyle(tint) }
            content()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.25), lineWidth: 1))
    }
}

/// What this Mac's agents asked Google today (AgentUsageMeter.line).
struct SUsageMeter: View {
    let usage: AgentUsage

    var body: some View {
        Text(AgentUsageMeter.line(usage)).font(MS.small).foregroundStyle(usage.limitReached ? MS.danger : MS.muted)
            .help("A search counts 10, reading a thread 1. Google allows 5,000 a day for everyone on the same client.")
    }
}

/// A one-line field like MSField that hands its text over when the cursor leaves it or on ↩.
struct SCommitField: View {
    let placeholder: String
    @Binding var text: String
    var mono = false
    let commit: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(MS.faint))
            .textFieldStyle(.plain)
            .font(mono ? MS.mono(12) : MS.body)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, now in if !now { commit() } }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? MS.btn : MS.line2, lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.selBg, lineWidth: focused ? 3 : 0).padding(-3))
            .animation(MS.quick, value: focused)
    }
}
