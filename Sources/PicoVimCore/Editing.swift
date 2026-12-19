import Foundation

/// Native menu actions. Only Neovim reads or changes editable content.
package enum EditCommand: Sendable {
    case paste(String)
    case selectAll, undo, redo, save, new
    case open(String)
    /// A file at a 1-based line and column, as a `picovim://` link asks.
    case openAt(String, line: Int, column: Int)
    /// A new unnamed buffer holding this text, as the Services menu asks.
    case newBuffer(String)
}

package struct VisualSelection: Sendable {
    package let text: String
    fileprivate let identity: Value
}

extension NeovimSession {
    // A paste is one operation, even for a large multiline clipboard. Never
    // feed it to the notation parser or interpolate a filename into Ex.
    package func edit(_ command: EditCommand) async throws {
        let action: String
        var argument = ""
        switch command {
        case .paste(let text):
            guard !text.isEmpty else { return }
            guard text.utf8.count <= 32 * 1024 * 1024 else {
                throw NeovimError.incompatible("Clipboard text exceeds 32 MiB")
            }
            action = "paste"
            argument = text
        case .open(let path):
            guard path.hasPrefix("/"), !path.contains("\0") else {
                throw NeovimError.incompatible("Open requires an absolute file path")
            }
            action = "open"
            argument = path
        case .openAt(let path, let line, let column):
            guard path.hasPrefix("/"), !path.contains("\0") else {
                throw NeovimError.incompatible("Open requires an absolute file path")
            }
            try await edit(.open(path))
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        "local l, c = ...; pcall(vim.api.nvim_win_set_cursor, 0, "
                            + "{ math.min(l, vim.api.nvim_buf_line_count(0)), math.max(0, c - 1) })"),
                    .array([.int(line), .int(column)]),
                ])
            return
        case .newBuffer(let text):
            guard text.utf8.count <= 32 * 1024 * 1024 else {
                throw NeovimError.incompatible("Text exceeds 32 MiB")
            }
            action = "newBuffer"
            argument = text
        case .selectAll: action = "selectAll"
        case .undo: action = "undo"
        case .redo: action = "redo"
        case .save: action = "write"
        case .new: action = "enew"
        }
        try await rpc.call("nvim_exec_lua", [.string(Self.editScript), .array([.string(action), .string(argument)])])
    }

    private static let editScript = #"""
        local op, arg = ...
        local api, bo = vim.api, vim.bo
        local mode = api.nvim_get_mode().mode
        local cmdline = vim.fn.getcmdtype() ~= ''
        local terminal = bo.buftype == 'terminal'
        local safe = not mode:match('^no') and mode:match('^[nivVsSR\22\19]')
        if op == 'paste' then
          assert(cmdline or safe or mode == 't', 'Cannot paste in this mode')
          if not cmdline and not terminal then
            assert(bo.modifiable and not bo.readonly, 'Cannot paste into a read-only buffer')
          end
          assert(api.nvim_paste(arg, true, -1), 'Paste cancelled by Neovim')
          return
        end
        assert(safe and not cmdline and mode ~= 'nt', 'Return to the editor first')
        if op == 'selectAll' then
          -- :normal restores Insert on return from a nested RPC. Queue an
          -- unmapped selection in Neovim's own input loop instead.
          api.nvim_feedkeys(string.char(27) .. 'ggVG', 'n', false)
        elseif op == 'open' then
          api.nvim_cmd({cmd='edit', args={arg}, mods={silent=true}, magic={file=false,bar=false}}, {})
        elseif op == 'newBuffer' then
          api.nvim_command('silent enew')
          api.nvim_buf_set_lines(0, 0, -1, false, vim.split(arg, '\n', { plain = true }))
        elseif op == 'enew' then
          api.nvim_command('silent enew')
        else
          assert(not terminal and not bo.readonly and bo.modifiable, 'Buffer is read-only')
          api.nvim_command('silent ' .. op)
        end
        """#

    package func selection(cutting: Bool) async throws -> VisualSelection {
        let value = try await rpc.call("nvim_exec_lua", [.string(Self.selectionScript), .array([.bool(cutting)])])
        let parts = try value.elements(2)
        return try VisualSelection(text: parts[0].text, identity: parts[1])
    }

    /// A slow pasteboard owner may let timers change the selection in between.
    package func cut(_ selection: VisualSelection) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.selectionScript), .array([.bool(true), selection.identity, .string(selection.text)])])
    }

    private static let selectionScript = #"""
        local cutting, expected, original = ...
        local api, fn = vim.api, vim.fn
        local mode = fn.mode()
        local kind = ({s='v', S='V', ['\19']='\22'})[mode] or mode
        assert(kind == 'v' or kind == 'V' or kind == '\22', 'Select text in Visual mode first')
        if cutting then
          assert(vim.bo.modifiable and not vim.bo.readonly, 'Cannot cut from a read-only buffer')
        end
        local start, finish = fn.getpos('v'), fn.getpos('.')
        local lines = fn.getregion(start, finish, {type=kind})
        -- Leave room for the identity and RPC envelope below the decoder's
        -- 16 MiB limit. A refusal must not tear down the editor connection.
        local bytes = math.max(0, #lines - 1) + (kind == 'V' and 1 or 0)
        for _, line in ipairs(lines) do
          bytes = bytes + #line
          assert(bytes <= 15 * 1024 * 1024, 'Selection exceeds 15 MiB. Copy a smaller region.')
        end
        local text = table.concat(lines, '\n') .. (kind == 'V' and '\n' or '')
        local id = {api.nvim_get_current_win(), api.nvim_get_current_buf(), vim.b.changedtick, mode, start, finish}
        if not expected then return {text, id} end
        assert(vim.deep_equal(id, expected) and text == original, 'Selection changed before Cut')
        if mode ~= kind then api.nvim_command('silent normal! ' .. string.char(7)) end
        api.nvim_command('silent normal! "_d')
        """#
}
