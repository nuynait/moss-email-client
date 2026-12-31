import AppKit
import MossMailCore
import SwiftUI

// 8:search in the Mail look (DESIGN.md §23.1, §23.10, §41): a Gmail keyword search with the last 10 searches,
// results grouped into mail already on this Mac and mail only in Gmail. Gmail's own search runs with the app's sign-in;
// no agent is involved. Keys: the shared 8:search keys, plus AppModel.handleMailSearchTab for the grouped order (both
// looks).

/// Which results 8:search shows (`v` cycles), shared by both looks and the keys.
@MainActor
final class MailSearchPrefs: ObservableObject {
    static let shared = MailSearchPrefs()

    enum Scope: Int, CaseIterable {
        case everywhere, mac, gmail
        var title: String { ["All", "Already on this Mac", "Only in Gmail"][rawValue] }
    }

    @Published var scope: Scope = .everywhere
}

extension GmailSearchController.Result {
    /// Stored before the search ran. A thread downloaded from the results stays in the Gmail group, so rows don't jump.
    var wasOnMac: Bool { state == .onThisMac }
}

struct MailSearchTab: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var search: GmailSearchController
    @ObservedObject private var prefs = MailSearchPrefs.shared

    var body: some View {
        VStack(spacing: 0) {
            if let s = search.current {
                header(s)
                results(s)
            } else {
                empty
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MS.listBg)
        .overlay(alignment: .bottom) {
            if !search.marked.isEmpty {
                selectionBar.padding(.bottom, 18).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(MS.spring, value: search.marked.isEmpty)
        .animation(MS.spring, value: search.current?.id)
        .animation(MS.quick, value: prefs.scope)
    }

    // MARK: header

    private func header(_ s: GmailSearchController.Search) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MailGmailSearchField(search: search, big: false)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("“\(s.query)”").font(MS.font(22, .bold)).lineLimit(1)
                Text((s.results.count == 1 ? "1 result" : "\(s.results.count) results") + " in all of Gmail").foregroundStyle(MS.muted)
                    .contentTransition(.numericText())
                status(s)
                Spacer()
                IconButton(icon: "chevron.left", help: "Older search ([)") { search.step(1) }
                    .disabled(search.position >= search.history.count - 1)
                IconButton(icon: "chevron.right", help: "Newer search (])") { search.step(-1) }
                    .disabled(search.position == 0)
                historyMenu
            }
            HStack(spacing: 10) {
                MSSegmented(options: MailSearchPrefs.Scope.allCases.map { ($0, label($0, s)) }, selection: $prefs.scope)
                    .help("Gmail's results: all, the ones already on this Mac, or the ones only in Gmail (v)")
                MailSearchFilteredToggle(filters: mail.filters, search: search)
                Spacer()
                if s.stopped == .byUser {
                    Text("Stopped by you · what was found stays").font(MS.small).foregroundStyle(MS.danger)
                    MButton("Search Again", icon: "arrow.clockwise", help: "Search all of Gmail again (⇧↩ in the field)") { search.run(s.query) }
                }
            }
        }
        .padding(.horizontal, 32).padding(.top, 18).padding(.bottom, 8)
        .frame(maxWidth: 1040)
        .frame(maxWidth: .infinity)
    }

    private func label(_ scope: MailSearchPrefs.Scope, _ s: GmailSearchController.Search) -> String {
        switch scope {
        case .everywhere: return "All"
        case .mac: return "Already on this Mac · \(s.results.filter(\.wasOnMac).count)"
        case .gmail: return "Only in Gmail · \(s.results.filter { !$0.wasOnMac }.count)"
        }
    }

    @ViewBuilder private func status(_ s: GmailSearchController.Search) -> some View {
        if s.finishedAt == nil {
            HStack(spacing: 6) {
                MSSpinner(size: 11)
                Text("Searching Gmail…").foregroundStyle(MS.muted)
                MButton("Stop", icon: "stop.circle", kind: .ghost, help: "Stop the search; what was found stays (.)") { search.stop() }
            }
        } else if s.stopped == .newSearch {
            Text("· stopped by a newer search").foregroundStyle(MS.muted)
        } else if let f = s.finishedAt, s.stopped == nil, s.error == nil {
            Text("· \(Format.when(f))").foregroundStyle(MS.faint)
        }
    }

    private var historyMenu: some View {
        Menu {
            ForEach(Array(search.history.enumerated()), id: \.element.id) { i, h in
                Button {
                    search.position = i
                    search.selectedId = h.results.first?.id
                    search.marked = []
                    search.draft = h.query
                } label: {
                    Text("\(i == search.position ? "✓ " : "")\(h.query) — \(h.results.count) result\(h.results.count == 1 ? "" : "s")")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.circlepath")
                Text("History")
            }
            .font(MS.font(12, .medium)).foregroundStyle(MS.ink2)
            .padding(.horizontal, 9).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MS.bg))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("The last 10 searches")
    }

    // MARK: results

    private func results(_ s: GmailSearchController.Search) -> some View {
        let mac = prefs.scope == .gmail ? [] : s.results.filter(\.wasOnMac)
        let gmail = prefs.scope == .mac ? [] : s.results.filter { !$0.wasOnMac }
        let words = MailSearchHighlight.words(s.query)
        let checks = !search.marked.isEmpty
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let e = s.error { MailErrorLine(text: "Gmail search failed: \(e)").padding(.bottom, 10) }
                    if !mac.isEmpty {
                        MSectionLabel(text: "Already on this Mac", count: mac.count)
                        ForEach(mac) { r in row(r, words: words, checks: checks) }
                    }
                    if !gmail.isEmpty {
                        MSectionLabel(text: "Only in Gmail", count: gmail.count).padding(.top, mac.isEmpty ? 0 : 8)
                        ForEach(gmail) { r in row(r, words: words, checks: checks) }
                    }
                    if mac.isEmpty && gmail.isEmpty && s.finishedAt != nil && s.error == nil {
                        nothing(s)
                    }
                    if s.finishedAt == nil {
                        HStack(spacing: 10) {
                            MSSpinner(size: 12)
                            Text("Still searching… results appear as they're found.")
                        }
                        .foregroundStyle(MS.muted)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(MS.line3, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 22).padding(.bottom, 80)
                .frame(maxWidth: 1040)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: search.selectedId) { _, id in
                if let id { withAnimation(MS.quick) { proxy.scrollTo(id) } }
            }
        }
    }

    private func row(_ r: GmailSearchController.Result, words: [String], checks: Bool) -> some View {
        MailSearchRow(result: r, words: words, selected: r.id == search.selectedId, marked: search.marked.contains(r.id),
                      showsCheck: checks, tracked: mail.isTracked(labels: r.labels),
                      toggle: { if search.marked.contains(r.id) { search.marked.remove(r.id) } else { search.marked.insert(r.id) } },
                      act: { model.actOnMailSearchResult(r) })
            .id(r.id)
            .onTapGesture { search.selectedId = r.id }
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.actOnMailSearchResult(r) })
            .contextMenu {
                if r.state == .onThisMac || r.state == .downloaded { Button("Open") { model.actOnMailSearchResult(r) } }
                if r.state == .notDownloaded || r.state.isFailure { Button("Download") { search.download([r.id]) } }
                Button(search.marked.contains(r.id) ? "Unselect" : "Select") {
                    if search.marked.contains(r.id) { search.marked.remove(r.id) } else { search.marked.insert(r.id) }
                }
            }
    }

    private func nothing(_ s: GmailSearchController.Search) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(MS.font(20, .semibold)).foregroundStyle(MS.muted)
            Text(s.results.isEmpty ? "Nothing in Gmail matches “\(s.query)”" : "Nothing here · try All")
                .font(MS.font(15, .semibold))
            Text("Gmail matches whole words. Try fewer words, or from:name.").foregroundStyle(MS.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text("\(search.marked.count) selected").font(MS.font(13, .semibold))
            MButton("Download", icon: "arrow.down.circle", kind: .primary, help: "Download the selected threads (D)") {
                search.download(Array(search.marked))
            }
            MButton("Clear", kind: .ghost, help: "Clear the selection") { search.marked = [] }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .msFloating(radius: 14)
    }

    // MARK: no search yet

    private var empty: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(MS.font(24, .medium)).foregroundStyle(MS.accent)
                .frame(width: 60, height: 60)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [MS.selBg, MS.aiBg], startPoint: .topLeading, endPoint: .bottomTrailing)))
            Text("Search your mail").font(MS.font(22, .bold))
            Text("Looks in the mail on this Mac first. Not there? Search all of Gmail.")
                .foregroundStyle(MS.muted).multilineTextAlignment(.center).frame(maxWidth: 440)
            MailGmailSearchField(search: search, big: true, focusOnAppear: true).frame(width: 560).padding(.top, 6)
            // Where each key looks (user rule 2026-12-23: this Mac is the usual search, Gmail the fallback).
            VStack(alignment: .leading, spacing: 8) {
                scopeLine("laptopcomputer", "↩", "This Mac", "at once, in the mail stored here")
                scopeLine("globe", "⇧↩", "All of Gmail", "when it isn't here · opening a result downloads it, out of your inbox")
            }
            .frame(width: 560, alignment: .leading)
            .padding(.top, 4)
            HStack(spacing: 14) {
                Text("Both understand").font(MS.small).foregroundStyle(MS.faint)
                tip("from:sam", "a sender")
                tip("has:attachment", "with files")
                tip("before:2026/06/01", "by date")
            }
            .padding(.top, 2)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func scopeLine(_ icon: String, _ key: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(MS.font(12, .medium)).foregroundStyle(MS.accent).frame(width: 18)
            Kbd(key).frame(width: 38, alignment: .leading)
            Text(title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
            Text(text).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
        }
    }

    private func tip(_ example: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Text(example).font(MS.mono(11.5)).foregroundStyle(MS.ink3)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.subtle))
            Text(text).font(MS.small).foregroundStyle(MS.muted)
        }
    }
}

/// The query field of 8:search: `↩` searches the copy on this Mac, `⇧↩` all of Gmail (as in the Terminal look).
struct MailGmailSearchField: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var search: GmailSearchController
    var big = false
    var focusOnAppear = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(MS.font(big ? 15 : 13, .medium)).foregroundStyle(MS.muted)
            TextField("", text: $search.draft, prompt: Text("Search the mail on this Mac").foregroundStyle(MS.faint))
                .textFieldStyle(.plain)
                .font(MS.font(big ? 15 : 14))
                .focused($focused)
            if !focused && !big { Kbd("/").opacity(0.8) }
            // This Mac is the usual search (↩, filled); all of Gmail is for what isn't here (⇧↩).
            MButton("This Mac", icon: "laptopcomputer", kind: .primary, help: "Search the mail on this Mac (↩)", key: "↩") {
                model.searchThisMac(search.draft)
            }
            .disabled(search.draft.trimmingCharacters(in: .whitespaces).isEmpty)
            MButton("All of Gmail", icon: "globe", kind: .normal, help: "Search all of Gmail, for mail that isn't on this Mac (⇧↩)", key: "⇧↩") {
                search.run(search.draft)
                focused = false
            }
            .disabled(search.draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: big ? 44 : 38)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(focused ? MS.btn : MS.line2, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(MS.selBg, lineWidth: focused ? 3 : 0).padding(-3))
        .shadow(color: big ? MS.shadow.opacity(0.35) : .clear, radius: 10, y: 4)
        .animation(MS.quick, value: focused)
        .onAppear {
            if search.draft.isEmpty { search.draft = search.current?.query ?? "" }
            if focusOnAppear { DispatchQueue.main.async { focused = true } }
        }
        .refocus($focused, on: search.focusTick, blur: search.blurTick)
        .onChange(of: search.position) { _, _ in if !focused { search.draft = search.current?.query ?? "" } }
    }
}

/// One search result: who, the subject, where it is, a snippet with the words marked, and what can be done.
struct MailSearchRow: View {
    let result: GmailSearchController.Result
    let words: [String]
    let selected: Bool
    let marked: Bool
    let showsCheck: Bool
    let tracked: Bool
    /// The global search says where a thread is in the line with the date, instead of a tag.
    var place: String?
    let toggle: () -> Void
    let act: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if showsCheck || hovering {
                MSCheckbox(on: marked, action: toggle).padding(.top, 8)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Avatar(name: result.from.isEmpty ? "?" : result.from, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(MailSearchHighlight.mark(result.subject.isEmpty ? "(no subject)" : result.subject, words: words))
                        .font(MS.font(13, .semibold))
                        .strikethrough(result.state == .notFound, color: MS.muted)
                        .foregroundStyle(result.state == .notFound ? MS.muted : MS.ink)
                        .lineLimit(1)
                    tag
                    if tracked { MTag(text: "Tracked", fg: MS.warn, bg: MS.warnBg) }
                    Spacer(minLength: 6)
                    Text(meta).font(MS.small).foregroundStyle(MS.muted).lineLimit(1).fixedSize()
                }
                snippet
                if result.state == .downloading {
                    MailProgressBar(fraction: nil).frame(height: 3).frame(maxWidth: 260).padding(.top, 4)
                }
                if case .failed(let why) = result.state {
                    Text("Download failed: \(why)").font(MS.small).foregroundStyle(MS.danger).lineLimit(2)
                }
            }
            action.padding(.top, 2)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(selected ? MS.selBg : (marked ? MS.subtle : (hovering ? MS.hover : .clear))))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? MS.selLine : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .animation(MS.quick, value: selected)
        .animation(MS.spring, value: result.state)
    }

    private var meta: String {
        let when = result.state == .notFound ? "" : Format.when(result.date)
        let count = result.messageCount > 1 ? "\(result.messageCount) messages" : ""
        return [when, count, place ?? result.whereLabel].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private var tag: some View {
        switch result.state {
        case .onThisMac: EmptyView()  // its group header already says "Already on this Mac"
        case .notDownloaded: if place == nil || result.filtered { MTag(text: result.filtered ? "Filtered out" : "In Gmail", fg: MS.muted, bg: MS.subtle) }
        case .downloading: MTag(text: "Downloading", fg: MS.accent, bg: MS.selBg)
        case .downloaded: MTag(text: "Downloaded", fg: MS.ok, bg: MS.okBg)
        case .notFound: MTag(text: "Not found in Gmail", fg: MS.danger, bg: MS.dangerBg)
        case .failed: MTag(text: "Failed", fg: MS.danger, bg: MS.dangerBg)
        }
    }

    @ViewBuilder private var snippet: some View {
        if result.state == .notFound {
            Text("Gmail listed this thread but no longer has it.").font(MS.body).foregroundStyle(MS.muted)
        } else {
            (Text(result.from.isEmpty ? "" : result.from + " — ").foregroundColor(MS.ink3)
             + Text(MailSearchHighlight.mark(result.snippet, words: words)))
                .font(MS.body)
                .foregroundStyle(MS.muted)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var action: some View {
        switch result.state {
        case .onThisMac, .downloaded: MButton("Open", help: "Open the thread (↩)", action: act)
        case .notDownloaded, .failed: MButton("Download", icon: "arrow.down.circle", help: "Download the whole thread (↩)", action: act)
        case .downloading: MSSpinner(size: 14).frame(width: 26, height: 26)
        case .notFound: EmptyView()
        }
    }
}

/// The searched words, marked in a snippet.
enum MailSearchHighlight {
    /// Plain words of the query; Gmail operators (from:, has:…) and quotes are left out.
    static func words(_ query: String) -> [String] {
        query.split(separator: " ").map(String.init)
            .filter { !$0.contains(":") && !$0.hasPrefix("-") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"()")) }
            .filter { $0.count >= 2 }
    }

    static func mark(_ text: String, words: [String]) -> AttributedString {
        var out = AttributedString(text)
        guard !words.isEmpty else { return out }
        for w in words {
            var from = out.startIndex
            while from < out.endIndex, let r = out[from...].range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) {
                out[r].backgroundColor = MS.mark
                out[r].foregroundColor = MS.ink
                from = r.upperBound
            }
        }
        return out
    }
}

// MARK: actions and keys

extension AppModel {
    /// The results in the order both looks show them: on this Mac, then in Gmail, within the chosen scope.
    var mailSearchOrder: [GmailSearchController.Result] {
        let results = mail.gmailSearch.current?.results ?? []
        switch MailSearchPrefs.shared.scope {
        case .everywhere: return results.filter(\.wasOnMac) + results.filter { !$0.wasOnMac }
        case .mac: return results.filter(\.wasOnMac)
        case .gmail: return results.filter { !$0.wasOnMac }
        }
    }

    /// `↩` or a click on a result: open it when it is here, else download it.
    func actOnMailSearchResult(_ r: GmailSearchController.Result) {
        let s = mail.gmailSearch
        s.selectedId = r.id
        switch r.state {
        case .onThisMac, .downloaded: openThread(r.id)
        case .notDownloaded, .failed: s.download([r.id])
        case .downloading, .notFound: break
        }
    }

    /// 8:search keys that come before the shared ones: the grouped order for moving, `v` for the scope. nil: the shared
    /// 8:search keys handle it.
    func handleMailSearchTab(chars: String, keyCode: UInt16) -> Bool? {
        let s = mail.gmailSearch
        let order = mailSearchOrder
        func move(_ d: Int) {
            guard !order.isEmpty else { return }
            let i = order.firstIndex { $0.id == s.selectedId } ?? (d > 0 ? -1 : 0)
            s.selectedId = order[max(0, min(order.count - 1, i + d))].id
        }
        if keyCode == 125 { move(1); return true }
        if keyCode == 126 { move(-1); return true }
        if goPending {
            guard chars == "g" else { return nil }
            goPending = false; s.selectedId = order.first?.id; return true
        }
        switch chars {
        case "j": move(1)
        case "k": move(-1)
        case "G": s.selectedId = order.last?.id
        case "v":
            let prefs = MailSearchPrefs.shared
            prefs.scope = MailSearchPrefs.Scope(rawValue: (prefs.scope.rawValue + 1) % 3) ?? .everywhere
            if !mailSearchOrder.contains(where: { $0.id == s.selectedId }) { s.selectedId = mailSearchOrder.first?.id }
        default: return nil
        }
        return true
    }
}

#if DEBUG
extension MailPreviewHooks {
    /// `-previewSearch <query>`: 8:search with a finished search made from mail on this Mac, in every state.
    static func search(_ model: AppModel) {
        guard let q = UserDefaults.standard.string(forKey: "previewSearch") else { return }
        let rows = model.mail.visibleRows.filter { !ThreadGroup.isGroupId($0.id) }.prefix(8)
        let states: [GmailSearchController.ResultState] = [.onThisMac, .onThisMac, .onThisMac, .downloading, .notDownloaded,
                                                           .notDownloaded, .downloaded, .notFound]
        var results: [GmailSearchController.Result] = []
        for (i, r) in rows.enumerated() {
            results.append(GmailSearchController.Result(id: r.id, subject: r.subject, from: r.lastFrom, date: r.lastDate,
                                                        messageCount: r.messageCount, snippet: r.snippet, labels: r.labelIds,
                                                        state: states[i % states.count]))
        }
        var s = GmailSearchController.Search(query: q, mode: "keyword")
        s.results = results
        s.finishedAt = Date()
        model.goTab(8)
        model.mail.gmailSearch.showForPreview(s)
    }
}
#endif
