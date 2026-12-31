import AppKit
import MossMailCore
import SwiftUI

// Settings → Agents in the Mail look.

// MARK: Agents

struct MSAgentsPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @State private var installed: Set<AgentSessionRecord.Agent>? = AgentCatalog.installedCache
    /// Redraws after a choice is stored in the app's preferences.
    @State private var revision = 0

    var body: some View {
        let _ = revision
        VStack(alignment: .leading, spacing: 22) {
            newSessions
            summaries
            ThreadSessionsGroup(sessions: mail.sessions)
        }
        .task {
            guard installed == nil else { return }
            let found = await Task.detached { AgentCatalog.installed() }.value
            AgentCatalog.installedCache = found
            installed = found
        }
    }

    // MARK: new sessions

    private var newSessions: some View {
        let choice = AgentCatalog.defaultChoice(for: AgentCatalog.lastAgent)
        return SGroup("New sessions", note: "Every new session still asks; the picker starts on this.") {
            SRow("Agent") {
                HStack(spacing: 6) {
                    ForEach(AgentSessionRecord.Agent.allCases, id: \.self) { agent in
                        AgentChip(agent: agent, on: agent == choice.agent, available: installed?.contains(agent) ?? true) {
                            remember(AgentCatalog.defaultChoice(for: agent))
                        }
                    }
                }
            }
            modelRows(choice) { remember($0) }
        }
    }

    @ViewBuilder private func modelRows(_ choice: AgentChoice, set: @escaping (AgentChoice) -> Void) -> some View {
        let models = AgentCatalog.models(for: choice.agent)
        let model = models.first { $0.id == choice.model }
        SRow("Model") {
            MSPopUp(options: models.map { ($0.id, $0.label) }, selection: choice.model, width: 210) { id in
                guard let m = models.first(where: { $0.id == id }) else { return }
                let effort = choice.effort.flatMap { m.efforts.contains($0) ? $0 : nil } ?? m.defaultEffort
                set(AgentChoice(agent: choice.agent, model: id, effort: effort))
            }
        }
        if let model, !model.efforts.isEmpty {
            SRow("Effort") {
                MSSegmented(options: model.efforts.map { ($0, Self.effortTitle($0)) },
                            selection: Binding(get: { choice.effort ?? model.defaultEffort ?? "" },
                                               set: { set(AgentChoice(agent: choice.agent, model: choice.model, effort: $0)) }))
            }
        }
    }

    static func effortTitle(_ e: String) -> String {
        switch e {
        case "xhigh": return "X-High"
        default: return e.capitalized
        }
    }

    private func remember(_ c: AgentChoice) {
        AgentCatalog.remember(c)
        withAnimation(MS.quick) { revision += 1 }
    }

    // MARK: summaries

    private var summaries: some View {
        let choice = SummarySettings.choice
        let models = AgentCatalog.models(for: choice.agent)
        let efforts = models.first { $0.id == choice.model }?.efforts ?? []
        return SGroup("Summaries",
                      note: "Summaries are written in pink with a ✦, so you always know an agent wrote them. A thread's own session is always reused · one job per session at a time, at most 3 at once.") {
            SRow("Summarize a tracked topic when it gets a reply", sub: "⇧S on the list summarizes any topic") {
                MSSwitch(SummarySettings.auto, label: "Topic summaries") { _ in model.sessionsRow = .topicSummaries; model.toggleSessionsRow() }
            }
            SRow("Summarize each new email in a tracked topic",
                 sub: "Each email from others gets its own summary, queued in the topic's session · ⇧S in a thread summarizes the selected message") {
                MSSwitch(SummarySettings.autoMessages, label: "Message summaries") { _ in model.sessionsRow = .messageSummaries; model.toggleSessionsRow() }
            }
            SRow("Summary agent", sub: "Starts a thread's session when it needs a summary and has none") {
                HStack(spacing: 6) {
                    MSPopUp(options: AgentSessionRecord.Agent.allCases.map { ($0, $0.title) }, selection: choice.agent) { agent in
                        // Like the picker: another agent starts on its last choice.
                        setSummary(AgentCatalog.defaultChoice(for: agent))
                    }
                    MSPopUp(options: models.map { ($0.id, $0.label) }, selection: choice.model) { id in
                        let m = models.first { $0.id == id }
                        let effort = choice.effort.flatMap { m?.efforts.contains($0) == true ? $0 : nil } ?? m?.defaultEffort
                        setSummary(AgentChoice(agent: choice.agent, model: id, effort: effort))
                    }
                    if !efforts.isEmpty {
                        MSPopUp(options: efforts.map { ($0, Self.effortTitle($0)) }, selection: choice.effort ?? "") { e in
                            setSummary(AgentChoice(agent: choice.agent, model: choice.model, effort: e))
                        }
                    }
                }
            }
        }
    }

    /// What the Terminal look's summary-agent picker stores (AppModel.chooseSummaryAgent).
    private func setSummary(_ c: AgentChoice) {
        SummarySettings.choice = c
        model.objectWillChange.send()
        withAnimation(MS.quick) { revision += 1 }
    }
}

private struct AgentChip: View {
    let agent: AgentSessionRecord.Agent
    let on: Bool
    let available: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Avatar(name: agent.title, size: 22)
                Text(agent.title).font(MS.font(12.5, on ? .semibold : .medium)).foregroundStyle(on ? MS.ink : MS.ink2)
            }
            .padding(.leading, 4).padding(.trailing, 11).frame(height: 30)
            .background(Capsule().fill(on ? MS.selBg : MS.bg))
            .overlay(Capsule().strokeBorder(on ? MS.btn : MS.line2, lineWidth: on ? 1.5 : 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .opacity(available ? 1 : 0.45)
        .help(available ? "New sessions start with \(agent.title)" : "\(agent.title) is not installed on this Mac")
        .animation(MS.spring, value: on)
    }
}

/// Thread sessions: how many, how many run, and stopping them all (the Terminal look's `x` then `y`).
private struct ThreadSessionsGroup: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var sessions: AgentSessions

    var body: some View {
        let threadSessions = sessions.sessions.filter { $0.kind == .thread }
        let running = threadSessions.filter(sessions.isLive).count
        let writing = model.summaries.writingCount
        SGroup("Thread sessions") {
            SRow("Sessions", sub: "In a thread, ⌘J opens its session · ⇧X twice deletes it with its history") {
                HStack(spacing: 10) {
                    Text(threadSessions.isEmpty ? "None yet" : "\(threadSessions.count) · \(running) running")
                        .font(MS.body).foregroundStyle(MS.ink2).monospacedDigit().fixedSize()
                    MButton("Stop All…") {
                        if running == 0 { model.mail.notice = "no thread session is running" } else { model.stopAllArmed = true }
                    }
                    .disabled(running == 0 || model.stopAllArmed)
                }
            }
            if model.stopAllArmed {
                SBlock {
                    SCallout(tint: MS.orange, fill: MS.orangeBg, icon: "stop.circle") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stop all \(running) running thread session\(running == 1 ? "" : "s")?")
                                .font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                            Text(writing > 0
                                 ? "\(writing) summar\(writing == 1 ? "y is" : "ies are") being written and will fail · history stays · the next summary starts a session again"
                                 : "History stays · a thread's next summary starts its session again, in the same conversation")
                                .font(MS.small).foregroundStyle(writing > 0 ? MS.danger : MS.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        MButton("Keep Running", kind: .ghost) {
                            model.stopAllArmed = false
                            model.mail.notice = "thread sessions kept running"
                        }
                        MButton("Stop All", kind: .danger) {
                            model.stopAllArmed = false
                            model.stopAllThreadSessions()
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(MS.spring, value: model.stopAllArmed)
    }
}
