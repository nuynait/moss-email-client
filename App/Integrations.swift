import AppKit
import MossMailCore
import SwiftUI

/// Settings → Integrations (DESIGN.md §37): the `mossmail` CLI on the PATH and the Gmail skill for each agent.
///
/// The skill ships inside the app (`Contents/Resources/AgentSkills/gmail`) and is copied to the data folder
/// (`<data>/skills/gmail`) whenever it changes. Installing only makes a link from the agent's skills folder to
/// that copy, so an app update reaches every installed agent without installing again. Whatever `gmail` skill was
/// there before is moved to `<data>/skills/replaced/` (never deleted).
enum AgentSkillInstall {
    struct Target: Identifiable, Equatable {
        let agent: AgentSessionRecord.Agent
        let title: String
        /// The agent's skills folder.
        let dir: String
        var id: String { agent.rawValue }
        var link: String { dir + "/gmail" }
    }

    static let targets: [Target] = [
        Target(agent: .claude, title: "Claude Code", dir: NSHomeDirectory() + "/.claude/skills"),
        Target(agent: .codex, title: "Codex", dir: NSHomeDirectory() + "/.codex/skills"),
        Target(agent: .antigravity, title: "Antigravity", dir: NSHomeDirectory() + "/.gemini/config/skills"),
    ]

    enum State: Equatable {
        /// The agent isn't on this Mac (no skills folder).
        case noAgent
        case notInstalled
        /// A link to the data folder's copy (directly, or through another agent's link).
        case installed(via: String?)
        /// Another `gmail` skill is there; installing moves it to the data folder.
        case other(String)
    }

    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("AgentSkills") }

    static func copyDir(_ df: DataFolder) -> String { df.path + "/skills" }
    static func skillDir(_ df: DataFolder) -> String { copyDir(df) + "/gmail" }

    /// Copies the app's skills into the data folder when they differ (each launch, and before installing).
    static func sync(_ df: DataFolder) {
        guard df.check().isReady, let src = bundled else { return }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: src.path)) ?? []).filter { !$0.hasPrefix(".") }
        for name in names {
            let from = src.appendingPathComponent(name)
            let to = URL(fileURLWithPath: copyDir(df) + "/" + name)
            if same(from, to) { continue }
            let tmp = URL(fileURLWithPath: copyDir(df) + "/.\(name).new")
            try? fm.removeItem(at: tmp)
            do {
                try fm.createDirectory(atPath: copyDir(df), withIntermediateDirectories: true)
                try fm.copyItem(at: from, to: tmp)
                if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: to) }
            } catch {
                AppLog.warn("agents", "a skill wasn't updated: \(error)")
                try? fm.removeItem(at: tmp)
            }
        }
    }

    /// Same files with the same contents.
    static func same(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard let ea = fm.enumerator(atPath: a.path), fm.fileExists(atPath: b.path) else { return false }
        var files: [String] = []
        for case let rel as String in ea {
            var dir: ObjCBool = false
            if fm.fileExists(atPath: a.path + "/" + rel, isDirectory: &dir), !dir.boolValue { files.append(rel) }
        }
        let other = (fm.enumerator(atPath: b.path)?.allObjects as? [String] ?? []).filter {
            var dir: ObjCBool = false
            return fm.fileExists(atPath: b.path + "/" + $0, isDirectory: &dir) && !dir.boolValue
        }
        guard Set(files) == Set(other) else { return false }
        return files.allSatisfy { fm.contentsEqual(atPath: a.path + "/" + $0, andPath: b.path + "/" + $0) }
    }

    static func state(_ t: Target, _ df: DataFolder) -> State {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: t.dir, isDirectory: &isDir), isDir.boolValue else { return present(t) ? .notInstalled : .noAgent }
        guard (try? fm.attributesOfItem(atPath: t.link)) != nil else { return .notInstalled }
        let ours = URL(fileURLWithPath: skillDir(df)).resolvingSymlinksInPath().path
        let resolved = URL(fileURLWithPath: t.link).resolvingSymlinksInPath().path
        if resolved == ours {
            let direct = (try? fm.destinationOfSymbolicLink(atPath: t.link)).map { URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: t.dir)).standardizedFileURL.path }
            let other = targets.first { $0.id != t.id && direct == $0.link }
            return .installed(via: other?.title)
        }
        return .other(resolved.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
    }

    /// The agent has been used on this Mac: it made its settings folder.
    static func present(_ t: Target) -> Bool { FileManager.default.fileExists(atPath: (t.dir as NSString).deletingLastPathComponent) }

    /// Links the agent's `gmail` to the data folder's copy; another skill there is moved aside first.
    static func install(_ t: Target, _ df: DataFolder) throws {
        sync(df)
        let fm = FileManager.default
        guard fm.fileExists(atPath: skillDir(df) + "/SKILL.md") else { throw SetupFailure("the skill is missing from the app") }
        try fm.createDirectory(atPath: t.dir, withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: t.link)) != nil {
            try fm.removeItem(atPath: t.link)
        } else if fm.fileExists(atPath: t.link) {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            let aside = copyDir(df) + "/replaced/\(t.id)-gmail-\(stamp)"
            try fm.createDirectory(atPath: copyDir(df) + "/replaced", withIntermediateDirectories: true)
            try fm.moveItem(atPath: t.link, toPath: aside)
        }
        try fm.createSymbolicLink(atPath: t.link, withDestinationPath: skillDir(df))
    }

    /// A link to another library's copy of the skill is pointed at the open one's: that library may be deleted, or on a
    /// disk that isn't connected.
    static func follow(_ df: DataFolder) {
        let fm = FileManager.default, ours = skillDir(df)
        guard fm.fileExists(atPath: ours + "/SKILL.md") else { return }
        let known = RecentLibraries.list(.standard).map { DataFolder(path: $0).path }
        for t in targets {
            guard let to = try? fm.destinationOfSymbolicLink(atPath: t.link), to != ours, to.hasSuffix("/skills/gmail") else { continue }
            let root = DataFolder(path: String(to.dropLast("/skills/gmail".count)))
            guard root.path != df.path, known.contains(root.path) || fm.fileExists(atPath: root.markerPath) else { continue }
            try? fm.removeItem(atPath: t.link)
            try? fm.createSymbolicLink(atPath: t.link, withDestinationPath: ours)
        }
    }

    /// Removes the link (only a link of ours).
    static func uninstall(_ t: Target, _ df: DataFolder) {
        guard case .installed = state(t, df), (try? FileManager.default.destinationOfSymbolicLink(atPath: t.link)) != nil else { return }
        try? FileManager.default.removeItem(atPath: t.link)
    }

    // MARK: CLI

    static var cliInApp: String { Bundle.main.bundlePath + "/Contents/Helpers/mossmail" }
    static let cliPlaces = [NSHomeDirectory() + "/Local/bin", NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/bin", "/opt/homebrew/bin", "/usr/local/bin"]

    /// Links to the app's CLI found in the usual PATH folders.
    static var cliLinks: [String] {
        cliPlaces.map { $0 + "/mossmail" }.filter {
            URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == URL(fileURLWithPath: cliInApp).resolvingSymlinksInPath().path
        }
    }

    /// Links the command into a folder on the PATH of the person's terminal that they can write to. None: into
    /// `~/.local/bin`, which is returned, since only agents (they know the full path) find it there. Slow: it asks the
    /// login shell for its PATH.
    @discardableResult
    static func installCLI() throws -> String? {
        if !cliLinks.isEmpty { return nil }
        let fm = FileManager.default, home = NSHomeDirectory()
        let path = Set(AgentCatalog.terminalPath())
        let places = [home + "/.local/bin", home + "/Local/bin", home + "/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let onPath = places.first { path.contains($0) && ($0.hasPrefix(home) || fm.isWritableFile(atPath: $0)) }
        let dir = onPath ?? home + "/.local/bin"
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let link = dir + "/mossmail"
        if (try? fm.destinationOfSymbolicLink(atPath: link)) != nil { try fm.removeItem(atPath: link) }
        try fm.createSymbolicLink(atPath: link, withDestinationPath: cliInApp)
        return onPath == nil ? AppModel.tilde(dir) : nil
    }

    struct SetupFailure: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }
}

/// Settings → Integrations.
struct IntegrationsPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let df = mail.dataFolder
        VStack(alignment: .leading, spacing: 0) {
            Text("Agents on this Mac use MOSS Mail through the mossmail command and the Gmail skill: the local copy first, Google's Gmail MCP (through the app) only when needed, drafts and sending only with your review here.")
                .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18).padding(.vertical, 12)
            Rectangle().fill(Theme.rowBorder).frame(height: 1)
            row(0, "mossmail CLI", cliState, cliDetail, action: AgentSkillInstall.cliLinks.isEmpty ? "↩ install" : nil)
            ForEach(Array(AgentSkillInstall.targets.enumerated()), id: \.element.id) { i, t in
                let s = AgentSkillInstall.state(t, df)
                row(i + 1, "Gmail skill · \(t.title)", label(s), detail(t, s), action: action(s))
            }
            Text("The skill lives in \(AppModel.tildePath(AgentSkillInstall.skillDir(df))) and updates with the app; installing only links \(AppModel.tildePath("~/.claude/skills"))/gmail (and the others) to it. A gmail skill that was there before is moved to \(AppModel.tildePath(AgentSkillInstall.copyDir(df)))/replaced, never deleted.")
                .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18).padding(.vertical, 14)
            if let e = model.integrationError {
                Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red).padding(.horizontal, 18)
            }
        }
        .font(Theme.mono(13))
        .id(model.integrationsRevision)
    }

    private var cliState: (String, Color) {
        AgentSkillInstall.cliLinks.isEmpty ? ("not linked", Theme.amber) : ("on the PATH", Theme.green)
    }

    private var cliDetail: String {
        let links = AgentSkillInstall.cliLinks
        return links.isEmpty ? "the CLI is inside the app; agents need it on the PATH"
            : links.map { AppModel.tildePath($0) }.joined(separator: " · ") + " → the app's copy"
    }

    private func label(_ s: AgentSkillInstall.State) -> (String, Color) {
        switch s {
        case .noAgent: return ("agent not found", Theme.faint)
        case .notInstalled: return ("not installed", Theme.dim)
        case .installed: return ("installed", Theme.green)
        case .other: return ("another gmail skill", Theme.amber)
        }
    }

    private func detail(_ t: AgentSkillInstall.Target, _ s: AgentSkillInstall.State) -> String {
        switch s {
        case .noAgent: return "\(AppModel.tildePath(t.dir)) does not exist"
        case .notInstalled: return AppModel.tildePath(t.link)
        case .installed(let via): return AppModel.tildePath(t.link) + (via.map { " · through \($0)'s link" } ?? " → your library's copy")
        case .other(let path): return "\(AppModel.tildePath(t.link)) is \(path) · installing moves it aside"
        }
    }

    private func action(_ s: AgentSkillInstall.State) -> String? {
        switch s {
        case .noAgent: return nil
        case .notInstalled, .other: return "↩ install"
        case .installed(let via): return via == nil ? "⌫ remove" : nil
        }
    }

    private func row(_ i: Int, _ title: String, _ state: (String, Color), _ detail: String, action: String?) -> some View {
        let selected = model.integrationsRow == i
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Text(selected ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
                Text(title).font(Theme.mono(13.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.bright : Theme.text).frame(width: 260, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Text(state.0).font(Theme.mono(13.5, .semibold)).foregroundStyle(state.1)
                        if let action, selected { Text(action).foregroundStyle(Theme.amber) }
                    }
                    Text(detail).foregroundStyle(Theme.dimmer).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { model.integrationsRow = i }
            Rectangle().fill(Theme.rowBorder).frame(height: 1)
        }
    }
}
