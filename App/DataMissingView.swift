import MossMailCore
import SwiftUI

/// "Data folder not found" (DESIGN.md §4). Everything stops; nothing is written.
struct DataMissingView: View {
    @EnvironmentObject private var folder: DataFolderMonitor

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var problem: DataFolderProblem? {
        if case .unavailable(_, let p) = folder.state { return p }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 40)
            VStack(alignment: .leading, spacing: 0) {
                header
                divider
                pathLine
                divider
                section("Checks") { checks }
                divider
                section("What this means") { meaning }
                divider
                waiting
            }
            .frame(maxWidth: 1000)
            .background(Theme.redBackground)
            .overlay(Rectangle().stroke(Theme.red.opacity(0.55), lineWidth: 1))
            Spacer(minLength: 40)
        }
        .padding(.horizontal, 40)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.red)
            Text(problem == .markerMissing ? "DATA FOLDER NOT INITIALIZED" : "DATA FOLDER NOT FOUND")
                .font(Theme.mono(18, .semibold)).tracking(1.5).foregroundStyle(Theme.red)
            Spacer()
            if let since = folder.unavailableSince {
                Text("since \(Self.time.string(from: since))").font(Theme.mono(12.5)).foregroundStyle(Theme.redSoft)
            }
        }
        .padding(.horizontal, 24).frame(height: 58)
        .background(Theme.redBanner)
    }

    private var pathLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(AppModel.tildePath(folder.path)).font(Theme.mono(16, .semibold)).foregroundStyle(Theme.bright)
            Text("all mail, attachments, drafts, tracking and session records live here")
                .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
    }

    @ViewBuilder private var checks: some View {
        let p = problem
        if p == .pathMissing {
            check(false, "\(AppModel.tildePath(folder.path)) does not exist", "")
        } else {
            check(true, "\(AppModel.tildePath(folder.path)) exists", "")
            switch p {
            case .markerMissing:
                check(false, "\(DataFolderMarker.fileName) not found", "(not a MOSS Mail data folder, or its disk is not attached)")
                if !folder.strayEntries.isEmpty {
                    check(false, "\(folder.strayEntries.count) other item(s) in the folder",
                          "(\(folder.strayEntries.prefix(3).joined(separator: ", ")))")
                }
            case .markerInvalid(let why):
                check(false, "\(DataFolderMarker.fileName) is invalid", "(\(why))")
            case .notWritable:
                check(false, "not writable by this user", "")
            default:
                EmptyView()
            }
        }
    }

    private var meaning: some View {
        VStack(alignment: .leading, spacing: 5) {
            bullet("·", "sync is stopped · nothing is read or written")
            bullet("·", "no folder, cache or fallback is made anywhere else, so nothing needs merging later")
            bullet("·", "sessions keep running, but cannot save drafts until the folder is back")
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(Theme.amber)
                Text("waiting for the folder").foregroundStyle(Theme.bright)
                Text("· re-checked when a disk mounts, when the app comes forward, and every 30 s · last check \(Self.time.string(from: folder.lastCheck))")
                    .foregroundStyle(Theme.dimmer)
            }
            .font(Theme.mono(13.5))
            Text("if the folder lives on an external disk, attach it · to use a new or different folder, open Settings (⌘,): change the path, or press i to initialize an empty folder")
                .font(Theme.mono(12.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
    }

    private var divider: some View { Rectangle().fill(Theme.red.opacity(0.25)).frame(height: 1) }

    private func section<C: View>(_ title: String, @ViewBuilder _ body: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title)
            body()
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
    }

    private func check(_ ok: Bool, _ text: String, _ note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(ok ? "✓" : "✗").foregroundStyle(ok ? Theme.green : Theme.red).frame(width: 18, alignment: .leading)
            Text(text).foregroundStyle(Theme.bright)
            Text(note).foregroundStyle(Theme.dimmer)
        }
        .font(Theme.mono(13.5))
    }

    private func bullet(_ mark: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(mark).foregroundStyle(Theme.faint).frame(width: 18, alignment: .leading)
            Text(text).foregroundStyle(Theme.text)
        }
        .font(Theme.mono(13.5))
    }
}
