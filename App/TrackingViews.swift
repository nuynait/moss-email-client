import MossMailCore
import SwiftUI

/// Colours and words for a tracked thread's status (DESIGN.md §26).
enum StatusStyle {
    static func colors(_ s: TrackStatus) -> (fg: Color, bg: Color, border: Color?) {
        switch s {
        case .waiting: return (Theme.dim, Theme.panelRaised, Theme.separator)
        case .followUp: return (Theme.red, Color(hex: 0x3A1512), nil)
        case .newResponse: return (Theme.yellow, Color(hex: 0x2B2610), nil)
        case .replyOwed: return (Theme.orange, Color(hex: 0x2E1A0D), nil)
        case .done: return (Theme.green, Color(hex: 0x12261A), nil)
        case .cancelled: return (Theme.dimmer, Theme.background, Theme.separator)
        }
    }

    /// The line under the tag: when to follow up, how late, or who answered when.
    static func detail(_ st: TrackingState, now: Date = Date()) -> String {
        var text: String
        switch st.status {
        case .waiting:
            if let until = st.deferredUntil, !st.setByHand {
                text = "deferred to \(Format.full(until))"
            } else if let at = st.followUpAt {
                text = at > now ? "follow up \(Format.full(at)) · in \(Format.span(at.timeIntervalSince(now)))"
                    : "follow-up time passed"
            } else {
                text = "no follow-up time"
            }
        case .followUp:
            if let at = st.followUpAt, at <= now {
                let sent = st.lastOutbound.map { "sent \(Format.span(now.timeIntervalSince($0))) ago · " } ?? ""
                text = sent + "\(Format.span(now.timeIntervalSince(at))) overdue"
            } else {
                text = st.lastOutbound.map { "sent \(Format.span(now.timeIntervalSince($0))) ago" } ?? "no reply"
            }
        case .newResponse:
            if let at = st.responseAt {
                text = "\(st.responseFrom ?? "someone") · \(Format.span(now.timeIntervalSince(at))) ago"
            } else {
                text = "set by hand"
            }
        case .replyOwed:
            if let pin = st.replyOwedSince {
                text = "set with t \(Format.span(now.timeIntervalSince(pin))) ago · ends when you reply"
            } else if let at = st.responseAt {
                text = "\(st.responseFrom ?? "someone") · \(Format.span(now.timeIntervalSince(at))) ago"
            } else {
                text = "ends when you reply"
            }
        case .done, .cancelled:
            let when = st.setAt.map { " \(Format.span(now.timeIntervalSince($0))) ago" } ?? ""
            return "marked \(st.status.title.lowercased())\(when)"
        }
        if st.setByHand { text = "set by you · " + text }
        return text
    }
}

struct StatusTagView: View {
    let status: TrackStatus
    var body: some View {
        let c = StatusStyle.colors(status)
        StateTag(text: status.tag, fg: c.fg, bg: c.bg, border: c.border)
    }
}

/// While an agent writes a summary: a short sentence and a light that runs along a track.
struct WritingLine: View {
    var queued = false
    var compact = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.09)) { ctx in
            let cells = 10
            let t = Int(ctx.date.timeIntervalSinceReferenceDate / 0.09)
            let span = cells + 3
            let head = t % (span * 2) < span ? t % span : span - 1 - t % span
            HStack(spacing: 8) {
                Text("✦").foregroundStyle(Theme.amber)
                Text(queued ? "waiting for a free agent to write the summary"
                     : (compact ? "reading the thread and writing a summary" : "an agent is reading the thread and writing a summary"))
                    .foregroundStyle(Theme.amberLight.opacity(0.9))
                HStack(spacing: 2) {
                    ForEach(0..<cells, id: \.self) { i in
                        let d = abs(i - (head - 1))
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Theme.amber.opacity(queued ? 0.18 : (d == 0 ? 0.95 : d == 1 ? 0.5 : d == 2 ? 0.25 : 0.1)))
                            .frame(width: 6, height: 6)
                    }
                }
            }
        }
    }
}

// MARK: status picker (`t`)

@MainActor
final class StatusPicker: ObservableObject {
    let threadId: String
    let subject: String
    let state: TrackingState?
    /// `e` on a tracked thread: only Done or Cancelled, then it is archived.
    let archiving: Bool
    /// Rows: Auto, the four open statuses, then Done and Cancelled (archiving: only the last two).
    @Published var row: Int

    /// `e` with marked rows (DESIGN.md §35): the list rows archived together; the choice goes to every tracked one.
    let batch: [MarkedPart]

    init(threadId: String, subject: String, state: TrackingState?, archiving: Bool = false, batch: [MarkedPart] = []) {
        self.batch = batch
        self.threadId = threadId
        self.subject = subject
        self.state = state
        self.archiving = archiving
        let choices: [TrackStatus?] = archiving ? TrackStatus.finished.map { Optional($0) }
            : [nil] + (TrackStatus.active + TrackStatus.finished).map { Optional($0) }
        if archiving {
            row = 0
        } else if let st = state, st.setByHand || st.status == .replyOwed {
            row = choices.firstIndex(of: st.status) ?? 0
        } else {
            row = 0
        }
    }

    var choices: [TrackStatus?] {
        archiving ? TrackStatus.finished.map { Optional($0) } : [nil] + (TrackStatus.active + TrackStatus.finished).map { Optional($0) }
    }

    /// The key that picks a row: `a`, `1`–`4`, and letters for the finished ones.
    func key(_ s: TrackStatus?) -> String {
        switch s {
        case nil: return "a"
        case .done: return "d"
        case .cancelled: return "c"
        case let s?: return "\((TrackStatus.active.firstIndex(of: s) ?? 0) + 1)"
        }
    }
}

struct StatusPickerOverlay: View {
    @ObservedObject var picker: StatusPicker

    private func row(_ i: Int, _ s: TrackStatus?) -> some View {
        let on = i == picker.row
        return HStack(spacing: 10) {
            Text(on ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 10)
            KeyCap(picker.key(s))
            if let s {
                StatusTagView(status: s).frame(width: 220, alignment: .leading)
                Text(s == .done ? "Done · finished working on it" : s == .cancelled ? "Cancelled · dropped, the result didn't matter" : s.title)
                    .foregroundStyle(on ? Theme.bright : Theme.text)
            } else {
                Text("AUTO").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.green)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator, lineWidth: 1))
                    .frame(width: 220, alignment: .leading)
                Text("follow the rules · now: \(picker.state?.auto.title ?? "—")").foregroundStyle(on ? Theme.bright : Theme.text)
            }
            Spacer()
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(on ? Theme.panelRaised : .clear)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text(picker.archiving ? "ARCHIVE AS" : "STATUS").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber)
                    Text(picker.subject).font(Theme.mono(13)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                if picker.archiving {
                    Text("a tracked thread keeps its label when archived · pick how it ended; it moves to 9:finished")
                        .font(Theme.mono(12.5)).foregroundStyle(Theme.dim)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(picker.choices.enumerated()), id: \.offset) { i, s in
                        if s == .done {
                            HStack(spacing: 10) {
                                Text("FINISHED").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.faint).kerning(0.6)
                                Text("never changes by itself · kept as history").font(Theme.mono(11.5)).foregroundStyle(Theme.faint)
                                Rectangle().fill(Theme.border).frame(height: 1)
                            }
                            .padding(.top, picker.archiving ? 0 : 10).padding(.bottom, 4).padding(.horizontal, 8)
                        }
                        row(i, s)
                    }
                }
                .font(Theme.mono(13.5))
                if !picker.archiving {
                    Text("a status picked here stays until you pick Auto or defer · Needs a reply ends when you send a reply or defer · Auto moves with new mail and the follow-up time")
                        .font(Theme.mono(12)).foregroundStyle(Theme.faint)
                }
                HStack(spacing: 16) {
                    KeyHint("j k", label: "move")
                    KeyHint(picker.archiving ? "d c" : "a 1–4 d c", label: "pick")
                    KeyHint("↩", label: picker.archiving ? "archive" : "set"); KeyHint("esc", label: "cancel")
                }
            }
            .padding(22)
            .frame(width: 780, alignment: .leading)
            .background(Theme.background)
            .overlay(Rectangle().stroke(Theme.amber.opacity(0.6), lineWidth: 1))
        }
    }
}

// MARK: defer picker (`d`)

@MainActor
final class DeferPicker: ObservableObject {
    let threadId: String
    let subject: String
    let presets: [DeferDates.Preset]
    /// Rows 0–3: presets; row 4: a typed date.
    @Published var row = 0
    @Published var typing = false
    @Published var text = ""

    init(threadId: String, subject: String) {
        self.threadId = threadId
        self.subject = subject
        presets = DeferDates.presets()
    }

    var parsed: Date? { DeferDates.parse(text) }

    var chosen: Date? { row < presets.count ? presets[row].date : parsed }
}

struct DeferPickerOverlay: View {
    @ObservedObject var picker: DeferPicker

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("DEFER").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber)
                    Text(picker.subject).font(Theme.mono(13)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Text("keep waiting for a reply until…").font(Theme.mono(13)).foregroundStyle(Theme.text)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(picker.presets.enumerated()), id: \.offset) { i, p in
                        line(on: picker.row == i, key: "\(i + 1)", label: p.label, value: Format.full(p.date))
                    }
                    customLine
                }
                .font(Theme.mono(13.5))
                Text("a response that came already needs no answer · a newer message makes it a new response again")
                    .font(Theme.mono(12)).foregroundStyle(Theme.faint)
                HStack(spacing: 16) {
                    if picker.typing {
                        KeyHint("↩", label: "defer"); KeyHint("esc", label: "stop typing")
                    } else {
                        KeyHint("j k", label: "move"); KeyHint("1–4", label: "pick"); KeyHint("c", label: "type a date")
                        KeyHint("↩", label: "defer"); KeyHint("esc", label: "cancel")
                    }
                }
            }
            .padding(22)
            .frame(width: 640, alignment: .leading)
            .background(Theme.background)
            .overlay(Rectangle().stroke(Theme.amber.opacity(0.6), lineWidth: 1))
        }
    }

    private func line(on: Bool, key: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Text(on ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 10)
            KeyCap(key)
            Text(label).foregroundStyle(on ? Theme.bright : Theme.text).frame(width: 150, alignment: .leading)
            Text(value).foregroundStyle(Theme.dim)
            Spacer()
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(on ? Theme.panelRaised : .clear)
    }

    private var customLine: some View {
        let on = picker.row == picker.presets.count
        return HStack(spacing: 10) {
            Text(on ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 10)
            KeyCap("c")
            HStack(spacing: 0) {
                Text(picker.text.isEmpty && !picker.typing ? "3d · fri · dec 18 · 12/18 15:00" : picker.text)
                    .foregroundStyle(picker.text.isEmpty ? Theme.faint : Theme.bright)
                if picker.typing { Text("▏").foregroundStyle(Theme.amber) }
            }
            .lineLimit(1)
            .frame(width: 330, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(Rectangle().stroke(picker.typing ? Theme.amber.opacity(0.7) : Theme.separator, lineWidth: 1))
            if !picker.text.isEmpty {
                if let d = picker.parsed {
                    Text("→ \(Format.full(d))").foregroundStyle(Theme.green)
                } else {
                    Text("not a date yet").foregroundStyle(Theme.redSoft)
                }
            }
            Spacer()
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(on ? Theme.panelRaised : .clear)
    }
}
