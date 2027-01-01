import AppKit
import MossMailCore
import SwiftUI

// The search panel over the page (DESIGN.md §47), in both looks.

/// The panel in the window's top right corner, while a search is on.
struct FindPanelLayer: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        FindPanelPlace(find: model.find)
    }
}

private struct FindPanelPlace: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var look: LookPrefs
    @ObservedObject var find: PageFind

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear.allowsHitTesting(false)
            if find.isOpen {
                if look.isMail {
                    MailFindPanel(find: find, list: find.list, results: model.panelResults)
                        .padding(.top, mailTitleBarHeight + 6).padding(.trailing, 14)
                        .transition(.opacity.combined(with: .offset(y: -6)))
                } else {
                    TerminalFindPanel(find: find, list: find.list, results: model.panelResults).padding(.top, 40).padding(.trailing, 14)
                }
            }
        }
        .animation(look.isMail ? MS.quick : nil, value: find.isOpen)
    }
}

// MARK: Mail look

struct MailFindPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var find: PageFind
    @ObservedObject var list: ListFind
    @ObservedObject var results: MailResults
    @EnvironmentObject private var selection: ListSelection
    @Namespace private var ns

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                modes
                if model.findSwitches {
                    Kbd("tab")
                    Text("switches").font(MS.small).foregroundStyle(MS.muted)
                }
                Spacer(minLength: 0)
                Button { model.closeFindPanel() } label: {
                    Image(systemName: "xmark").font(MS.font(11, .semibold)).foregroundStyle(MS.ink3).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Close the search (esc)").accessibilityLabel("Close the search")
            }
            box
        }
        .padding(10)
        .frame(width: 478)
        .msFloating(radius: 14)
        .font(MS.body).foregroundStyle(MS.ink)
    }

    private var modes: some View {
        HStack(spacing: 2) {
            if model.findHasPage { mode(.page, "This page", "doc.text") }
            mode(.mail, "All mail", "envelope")
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.subtle))
        .animation(MS.spring, value: find.mode)
    }

    private func mode(_ m: PageFind.Mode, _ title: String, _ icon: String) -> some View {
        let on = find.mode == m
        return HStack(spacing: 7) {
            Image(systemName: icon).font(MS.font(11.5, .medium))
            Text(title)
        }
        .font(MS.font(13, .semibold)).foregroundStyle(on ? .white : MS.ink3)
        .padding(.horizontal, 12).frame(height: 26)
        .background { if on { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MS.btn).matchedGeometryEffect(id: "mode", in: ns) } }
        .contentShape(Rectangle())
        .onTapGesture { if !on { model.switchFind() } }
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var box: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(MS.font(12.5, .medium)).foregroundStyle(MS.muted)
            FindField(find: find, prompt: prompt, font: .systemFont(ofSize: 14, weight: .medium), color: NSColor(MS.ink), faint: NSColor(MS.muted), cursor: NSColor(MS.btn))
                .frame(height: 20)
            if find.mode == .page { FindCountHere(find: find, sum: model.findSum) } else { places }
        }
        .padding(.leading, 11).padding(.trailing, find.mode == .page ? 6 : 4).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(find.focused ? MS.btn : MS.line2, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 11.5, style: .continuous).strokeBorder(MS.selBg, lineWidth: find.focused ? 3 : 0).padding(-3))
        .animation(MS.quick, value: find.focused)
        .contentShape(Rectangle())
        .onTapGesture { find.focus() }
    }

    private var prompt: String {
        if find.mode == .page { return "Find in \(model.findPlaceName(true))" }
        return results.searchesSeveral ? "Search all accounts" : (model.hub.several ? "Search \(model.accountTitle)" : "Search all mail")
    }

    /// Where `↩` and `⇧↩` look; the filled one is what is on screen.
    private var places: some View {
        let gmail = results.current?.place == .gmail && results.trial == nil
        let none = find.text.trimmingCharacters(in: .whitespaces).isEmpty
        return HStack(spacing: 6) {
            place("This Mac", "laptopcomputer", "↩", on: !gmail, help: "Search the mail on this Mac (↩)") { model.enterFind(gmail: false) }
            place("All of Gmail", "globe", "⇧↩", on: gmail, help: "Ask Gmail, for mail that isn't on this Mac (⇧↩)") { model.enterFind(gmail: true) }
        }
        .disabled(none).opacity(none ? 0.55 : 1)
    }

    private func place(_ title: String, _ icon: String, _ key: String, on: Bool, help: String, _ go: @escaping () -> Void) -> some View {
        Button { ActivityLog.click(title); go() } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(MS.font(11, .medium))
                Text(title).font(MS.font(12.5, .semibold))
                Text(key).font(MS.font(10.5, .medium)).opacity(0.75)
            }
            .foregroundStyle(on ? .white : MS.ink2).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? MS.btn : MS.bg))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(on ? .clear : MS.line2, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .animation(MS.quick, value: on)
    }
}

/// The count of the page on screen. In an open email it follows the email's own matches.
private struct FindCountHere: View {
    @EnvironmentObject private var model: AppModel
    let find: PageFind
    let sum: FindSum

    var body: some View {
        switch model.findPlace {
        case .thread(let vm): InThread(find: find, thread: vm.find)
        case .draft(let c): InDraft(find: find, draft: c.find)
        default: FindCountNow(find: find, sum: sum)
        }
    }

    private struct InThread: View {
        @EnvironmentObject private var model: AppModel
        let find: PageFind
        @ObservedObject var thread: ThreadFind
        var body: some View { FindCountNow(find: find, sum: model.findSum) }
    }

    private struct InDraft: View {
        @EnvironmentObject private var model: AppModel
        let find: PageFind
        @ObservedObject var draft: DraftFind
        var body: some View { FindCountNow(find: find, sum: model.findSum) }
    }
}

private struct FindCountNow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var look: LookPrefs
    let find: PageFind
    let sum: FindSum

    var body: some View {
        if look.isMail { FindCount(sum: sum, find: find, name: model.findPlaceName(true)) }
        else { TerminalFindCount(sum: sum, find: find, name: model.findPlaceName(false)) }
    }
}

/// "2 of 4 in Tracked" with the arrows, or "No match" and the way to all mail.
struct FindCount: View {
    @EnvironmentObject private var model: AppModel
    let sum: FindSum
    @ObservedObject var find: PageFind
    let name: String
    var step: ((Int) -> Void)?
    /// The way to all mail when nothing is found here.
    var elsewhere = true

    var body: some View {
        if !find.text.trimmingCharacters(in: .whitespaces).isEmpty, sum.count > 0 || sum.ready {
            HStack(spacing: 4) {
                if sum.count == 0 {
                    Text("No match").font(MS.font(12.5, .semibold)).foregroundStyle(MS.danger)
                    if elsewhere {
                        line
                        MButton("Search all mail", icon: "envelope", kind: .link, help: "The same words in all your mail (tab)") { model.findInMail() }
                    } else { Color.clear.frame(width: 4, height: 1) }
                } else {
                    Text((sum.current.map { "\($0) of " } ?? "") + "\(sum.count) in \(name)").font(MS.font(12.5)).foregroundStyle(MS.muted)
                        .monospacedDigit().lineLimit(1).fixedSize()
                    line
                    arrow("chevron.up", "The match before (N)", -1)
                    arrow("chevron.down", "The next match (n)", 1)
                }
            }
        }
    }

    private var line: some View { Rectangle().fill(MS.line2).frame(width: 1, height: 16).padding(.horizontal, 5) }

    private func arrow(_ icon: String, _ help: String, _ by: Int) -> some View {
        IconButton(icon: icon, help: help, size: 24) { if let step { step(by) } else { model.stepFind(by) } }
    }
}

/// The search box in the title bar: a click opens the panel under it.
struct MailSearchBox: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var find: PageFind

    var body: some View {
        Button { ActivityLog.click("Search"); if find.isOpen { find.focus() } else { model.openFind() } } label: {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(MS.font(12, .medium))
                // A narrow window keeps the word, not a cut-off name.
                ViewThatFits(in: .horizontal) { Text(title).fixedSize(); Text("Search").fixedSize() }
                Spacer(minLength: 0)
                Kbd("/").opacity(0.8)
            }
            .foregroundStyle(find.isOpen ? MS.ink3 : MS.muted)
            .padding(.leading, 10).padding(.trailing, 6).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(find.isOpen ? MS.selBg : MS.field))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(find.isOpen ? MS.selLine : MS.line2, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(MS.quick, value: find.isOpen)
        .help("Search this page or all mail (⌘F or /)")
    }

    private var title: String {
        if model.results.searchesSeveral { return "Search All Accounts" }
        return model.hub.several ? "Search \(model.accountTitle)" : "Search mail"
    }
}

// MARK: Terminal look

struct TerminalFindPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var find: PageFind
    @ObservedObject var list: ListFind
    @ObservedObject var results: MailResults
    @EnvironmentObject private var selection: ListSelection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if model.findHasPage { mode(.page, "this page") }
                mode(.mail, "all mail")
                if model.findSwitches { KeyHint("tab", label: "switches").fixedSize() }
                Spacer(minLength: 0)
                KeyHint("esc", label: find.mode == .mail ? "back" : "close").fixedSize()
                Text("×").foregroundStyle(Theme.dim).padding(.horizontal, 4).contentShape(Rectangle()).onTapGesture { model.closeFindPanel() }
            }
            HStack(spacing: 8) {
                Text("/").foregroundStyle(Theme.amber)
                FindField(find: find, prompt: prompt, font: Self.font, color: NSColor(Theme.bright), faint: NSColor(Theme.faint), cursor: NSColor(Theme.amber))
                    .frame(height: 20)
                if find.mode == .page { FindCountHere(find: find, sum: model.findSum) } else { places }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .overlay(Rectangle().stroke(find.focused ? Theme.amber.opacity(0.7) : Theme.border, lineWidth: 1))
            .contentShape(Rectangle()).onTapGesture { find.focus() }
        }
        .font(Theme.mono(12.5)).lineLimit(1)
        .padding(10).frame(width: 560)
        .background(Theme.panelRaised).overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
    }

    private static let font = NSFont(name: "IBMPlexMono", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)

    private var prompt: String {
        if find.mode == .page { return "find in \(model.findPlaceName(false))" }
        return results.searchesSeveral ? "search all accounts" : "from: to: subject: has:attachment"
    }

    private func mode(_ m: PageFind.Mode, _ title: String) -> some View {
        let on = find.mode == m
        return Text(title).font(Theme.mono(12.5, on ? .semibold : .regular)).foregroundStyle(on ? Theme.background : Theme.dim)
            .padding(.horizontal, 8).padding(.vertical, 2).background(on ? Theme.amber : .clear)
            .overlay(Rectangle().stroke(on ? .clear : Theme.border, lineWidth: 1))
            .contentShape(Rectangle()).onTapGesture { if !on { model.switchFind() } }
    }

    private var places: some View {
        HStack(spacing: 12) {
            KeyHint("↩", label: "this Mac").onTapGesture { model.enterFind(gmail: false) }
            KeyHint("⇧↩", label: "Gmail").onTapGesture { model.enterFind(gmail: true) }
        }
        .fixedSize()
    }
}

struct TerminalFindCount: View {
    @EnvironmentObject private var model: AppModel
    let sum: FindSum
    @ObservedObject var find: PageFind
    let name: String
    var step: ((Int) -> Void)?
    var elsewhere = true

    var body: some View {
        if !find.text.trimmingCharacters(in: .whitespaces).isEmpty, sum.count > 0 || sum.ready {
            HStack(spacing: 10) {
                if sum.count == 0 {
                    Text("no match").foregroundStyle(Theme.red)
                    if elsewhere { KeyHint("tab", label: "search all mail").onTapGesture { model.findInMail() } }
                } else {
                    Text((sum.current.map { "\($0) of " } ?? "") + "\(sum.count) in \(name)").foregroundStyle(Theme.text)
                    Text("↑").foregroundStyle(Theme.amber).contentShape(Rectangle()).onTapGesture { go(-1) }.help("the match before (N)")
                    Text("↓").foregroundStyle(Theme.amber).contentShape(Rectangle()).onTapGesture { go(1) }.help("the next match (n)")
                }
            }
            .fixedSize()
        }
    }

    private func go(_ by: Int) { if let step { step(by) } else { model.stepFind(by) } }
}
