import MossMailCore
import SwiftUI

/// The new-session picker (DESIGN.md §25): every new agent session first asks which agent, model and effort.
/// Keys: `j`/`k` move, `h`/`l` or `tab` switch column, `1`–`3` pick the agent, `↩` start, `esc` cancel.
@MainActor
final class AgentPicker: ObservableObject {
    let title: String
    let installed: Set<AgentSessionRecord.Agent>
    let onChoose: (AgentChoice) -> Void
    @Published var column = 0
    @Published private(set) var agent: AgentSessionRecord.Agent
    @Published private(set) var models: [AgentCatalog.Model] = []
    @Published var modelIndex = 0
    @Published var effortIndex = 0

    init(title: String, initial: AgentChoice? = nil, onChoose: @escaping (AgentChoice) -> Void) {
        self.title = title
        self.onChoose = onChoose
        let found = AgentCatalog.installedCache ?? AgentCatalog.installed()
        installed = found
        AgentCatalog.refreshInstalled()
        let last = AgentCatalog.lastAgent
        agent = found.contains(last) ? last : (AgentSessionRecord.Agent.allCases.first { found.contains($0) } ?? last)
        select(agent)
        if let initial, found.contains(initial.agent) {
            select(initial.agent)
            modelIndex = models.firstIndex { $0.id == initial.model } ?? modelIndex
            effortIndex = efforts.firstIndex { $0 == initial.effort } ?? effortIndex
        }
    }

    var agents: [AgentSessionRecord.Agent] { AgentSessionRecord.Agent.allCases }
    var model: AgentCatalog.Model? { models.indices.contains(modelIndex) ? models[modelIndex] : nil }
    var efforts: [String] { model?.efforts ?? [] }

    func select(_ a: AgentSessionRecord.Agent) {
        agent = a
        models = AgentCatalog.models(for: a)
        let d = AgentCatalog.defaultChoice(for: a)
        modelIndex = models.firstIndex { $0.id == d.model } ?? 0
        effortIndex = efforts.firstIndex { $0 == d.effort } ?? 0
    }

    private func selectModel(_ i: Int) {
        let keep = efforts.indices.contains(effortIndex) ? efforts[effortIndex] : nil
        modelIndex = i
        effortIndex = efforts.firstIndex { $0 == keep } ?? efforts.firstIndex { $0 == model?.defaultEffort } ?? 0
    }

    func move(_ delta: Int) {
        switch column {
        case 0:
            guard let i = agents.firstIndex(of: agent) else { return }
            select(agents[(i + delta + agents.count) % agents.count])
        case 1:
            guard !models.isEmpty else { return }
            selectModel(min(max(0, modelIndex + delta), models.count - 1))
        default:
            guard !efforts.isEmpty else { return }
            effortIndex = min(max(0, effortIndex + delta), efforts.count - 1)
        }
    }

    func switchColumn(_ delta: Int) {
        let last = efforts.isEmpty ? 1 : 2
        column = min(max(0, column + delta), last)
    }

    var canStart: Bool { installed.contains(agent) && model != nil }

    var choice: AgentChoice? {
        guard let model, canStart else { return nil }
        return AgentChoice(agent: agent, model: model.id, effort: efforts.indices.contains(effortIndex) ? efforts[effortIndex] : nil)
    }

    /// Key handling while the picker is open; every key is taken.
    func handle(chars: String, keyCode: UInt16, shifted: Bool) -> (close: Bool, start: AgentChoice?) {
        switch keyCode {
        case 53: return (true, nil)                                 // esc
        case 36, 76: return choice.map { (true, $0) } ?? (false, nil) // return
        case 48: switchColumn(shifted ? -1 : 1); return (false, nil) // tab
        case 125: move(1); return (false, nil)                      // down
        case 126: move(-1); return (false, nil)                     // up
        case 123: switchColumn(-1); return (false, nil)             // left
        case 124: switchColumn(1); return (false, nil)              // right
        default: break
        }
        switch chars {
        case "j": move(1)
        case "k": move(-1)
        case "h": switchColumn(-1)
        case "l": switchColumn(1)
        case "1", "2", "3":
            let a = agents[Int(chars)! - 1]
            select(a); column = 1
        default: break
        }
        return (false, nil)
    }
}

struct AgentPickerOverlay: View {
    @ObservedObject var picker: AgentPicker

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Text("NEW AGENT SESSION").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber)
                    Text(picker.title).font(Theme.mono(13)).foregroundStyle(Theme.dim)
                }
                HStack(alignment: .top, spacing: 0) {
                    column(0, "AGENT", width: 220) {
                        ForEach(Array(picker.agents.enumerated()), id: \.offset) { i, a in
                            row(on: a == picker.agent, active: picker.column == 0,
                                key: "\(i + 1)", text: a.title,
                                note: picker.installed.contains(a) ? nil : "not installed")
                        }
                    }
                    column(1, "MODEL", width: 280) {
                        ForEach(Array(picker.models.enumerated()), id: \.offset) { i, m in
                            row(on: i == picker.modelIndex, active: picker.column == 1, key: nil, text: m.label,
                                note: m.label == m.id ? nil : m.id)
                        }
                    }
                    column(2, "EFFORT", width: 160) {
                        if picker.efforts.isEmpty {
                            Text("none for this model").font(Theme.mono(13)).foregroundStyle(Theme.faint).padding(.horizontal, 10)
                        }
                        ForEach(Array(picker.efforts.enumerated()), id: \.offset) { i, e in
                            row(on: i == picker.effortIndex, active: picker.column == 2, key: nil, text: e, note: nil)
                        }
                    }
                }
                Text(picker.canStart
                     ? "the model and effort are passed to \(picker.agent.binary) at launch, so its own saved defaults don't change"
                     : "\(picker.agent.title) is not installed on this Mac (\(picker.agent.binary) not found)")
                    .font(Theme.mono(12.5)).foregroundStyle(picker.canStart ? Theme.faint : Theme.red)
                HStack(spacing: 16) {
                    KeyHint("j k", label: "move"); KeyHint("h l", label: "column"); KeyHint("1–3", label: "agent")
                    KeyHint("↩", label: "start"); KeyHint("esc", label: "cancel")
                }
            }
            .padding(22)
            .frame(width: 760, alignment: .leading)
            .background(Theme.background)
            .overlay(Rectangle().stroke(Theme.amber.opacity(0.6), lineWidth: 1))
        }
    }

    private func column<C: View>(_ index: Int, _ title: String, width: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.mono(11.5)).foregroundStyle(picker.column == index ? Theme.amber : Theme.faint)
                .padding(.horizontal, 10).padding(.bottom, 4)
            ScrollView { VStack(alignment: .leading, spacing: 2) { content() } }.frame(maxHeight: 300)
        }
        .frame(width: width, alignment: .leading)
    }

    private func row(on: Bool, active: Bool, key: String?, text: String, note: String?) -> some View {
        HStack(spacing: 8) {
            if let key { KeyCap(key) }
            Text(text).foregroundStyle(on ? Theme.bright : Theme.dim)
            if let note { Text(note).foregroundStyle(Theme.faint).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .font(Theme.mono(13.5))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(on ? Theme.amber.opacity(active ? 0.18 : 0.08) : Color.clear)
        .overlay(alignment: .leading) { if on && active { Rectangle().fill(Theme.amber).frame(width: 2) } }
    }
}
