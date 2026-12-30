import AppKit
import MossMailCore
import SwiftTerm
import SwiftUI

/// One isolated Neovim for a draft body (DESIGN.md §12): no plugins, no
/// shada/swap/undo files, clipboard `unnamedplus`. The text opens hard-wrapped at the wrap width and is joined back
/// when it is read (`DraftWrap`). Scratch files live in the app's temporary folder on the internal disk and hold only
/// the open text; the app writes the result to the data folder. Draft text is data, never Ex/Lua code.
final class VimSession {
    /// The Neovim inside the app; one the person has installed is never used.
    static let executable = Bundle.main.bundlePath + "/Contents/Resources/nvim/bin/nvim"
    let directory: URL
    let socket: String
    let width: Int
    let joinOnSave: Bool
    private(set) var closed = false
    /// `:w` (and `:wq`, `ZZ`) in the editor.
    var onSave: (() -> Void)?
    /// `:wq`, `:q!` (or `:q` with nothing unsaved), `ZZ`, `ZQ`: Vim closes and the plain editor comes back.
    var onQuit: (() -> Void)?
    var terminateEditor: (() -> Void)?
    var focusEditor: (() -> Void)?
    private var watcher: DispatchSourceFileSystemObject?

    var arguments: [String] {
        ["--noplugin", "-n", "-i", "NONE", "--listen", socket, "-u", directory.appendingPathComponent("editor.lua").path]
    }

    init(text: String, width: Int, wrapOnOpen: Bool, joinOnSave: Bool) throws {
        self.width = width
        self.joinOnSave = joinOnSave
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mossmail-vim-" + UUID().uuidString)
        // A Unix socket path must stay short.
        socket = "/tmp/mmv-" + UUID().uuidString.prefix(12) + ".sock"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let opened = wrapOnOpen ? DraftWrap.wrap(text, width: width) : text
        try JSONSerialization.data(withJSONObject: opened.components(separatedBy: "\n"))
            .write(to: directory.appendingPathComponent("draft.json"), options: .atomic)
        try Self.config.write(to: directory.appendingPathComponent("editor.lua"), atomically: true, encoding: .utf8)
        watchSignals()
    }

    var environment: [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["MOSSMAIL_VIM_DIR"] = directory.path
        env["MOSSMAIL_VIM_WIDTH"] = "\(width)"
        env["MOSSMAIL_VIM_JOIN"] = joinOnSave ? "1" : "0"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        // The person's own Neovim setup stays out: its settings, plugins and parsers are looked for in these folders.
        for key in ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_DIRS", "XDG_DATA_DIRS"] {
            env[key] = directory.path
        }
        for key in ["NVIM", "NVIM_APPNAME", "VIM", "VIMRUNTIME", "VIMINIT", "EXINIT"] { env.removeValue(forKey: key) }
        return env.map { "\($0.key)=\($0.value)" }
    }

    /// The text to store: the live buffer (unsaved edits too), joined when join on save is on.
    func readText() async throws -> String {
        let executable = Self.executable, socket = socket
        let data = try await Task.detached {
            try Self.remote(executable: executable, socket: socket,
                            expression: "json_encode(getbufline(g:mossmail_buffer, 1, '$'))")
        }.value
        guard !closed else { throw CancellationError() }
        guard let lines = try? JSONDecoder().decode([String].self, from: data) else { throw EditorError.unreadable }
        let text = lines.joined(separator: "\n")
        return joinOnSave ? DraftWrap.join(text, width: width) : DraftWrap.trimMarks(text)
    }

    /// The last snapshot on disk, for an editor that is not answering.
    func savedText() -> String? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("draft.json")),
              let lines = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        let text = lines.joined(separator: "\n")
        return joinOnSave ? DraftWrap.join(text, width: width) : DraftWrap.trimMarks(text)
    }

    /// Replaces the buffer (someone else changed the draft and the user chose to reload).
    func replace(with text: String, wrap: Bool) async throws {
        let lines = (wrap ? DraftWrap.wrap(text, width: width) : text).components(separatedBy: "\n")
        try JSONSerialization.data(withJSONObject: lines).write(to: directory.appendingPathComponent("reload.json"), options: .atomic)
        let executable = Self.executable, socket = socket
        _ = try await Task.detached {
            try Self.remote(executable: executable, socket: socket, expression: "luaeval('MossMailReload()')")
        }.value
    }

    enum EditorError: Error, CustomStringConvertible {
        case unreadable
        case notResponding
        var description: String {
            switch self {
            case .unreadable: return "could not read the editor buffer"
            case .notResponding: return "the editor is not responding"
            }
        }
    }

    /// `signal-<n>` files written by editor.lua: `save` or `quit`.
    private func watchSignals() {
        let fd = Darwin.open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.readSignals() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    private func readSignals() {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix("signal-") }.sorted()
        for name in names {
            let url = directory.appendingPathComponent(name)
            let kind = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            try? fm.removeItem(at: url)
            switch kind {
            case "save": onSave?()
            case "quit": onQuit?()
            default: break
            }
        }
    }

    /// Runs off the main thread; a hung editor times out after 4 s.
    static func remote(executable: String, socket: String, expression: String) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--server", socket, "--remote-expr", expression]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationStatus == 0 else { throw EditorError.notResponding }
        return data
    }

    func close() {
        guard !closed else { return }
        closed = true
        onSave = nil
        onQuit = nil
        watcher?.cancel()
        watcher = nil
        terminateEditor?()
        terminateEditor = nil
        focusEditor = nil
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(atPath: socket)
    }

    deinit { close() }

    /// At launch: scratch folders and sockets left by editors of an app that was stopped (no editor is open yet).
    static func removeLeftovers() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] where name.hasPrefix("mossmail-vim-") {
            try? fm.removeItem(at: tmp.appendingPathComponent(name))
        }
        for name in (try? fm.contentsOfDirectory(atPath: "/tmp")) ?? [] where name.hasPrefix("mmv-") && name.hasSuffix(".sock") {
            try? fm.removeItem(atPath: "/tmp/" + name)
        }
    }

    // Paths and numbers come from the environment, never from text interpolated into Lua.
    static let config = #"""
    local root = vim.env.MOSSMAIL_VIM_DIR
    local width = tonumber(vim.env.MOSSMAIL_VIM_WIDTH) or 72
    vim.opt.shadafile = 'NONE'
    vim.opt.swapfile = false
    vim.opt.undofile = false
    vim.opt.clipboard = 'unnamedplus'
    vim.opt.mouse = 'a'
    vim.opt.wrap = true
    vim.opt.linebreak = true
    vim.opt.number = true
    vim.opt.termguicolors = true
    vim.opt.background = 'dark'
    vim.opt.laststatus = 2
    vim.opt.showmode = false
    vim.opt.hidden = true
    vim.opt.modeline = false
    vim.opt.autoread = false
    vim.opt.timeoutlen = 500
    -- The wrap width is shown as a dashed line (┊ at that column), not a coloured column.
    vim.opt.colorcolumn = ''
    vim.opt.fillchars = 'eob: '
    local hl = function(name, spec) vim.api.nvim_set_hl(0, name, spec) end
    hl('Normal', {fg = '#D8D4C4', bg = 'NONE'})
    hl('NormalNC', {fg = '#D8D4C4', bg = 'NONE'})
    hl('LineNr', {fg = '#6F6C5D'})
    hl('CursorLineNr', {fg = '#FFB547'})
    hl('EndOfBuffer', {fg = '#3A3B33'})
    hl('NonText', {fg = '#3A3B33'})
    hl('ColorColumn', {bg = '#13140E'})
    hl('MossMailGuide', {fg = '#6F6C5D'})
    hl('Visual', {bg = '#2B2C24'})
    hl('Search', {fg = '#0A0B09', bg = '#FFB547'})
    hl('IncSearch', {fg = '#0A0B09', bg = '#FFB547'})
    hl('StatusLine', {fg = '#D8D4C4', bg = '#15160F'})
    hl('StatusLineNC', {fg = '#8F8B78', bg = '#15160F'})
    hl('MossMailMode', {fg = '#0A0B09', bg = '#9BD36A', bold = true})
    hl('MossMailInsert', {fg = '#0A0B09', bg = '#FFB547', bold = true})
    hl('MossMailDim', {fg = '#8F8B78', bg = '#15160F'})
    hl('markdownCode', {fg = '#9CC7EE'})
    hl('markdownCodeBlock', {fg = '#9CC7EE'})
    hl('markdownCodeDelimiter', {fg = '#8F8B78'})
    hl('MsgArea', {fg = '#A9A592'})
    hl('WarningMsg', {fg = '#FFB547'})
    hl('ErrorMsg', {fg = '#FF7A6E'})
    hl('Pmenu', {fg = '#D8D4C4', bg = '#1F2015'})
    hl('PmenuSel', {fg = '#0A0B09', bg = '#FFB547'})
    local names = {n = 'NORMAL', i = 'INSERT', v = 'VISUAL', V = 'V-LINE', ['\22'] = 'V-BLOCK', c = 'COMMAND', R = 'REPLACE', s = 'SELECT'}
    _G.MossMailMode = function()
      local m = vim.api.nvim_get_mode().mode:sub(1, 1)
      return names[m] or m
    end
    _G.MossMailModeHl = function()
      local m = vim.api.nvim_get_mode().mode:sub(1, 1)
      return (m == 'i' or m == 'R') and '%#MossMailInsert#' or '%#MossMailMode#'
    end
    local join = vim.env.MOSSMAIL_VIM_JOIN == '1' and 'join on save' or 'line breaks kept'
    vim.opt.statusline = '%{%v:lua.MossMailModeHl()%} %{v:lua.MossMailMode()} %#StatusLine# draft.md %#MossMailDim# wrapped '
      .. width .. '  ' .. join .. '%=:wq save and return  :q! discard   %l:%c '
    local b = vim.api.nvim_get_current_buf()
    vim.g.mossmail_buffer = b
    vim.api.nvim_buf_set_name(b, 'draft.md')
    -- acwrite: :w runs the BufWriteCmd below (a nofile buffer refuses :w with E382).
    vim.bo[b].buftype = 'acwrite'
    vim.bo[b].bufhidden = 'hide'
    vim.bo[b].syntax = 'markdown'
    vim.bo[b].textwidth = width
    -- Drawn on each line that ends before the width (a longer line's text would be covered by it).
    local guide = vim.api.nvim_create_namespace('mossmail_wrap_guide')
    vim.api.nvim_set_decoration_provider(guide, {
      on_win = function(_, _, buf) return buf == b end,
      on_line = function(_, _, buf, row)
        local text = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
        if vim.fn.strdisplaywidth(text) <= width then
          vim.api.nvim_buf_set_extmark(buf, guide, row, 0,
            {virt_text = {{'┊', 'MossMailGuide'}}, virt_text_win_col = width, ephemeral = true})
        end
      end,
    })
    -- Below the last line the guide goes on to the bottom of the window (virtual lines; no text there).
    local filler = vim.api.nvim_create_namespace('mossmail_wrap_filler')
    local filler_id
    local function fill_guide()
      if not vim.api.nvim_buf_is_valid(b) then return end
      local win = vim.fn.bufwinid(b)
      if win == -1 then return end
      local count = vim.api.nvim_buf_line_count(b)
      local rows = vim.api.nvim_win_get_height(win) - count
      local lines = {}
      for i = 1, math.max(0, rows) do lines[i] = {{string.rep(' ', width) .. '┊', 'MossMailGuide'}} end
      filler_id = vim.api.nvim_buf_set_extmark(b, filler, count - 1, 0, {id = filler_id, virt_lines = lines})
    end
    vim.api.nvim_create_autocmd({'TextChanged', 'TextChangedI', 'VimResized', 'WinResized', 'BufWinEnter', 'VimEnter'},
      {callback = function() vim.schedule(fill_guide) end})
    -- No t / c: no hard breaks while typing; gq wraps at the width. m/B: CJK; n: list items hang. w: a wrap break
    -- keeps a trailing space (the mark the app joins on save); a line ended with ↩ has none and stays.
    vim.bo[b].formatoptions = 'qjmBnw'
    vim.bo[b].formatlistpat = [[^\s*\(\d\+[\]:.)}\t ]\|[-*+]\s\)\s*]]
    local function lines_from(file)
      return vim.json.decode(table.concat(vim.fn.readfile(root .. '/' .. file), '\n'))
    end
    vim.api.nvim_buf_set_lines(b, 0, -1, false, lines_from('draft.json'))
    vim.bo[b].modified = false
    -- A scratch buffer never sets 'modified': unsaved changes are edits since the last load or write.
    local clean_tick = vim.b[b].changedtick
    local function unsaved() return vim.b[b].changedtick ~= clean_tick end
    vim.api.nvim_win_set_cursor(0, {1, 0})
    local function snapshot()
      if vim.api.nvim_buf_is_valid(b) then
        vim.fn.writefile({vim.json.encode(vim.api.nvim_buf_get_lines(b, 0, -1, false))}, root .. '/draft.json')
      end
    end
    local count = 0
    local function signal(kind)
      count = count + 1
      vim.fn.writefile({kind}, root .. '/signal-' .. string.format('%06d', count))
    end
    vim.api.nvim_create_autocmd({'TextChanged', 'TextChangedI', 'VimLeavePre'}, {callback = snapshot})
    _G.MossMailReload = function()
      vim.api.nvim_buf_set_lines(b, 0, -1, false, lines_from('reload.json'))
      vim.bo[b].modified = false
      clean_tick = vim.b[b].changedtick
      snapshot()
      return 'ok'
    end
    local function save()
      snapshot()
      vim.bo[b].modified = false
      clean_tick = vim.b[b].changedtick
      signal('save')
    end
    vim.api.nvim_create_autocmd('BufWriteCmd', {buffer = b, callback = function()
      save()
      vim.api.nvim_echo({{'saved to the draft', 'MsgArea'}}, false, {})
    end})
    vim.keymap.set('n', 'ZZ', function() save(); signal('quit') end)
    vim.keymap.set('n', 'ZQ', function() signal('quit') end)
    local quits = {quit = true, qall = true, cquit = true, close = true}
    local writequits = {wq = true, wqall = true, exit = true, xall = true, xit = true}
    vim.api.nvim_create_autocmd('CmdlineLeave', {pattern = ':', callback = function()
      if vim.v.event.abort then return end
      local ok, command = pcall(vim.api.nvim_parse_cmd, vim.fn.getcmdline(), {})
      if not ok then return end
      if writequits[command.cmd] then
        vim.v.event.abort = true
        save()
        signal('quit')
      elseif quits[command.cmd] then
        vim.v.event.abort = true
        if unsaved() and not command.bang then
          -- As Vim does: unsaved changes need :wq (keep them) or :q! (drop them).
          vim.schedule(function()
            vim.api.nvim_echo({{'E37: No write since last change · :wq saves them · :q! discards them', 'ErrorMsg'}}, false, {})
          end)
        else
          signal('quit')
        end
      end
    end})
    """#
}

/// The terminal that shows the editor (SwiftTerm), in the app's palette and font.
final class VimTerminalView: LocalProcessTerminalView {
    var session: VimSession?

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        guard let session, !session.closed else { return }
        // A forced exit restarts the editor from its last snapshot; nothing is lost or sent.
        DispatchQueue.main.async { [weak self, weak session] in
            guard let self, let session, !session.closed else { return }
            self.start(session)
        }
    }

    func start(_ session: VimSession) {
        startProcess(executable: VimSession.executable, args: session.arguments, environment: session.environment,
                     currentDirectory: session.directory.path)
    }
}

struct VimEditorView: NSViewRepresentable {
    let session: VimSession
    var focusOnAppear = true

    func makeNSView(context: Context) -> VimTerminalView {
        let view = VimTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 420))
        view.session = session
        view.font = NSFont(name: "IBMPlexMono", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.nativeBackgroundColor = NSColor(red: 0x0A / 255, green: 0x0B / 255, blue: 0x09 / 255, alpha: 1)
        view.nativeForegroundColor = NSColor(red: 0xD8 / 255, green: 0xD4 / 255, blue: 0xC4 / 255, alpha: 1)
        view.caretColor = NSColor(red: 1, green: 0xB5 / 255, blue: 0x47 / 255, alpha: 1)
        view.allowMouseReporting = true
        view.optionAsMetaKey = false
        session.terminateEditor = { [weak view] in view?.terminate() }
        session.focusEditor = { [weak view] in
            guard let view, let window = view.window else { return }
            window.makeFirstResponder(view)
        }
        view.start(session)
        if focusOnAppear { DispatchQueue.main.async { [weak session] in session?.focusEditor?() } }
        return view
    }

    func updateNSView(_ view: VimTerminalView, context: Context) {}
}
