import MossMailCore
import SwiftUI

// How an account looks (DESIGN.md §46): a square tile in its colour with the first letter of its name. People stay
// round. The name always stands beside the colour.

extension AccountColor {
    private static func c(_ light: UInt32, _ dark: UInt32) -> Color { Color(nsColor: .dynamic(light, dark)) }

    private var hex: (solid: UInt32, soft: UInt32, softDark: UInt32, text: UInt32, textDark: UInt32) {
        switch self {
        case .teal: (0x0B7A6F, 0xDEF5F0, 0x0D2F2B, 0x0A6B61, 0x5FD6C4)
        case .purple: (0x8347B9, 0xF5EBFD, 0x301C3B, 0x753AA8, 0xD19DFF)
        case .bronze: (0x8A5F3C, 0xF5ECE3, 0x30241A, 0x78522F, 0xDCB592)
        case .sky: (0x0B76A0, 0xE0F3FB, 0x0C2B3A, 0x0A678C, 0x74CDF0)
        case .olive: (0x687216, 0xF1F3D9, 0x282B10, 0x5B6412, 0xC9D36F)
        case .slate: (0x586878, 0xEAEEF2, 0x232A31, 0x4D5B69, 0xB3C1CF)
        }
    }

    var solid: Color { Self.c(hex.solid, hex.solid) }
    var soft: Color { Self.c(hex.soft, hex.softDark) }
    var text: Color { Self.c(hex.text, hex.textDark) }
    /// On the Terminal look's dark ground.
    var terminal: Color { Self.c(hex.textDark, hex.textDark) }
    var title: String { rawValue.capitalized }
}

struct AccountTile: View {
    let letter: String
    let color: AccountColor
    var size: CGFloat = 22

    var body: some View {
        Text(letter)
            .font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(color.solid))
            .accessibilityHidden(true)
    }
}

/// Name, description and colour in the Mail look.
struct AccountFormFields: View {
    @ObservedObject var form: AccountForm
    @FocusState private var focus: Field?
    private enum Field { case name, about, color }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            line("Name") {
                VStack(alignment: .leading, spacing: 9) {
                    field(missing: form.showsMissing && form.answers["name"] == "", on: focus == .name) {
                        TextField("", text: $form.name, prompt: Text("Work").foregroundStyle(MS.faint)).textFieldStyle(.plain)
                            .focused($focus, equals: .name).frame(height: 20)
                    }
                    .frame(width: 320)
                    HStack(spacing: 7) {
                        ForEach(AccountForm.suggestions, id: \.self) { s in
                            Button { form.name = s; focus = .about } label: {
                                Text(s).font(MS.font(12.5, .medium)).foregroundStyle(form.name == s ? MS.accent : MS.ink3)
                                    .padding(.horizontal, 12).frame(height: 26)
                                    .background(Capsule().fill(form.name == s ? MS.selBg : MS.bg))
                                    .overlay(Capsule().strokeBorder(form.name == s ? MS.selLine : MS.line2, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            line("Description") {
                VStack(alignment: .leading, spacing: 7) {
                    field(missing: form.showsMissing && form.answers["description"] == "", on: focus == .about) {
                        TextField("", text: $form.about, prompt: Text("What this account is for").foregroundStyle(MS.faint), axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(2...4).focused($focus, equals: .about)
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
                    }
                    Text(AccountForm.example).font(MS.small).foregroundStyle(MS.muted)
                }
            }
            line("Color") {
                HStack(spacing: 11) {
                    ForEach(AccountColor.allCases, id: \.self) { c in
                        Button { form.color = c } label: {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(c.solid).frame(width: 24, height: 24)
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(MS.btn, lineWidth: form.color == c ? 2 : 0).padding(-4))
                        }
                        .buttonStyle(.plain).help(c.title)
                        .accessibilityLabel(c.title).accessibilityAddTraits(form.color == c ? .isSelected : [])
                    }
                }
                .padding(.vertical, 3).padding(.trailing, 6)
                .overlay(alignment: .bottom) { if focus == .color { Capsule().fill(MS.selLine).frame(height: 2).offset(y: 5) } }
                .modifier(ColorKeys(form: form)).focused($focus, equals: .color)
            }
        }
        .onAppear { focus = form.name.isEmpty ? .name : .about }
    }

    private func line(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(title).font(MS.font(13, .semibold)).frame(width: 116, alignment: .leading).padding(.top, 7)
            content()
        }
    }

    private func field(missing: Bool, on: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(MS.body).padding(.horizontal, 11).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.field))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(missing ? MS.danger : on ? MS.btn : MS.line2, lineWidth: 1))
    }
}

/// Tab reaches the colours, ← and → pick one.
private struct ColorKeys: ViewModifier {
    let form: AccountForm

    func body(content: Content) -> some View {
        content.focusable().focusEffectDisabled().onMoveCommand { d in
            let all = AccountColor.allCases, i = all.firstIndex(of: form.color)!
            switch d {
            case .left: form.color = all[(i + all.count - 1) % all.count]
            case .right: form.color = all[(i + 1) % all.count]
            default: break
            }
        }
    }
}

/// The tile, the title and the line above the fields.
struct AccountFormHero: View {
    @ObservedObject var form: AccountForm
    let title: String
    let text: String

    var body: some View {
        HStack(spacing: 16) {
            AccountTile(letter: form.letter, color: form.color, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(MS.font(22, .bold)).kerning(-0.2)
                Text(text).foregroundStyle(MS.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 22)
    }
}

/// The same in the Terminal look: text only.
struct TerminalAccountForm: View {
    @ObservedObject var form: AccountForm
    @FocusState private var focus: Field?
    private enum Field { case name, about, color }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            line("name") { field("Work", $form.name, .name).frame(width: 320) }
            line("") {
                HStack(spacing: 14) {
                    ForEach(AccountForm.suggestions, id: \.self) { s in
                        Text(s.lowercased()).foregroundStyle(form.name == s ? Theme.amber : Theme.dimmer)
                            .contentShape(Rectangle()).onTapGesture { form.name = s; focus = .about }
                    }
                }
            }
            line("description") { field("what this account is for", $form.about, .about) }
            line("") { Text(AccountForm.example).foregroundStyle(Theme.dimmer) }
            line("color") {
                HStack(spacing: 14) {
                    ForEach(AccountColor.allCases, id: \.self) { c in
                        Text(form.color == c ? "[\(c.rawValue)]" : c.rawValue)
                            .font(Theme.mono(13, form.color == c ? .semibold : .regular)).foregroundStyle(c.terminal)
                            .contentShape(Rectangle()).onTapGesture { form.color = c }
                    }
                    if focus == .color { Text("← →").foregroundStyle(Theme.dimmer) }
                }
                .modifier(ColorKeys(form: form)).focused($focus, equals: .color)
            }
            if form.showsMissing, !form.isComplete {
                line("") { Text("both are needed: a name and a description").foregroundStyle(Theme.red) }
            }
        }
        .font(Theme.mono(13))
        .onAppear { focus = form.name.isEmpty ? .name : .about }
    }

    private func line(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(title).foregroundStyle(Theme.faint).frame(width: 130, alignment: .leading)
            content()
        }
    }

    private func field(_ hint: String, _ text: Binding<String>, _ f: Field) -> some View {
        TextField("", text: text, prompt: Text(hint).foregroundStyle(Theme.faint))
            .textFieldStyle(.plain).foregroundStyle(Theme.bright).focused($focus, equals: f)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.panel).overlay(Rectangle().strokeBorder(focus == f ? Theme.amber : Theme.border, lineWidth: 1))
    }
}

// MARK: the window

/// The account on screen, or a page about the library's update over it.
struct HubRoot: View {
    @ObservedObject var hub: AccountHub
    @ObservedObject var update: LibraryUpdate

    init(hub: AccountHub) {
        self.hub = hub
        update = hub.update
    }

    var body: some View {
        if update.covers {
            LibraryUpdatePage(update: update).environmentObject(hub.look)
        } else if let m = hub.current {
            // All Accounts stays one window while the account under the cursor changes.
            VStack(spacing: 0) { RootView().accountEnvironment(m, hub) }.id(hub.inAll ? ObjectIdentifier(hub.all) : ObjectIdentifier(m))
        }
    }
}

extension View {
    func accountEnvironment(_ m: AppModel, _ hub: AccountHub) -> some View {
        environmentObject(hub).environmentObject(hub.all).environmentObject(m).environmentObject(m.dataFolder).environmentObject(m.mail)
            .environmentObject(hub.inAll ? hub.all.cursor : m.mail.selection).environmentObject(m.look).environmentObject(m.find.list)
    }
}
