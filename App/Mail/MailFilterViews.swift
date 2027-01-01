import AppKit
import MossMailCore
import SwiftUI

// Mail filters in the Mail look (DESIGN.md §43.5): Settings → Mail filters, the setup step, and the mail that is only
// in Gmail (its switch, rows and card).

// MARK: Settings

struct MSFiltersPane: View {
    @EnvironmentObject private var mail: MailController
    @ObservedObject var filters: MailFilterCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Mail filters").font(MS.font(16, .bold)).foregroundStyle(MS.ink)
                    Text("These are your Gmail filters that skip the inbox. With “Skip download” on, a filter's mail isn't downloaded to this Mac. It is still in Gmail, and your filters keep working.")
                        .font(MS.body).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if mail.account != nil {
                    MButton("Open in Gmail", icon: "arrow.up.right", help: "Open Gmail's list of filters (o)", key: "o") { filters.openGmailFilters() }
                }
            }
            if mail.account == nil {
                SCallout(tint: MS.muted, fill: MS.subtle, icon: "person.crop.circle.badge.exclamationmark") {
                    Text("Sign in first: filters belong to an account.").font(MS.body).foregroundStyle(MS.ink2)
                }
            } else {
                SGroup {
                    SRow("Skip download for the filters below",
                         sub: filters.set.on ? "Each filter has its own switch" : "Off: all new mail downloads. The switches below keep their setting") {
                        MSSwitch(filters.set.on, label: "Skip download for the filters below (a)") { filters.follow($0) }
                    }
                }
                MailFilterList(filters: filters, cleansUp: true)
                if let job = filters.job { CleanUpCard(filters: filters, job: job).transition(.opacity.combined(with: .move(edge: .top))) }
                HStack(spacing: 10) {
                    if filters.reading { MSSpinner(size: 11) }
                    Text(filters.readLine).font(MS.small).foregroundStyle(filters.problem == nil ? MS.muted : MS.danger)
                    if !filters.reading { MButton("Read Again", kind: .ghost, help: "Read the filters from Gmail again (r)") { filters.refresh() } }
                    Spacer()
                    if filters.set.filters.count > 1 {
                        MButton("Clean Up All…", icon: "wind", help: "Remove what the filters with Skip download on already brought to this Mac; it stays in Gmail (⇧C)", key: "⇧C") {
                            filters.cleanUp(nil)
                        }
                        .disabled(filters.set.active.isEmpty || filters.isBusy)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    note("Always downloaded: tracked topics, mail in your inbox, and threads where any message matches no filter.")
                    note("Turn a switch off, and the filter's new mail downloads from then on. Its older mail isn't fetched.")
                    note("To see mail that wasn't downloaded, press the filter button in All Mail or in Search (f).")
                }
                .padding(.horizontal, 4)
            }
        }
        .animation(MS.spring, value: filters.set)
        .animation(MS.spring, value: filters.job?.phase)
    }

    private func note(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle().fill(MS.line3).frame(width: 4, height: 4).offset(y: -2)
            Text(s).font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The filters that skip the inbox, each with its "Skip download" switch: Settings and the setup step.
struct MailFilterList: View {
    @ObservedObject var filters: MailFilterCenter
    var cleansUp = false

    var body: some View {
        if filters.set.filters.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: filters.reading ? "arrow.triangle.2.circlepath" : "tray.full").font(MS.font(15, .medium)).foregroundStyle(MS.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(filters.reading ? "Reading your Gmail filters…" : "No Gmail filter skips the inbox").font(MS.font(13, .semibold))
                    Text(filters.reading ? "This takes a moment." : "So all mail from the last 90 days downloads. To skip some of it, make a Gmail filter with “Skip the Inbox”: it then shows up here.")
                        .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .msCard(padding: 0)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Gmail filters that skip the inbox")
                    Spacer()
                    Text("Skip download")
                }
                .font(MS.font(13, .semibold)).foregroundStyle(MS.ink2)
                .padding(.leading, 4).padding(.trailing, 14)
                SGroup {
                    ForEach(Array(filters.set.filters.enumerated()), id: \.element.id) { i, f in
                        MailFilterRow(filters: filters, filter: f, index: i, cleansUp: cleansUp)
                    }
                }
            }
        }
    }
}

private struct MailFilterRow: View {
    @ObservedObject var filters: MailFilterCenter
    let filter: MailFilter
    let index: Int
    let cleansUp: Bool
    @State private var hovering = false

    var body: some View {
        let on = filters.set.on, ticked = filters.set.isTicked(filter), skips = on && ticked
        let here = filters.keysUsed && filters.row == index
        HStack(spacing: 13) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(filter.title.prefix(1).uppercased() + filter.title.dropFirst())
                        .font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1).truncationMode(.middle)
                        .help(filter.title)
                    ForEach(filter.labelNames.prefix(2), id: \.self) { Chip(text: $0, fg: MS.muted, icon: "tag") }
                }
                Text(cleansUp ? (skips ? "New mail isn't downloaded" : "New mail downloads to this Mac") : (skips ? "Not downloaded to this Mac" : "Downloads to this Mac")).font(MS.small)
                    .foregroundStyle(skips ? MS.muted : MS.ok).contentTransition(.opacity)
            }
            Spacer(minLength: 8)
            if cleansUp, skips {
                MButton("Clean Up…", kind: .ghost, help: "Remove the mail this filter matches from this Mac; it stays in Gmail (c)") {
                    filters.row = index
                    filters.cleanUp(filter)
                }
                .disabled(filters.isBusy)
                .opacity(hovering || here ? 1 : 0.55)
            }
            MSSwitch(ticked, label: "Skip download: mail \(filter.title) (␣)", disabled: !on) { _ in flip() }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(here ? MS.selBg : (hovering ? MS.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { if on { flip() } }
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .animation(MS.quick, value: here)
    }

    private func flip() {
        filters.row = index
        filters.tick(filter.id, !filters.set.isTicked(filter))
    }
}

/// Cleaning up: looking, the question, the bar, the result.
private struct CleanUpCard: View {
    @ObservedObject var filters: MailFilterCenter
    let job: MailFilterCenter.CleanUp

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(MS.font(14, .semibold)).foregroundStyle(tint).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MailFilterCenter.words(job)).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if case .ask = job.phase {
                        Text("They stay in Gmail. Tracked topics, your inbox and threads you downloaded yourself are left alone.")
                            .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                switch job.phase {
                case .ask(let n):
                    MButton("Keep", kind: .ghost, help: "Remove nothing") { filters.cancel() }
                    MButton("Remove \(MailFilterCenter.threads(n))", kind: .primary, help: "Remove them from this Mac (y)", key: "y") { filters.confirm() }
                case .looking, .removing:
                    Text("\(Int(job.fraction * 100)) %").font(MS.small).foregroundStyle(MS.muted).monospacedDigit()
                    MButton("Stop", kind: .ghost, help: "Stop here (.)") { filters.cancel() }
                case .done, .failed:
                    MButton("OK", kind: .ghost) { filters.cancel() }
                }
            }
            if job.phase == .looking || job.phase == .removing {
                MailProgressBar(fraction: job.fraction).frame(height: 5)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.selBg.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.selLine, lineWidth: 1))
    }

    private var icon: String {
        switch job.phase {
        case .looking: return "magnifyingglass"
        case .ask: return "questionmark.circle"
        case .removing: return "wind"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch job.phase {
        case .done: return MS.ok
        case .failed: return MS.danger
        default: return MS.accent
        }
    }
}

// MARK: setup step

struct MailFiltersStep: View {
    @EnvironmentObject private var mail: MailController
    @ObservedObject var filters: MailFilterCenter
    @ObservedObject private var flow = MailSetupFlow.shared

    var body: some View {
        MailStepBody {
            MailHero(icon: "line.3.horizontal.decrease.circle", title: "Don't download mail that skips your inbox",
                     text: "These are your Gmail filters that skip the inbox. With “Skip download” on, a filter's mail isn't downloaded to this Mac. Turn it off for mail you want here.")
            MailFilterList(filters: filters).padding(.bottom, 14)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(MS.accent)
                Text("The mail is still in Gmail, and your filters keep working. To see it here, press the filter button in All Mail.")
                    .foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true)
            }
            .font(MS.small)
            .padding(.bottom, 14)
            HStack(spacing: 10) {
                MButton("Open Gmail's Filters", icon: "arrow.up.right", help: "Make or change filters in Gmail (o)", key: "o") { filters.openGmailFilters() }
                MButton("Read Again", kind: .ghost, help: "Read the filters from Gmail again (r)") { filters.refresh() }
                if let p = filters.problem { Text(p).font(MS.small).foregroundStyle(MS.danger) }
            }
        } footer: {
            MailFinishLater()
            MailGuideButton(id: "mail-filters")
            Text("You can change this any time in Settings.").font(MS.small).foregroundStyle(MS.muted)
            Spacer()
            MButton("Start Download", icon: "arrow.down.circle", kind: .primary, small: false, help: "Start the first download (↩)", key: "↩") {
                mail.firstDownload = true
                mail.finishFiltersStep()
            }
        }
        .animation(MS.spring, value: filters.set)
    }
}

// MARK: mail that is only in Gmail

/// The button in All Mail's header: shows the filtered-out mail between the stored topics.
struct MailFilteredToggle: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let on = model.showsFilteredMail, problem = model.hub.shown.lazy.compactMap(\.mail.filtered.problem).first
        if model.hasFilteredMail {
            IconButton(icon: "line.3.horizontal.decrease.circle\(on ? ".fill" : "")",
                       help: problem ?? (on ? "Hide the mail your Gmail filters keep off this Mac (f)"
                                                  : "Show the mail your Gmail filters keep off this Mac (f)"),
                       on: on) { model.toggleFilteredMail() }
                .overlay(alignment: .topTrailing) {
                    if on, problem != nil {
                        Circle().fill(MS.danger).frame(width: 7, height: 7).offset(x: -3, y: 3)
                    }
                }
        }
    }
}

struct MailSearchFilteredToggle: View {
    @ObservedObject var filters: MailFilterCenter
    @ObservedObject var results: MailResults

    var body: some View {
        if filters.set.gmailQuery != nil {
            HStack(spacing: 7) {
                MSSwitch(results.showsFiltered, label: "Show filtered-out mail (f)") { _ in results.toggleFiltered() }
                    .scaleEffect(0.85)
                Text("Filtered-out mail").font(MS.small).foregroundStyle(results.showsFiltered ? MS.ink2 : MS.muted)
                Kbd("f").opacity(0.8)
            }
            .help("Mail your Gmail filters keep off this Mac (f)")
        }
    }
}

struct MailFilteredRowMenu: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let id: String

    var body: some View {
        Button("Download") { model.onRow(id) { model.openThread(id) } }
        Button("Download and Track") { model.onRow(id) { model.trackFiltered(id) } }
        Divider()
        Button("Make a Gmail Filter for This Sender…") { model.onRow(id) { model.filterSender() } }
    }
}

/// In a row's chips: not downloaded, downloading, or why it failed. With the list alone in the window, the button too.
struct MailFilteredChip: View {
    @EnvironmentObject private var mail: MailController
    let id: String
    let button: Bool

    var body: some View { Live(filtered: mail.filtered, id: id, button: button) }

    private struct Live: View {
        @EnvironmentObject private var model: AppModel
        @ObservedObject var filtered: FilteredMail
        let id: String
        let button: Bool

        var body: some View {
            switch filtered.downloads[id] {
            case .running: Chip(text: "Downloading", fg: MS.accent, bg: MS.selBg, icon: "arrow.down")
            case .failed: Chip(text: "Download failed", fg: MS.danger, bg: MS.dangerBg)
            case nil: Chip(text: "Only in Gmail", fg: MS.muted, icon: "cloud")
            }
            if button, filtered.downloads[id] != .running {
                MButton("Download", icon: "arrow.down.circle", help: "Download the whole thread (↩)", key: "↩") { model.openThread(id) }
            }
        }
    }
}

/// Beside the list: a mail that is only in Gmail, what it is, and the button that brings it here.
struct MailRemotePane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let row: ThreadRow
    @ObservedObject var filtered: FilteredMail

    var body: some View {
        let state = filtered.downloads[row.id]
        MailRemoteCard(row: row, title: "Not downloaded", why: why, running: state == .running,
                       problem: { if case .failed(let e) = state { return e }; return nil }(), button: "Download", key: "↩") { model.openThread(row.id) }
    }

    private var why: String {
        let set = mail.filters.set
        let m = set.active.first { f in f.labelIds.contains(where: row.labelIds.contains) || (f.from.map { $0.lowercased().contains(row.lastFromEmail.lowercased()) } ?? false) }
        let filter = m.map { "your Gmail filter “\($0.title)”, which has" } ?? "one of your Gmail filters with"
        return "It matches \(filter) Skip download on. Once downloaded, it stays here, and so do later replies."
    }
}

/// An email that is only in Gmail: what is known of it, and the way to have it here.
struct MailRemoteCard: View {
    let row: ThreadRow
    let title: String
    let why: String
    let running: Bool
    let problem: String?
    let button: String?
    let key: String
    let act: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Avatar(name: row.lastFrom.isEmpty ? "?" : row.lastFrom, email: row.lastFromEmail, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.lastFrom.isEmpty ? row.lastFromEmail : row.lastFrom).font(MS.font(13, .semibold)).lineLimit(1)
                        Text(row.lastFromEmail).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(Format.full(row.lastDate)).font(MS.small).foregroundStyle(MS.muted).fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.subject.isEmpty ? "(no subject)" : row.subject).font(MS.font(18, .bold)).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(row.snippet).font(MS.body).foregroundStyle(MS.ink3).lineLimit(4).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Rectangle().fill(MS.line).frame(height: 1)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "cloud").font(MS.font(14, .medium)).foregroundStyle(MS.accent).frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(MS.font(13, .semibold))
                        Text(why).font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                        if let problem { Text("Download failed: \(problem)").font(MS.small).foregroundStyle(MS.danger).lineLimit(2) }
                    }
                    Spacer(minLength: 8)
                    if running {
                        HStack(spacing: 7) { MSSpinner(size: 12); Text("Downloading…").foregroundStyle(MS.muted) }.frame(height: 30)
                    } else if let button {
                        MButton(button, icon: "arrow.down.circle", kind: .primary, small: false, help: "Download the whole thread (\(key))", key: key, action: act)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 560)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(MS.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            .shadow(color: MS.shadow.opacity(0.18), radius: 14, y: 6)
            .padding(.horizontal, 32)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(MS.spring, value: running)
    }
}
