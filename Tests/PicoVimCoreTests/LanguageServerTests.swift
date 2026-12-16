import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// Go to Symbol, code actions and rename against an in-process language
/// server written in Lua, so the tests need no external server.
struct LanguageServerTests {
    /// Starts the stand-in server on greeter.lua and waits for it to attach.
    static let server = #"""
        local function R(a, b, c, d) return { start = { line = a, character = b }, ['end'] = { line = c, character = d } } end
        vim.fn.writefile({ 'local Greeter = {}', 'function Greeter.hello() end', 'return Greeter' }, 'greeter.lua')
        vim.fn.writefile({ 'local M = {}', 'function M.helper() end', 'function M.other() end', 'return M',
          'local é = Greeter.hello()' }, 'other.lua')
        vim.fn.writefile({ string.rep('-', 500) .. 'hello' .. string.rep('-', 200) }, 'long.lua')
        vim.cmd('edit greeter.lua')
        local function cmd(dispatchers)
          local closing = false
          local server = {}
          function server.request(method, params, callback)
            local uri = params and params.textDocument and params.textDocument.uri
            local other = vim.uri_from_fname(vim.fn.getcwd() .. '/other.lua')
            if method == 'initialize' then
              callback(nil, { capabilities = { documentSymbolProvider = true, workspaceSymbolProvider = true,
                codeActionProvider = true, renameProvider = true, referencesProvider = true,
                callHierarchyProvider = true } })
            elseif method == 'textDocument/references' then
              local here = params.textDocument.uri
              local long = vim.uri_from_fname(vim.fn.getcwd() .. '/long.lua')
              _G.reference_context = params.context and params.context.includeDeclaration
              callback(nil, {
                { uri = here, range = R(1, 17, 1, 22) }, { uri = here, range = R(1, 17, 1, 22) },
                { uri = other, range = R(4, 18, 4, 23) }, { uri = long, range = R(0, 500, 0, 505) },
              })
            elseif method == 'textDocument/prepareCallHierarchy' then
              callback(nil, { { name = 'hello', kind = 12, detail = 'function', uri = uri, range = R(1, 0, 1, 27),
                selectionRange = R(1, 17, 1, 22), data = { secret = 1 } } })
            elseif method == 'callHierarchy/incomingCalls' then
              if params.item.name ~= 'hello' then
                callback(nil, {})
              elseif not (params.item.data and params.item.data.secret == 1) then
                callback({ code = -32602, message = 'lost data' }, nil)
              else callback(nil, { { from = { name = 'caller', kind = 12, uri = other, range = R(4, 0, 4, 25),
                selectionRange = R(4, 6, 4, 7) }, fromRanges = { R(4, 18, 4, 23), R(4, 18, 4, 23) } } }) end
            elseif method == 'callHierarchy/outgoingCalls' then
              if params.item.name ~= 'hello' then
                callback({ code = -32601, message = 'method not found' }, nil)
              else callback(nil, { { to = { name = 'print', kind = 12, uri = params.item.uri, range = R(0, 0, 0, 5),
                selectionRange = R(0, 6, 0, 13) }, fromRanges = { R(1, 0, 1, 8) } } }) end
            elseif method == 'textDocument/documentSymbol' then
              callback(nil, { { name = 'Greeter', kind = 5, detail = 'table', range = R(0, 0, 2, 14), selectionRange = R(0, 6, 0, 13),
                children = { { name = 'hello', kind = 12, range = R(1, 0, 1, 27), selectionRange = R(1, 17, 1, 22) } } } })
            elseif method == 'workspace/symbol' then
              local all = {
                { name = 'helper', kind = 12, containerName = 'M', location = { uri = other, range = R(1, 11, 1, 17) } },
                { name = 'other', kind = 12, containerName = 'M', location = { uri = other, range = R(2, 11, 2, 16) } },
              }
              local found = {}
              for _, symbol in ipairs(all) do
                if symbol.name:find(params.query, 1, true) then found[#found + 1] = symbol end
              end
              callback(nil, found)
            elseif method == 'textDocument/codeAction' then
              callback(nil, {
                { title = 'Add a header', kind = 'quickfix', edit = { changes = { [uri] = { { range = R(0, 0, 0, 0), newText = '-- header\n' } } } } },
                { title = 'Do nothing', kind = 'refactor' },
              })
            elseif method == 'textDocument/rename' then
              local lines = vim.api.nvim_buf_get_lines(vim.uri_to_bufnr(uri), 0, -1, false)
              local row = 0
              for index, text in ipairs(lines) do if text:find('hello', 1, true) then row = index - 1 end end
              callback(nil, { changes = { [uri] = { { range = R(row, 17, row, 22), newText = params.newName } } } })
            else
              callback(nil, vim.NIL)
            end
            return true, 1
          end
          function server.notify(method) if method == 'exit' then closing = true end return true end
          function server.is_closing() return closing end
          function server.terminate() closing = true end
          return server
        end
        _G.attached = false
        vim.lsp.start({ name = 'stand-in', cmd = cmd, root_dir = vim.fn.getcwd(),
          on_attach = function() _G.attached = true end })
        vim.wait(2000, function() return _G.attached end)
        return _G.attached
        """#

    private func next(_ iterator: inout AsyncStream<EditorNotice>.Iterator) async -> EditorNotice? {
        let box = IteratorBox(iterator)
        let result = await withTaskGroup(of: EditorNotice?.self) { group in
            group.addTask { await box.next() }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        iterator = box.iterator
        return result
    }

    @Test func symbolsListTheOutlineAndTheWorkspaceAndJump() async throws {
        try await withEditor { editor in
            #expect(try await editor.documentSymbols().error.contains("No language server"))
            #expect(try await editor.lua(Self.server) == .bool(true))
            let outline = try await editor.documentSymbols()
            #expect(outline.error == "")
            #expect(outline.symbols.map(\.name) == ["Greeter", "hello"])
            #expect(outline.symbols.map(\.depth) == [0, 1])
            #expect(outline.symbols[1].container == "Greeter" && outline.symbols[1].kindName == "Function")
            #expect(outline.symbols[1].path == "greeter.lua" && outline.symbols[1].line == 1)
            #expect(try await editor.jump(to: outline.symbols[1]) == "")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(2), .int(17)]))

            let found = try await editor.workspaceSymbols("help")
            #expect(found.symbols.map(\.name) == ["helper"])
            #expect(found.symbols.first?.path == "other.lua" && found.symbols.first?.container == "M")
            #expect(try await editor.jump(to: try #require(found.symbols.first)) == "")
            #expect(
                try await editor.lua("return { vim.fn.expand('%:t'), vim.fn.line('.'), vim.fn.col('.') }")
                    == .array([.string("other.lua"), .int(2), .int(12)]))
            // <C-o> returns, because the jump was recorded.
            _ = try await editor.lua("vim.cmd('execute \"normal! \\\\<C-o>\"')")
            #expect(try await editor.lua("return vim.fn.expand('%:t')") == .string("greeter.lua"))
            #expect(try await editor.documentSymbols(limit: 1).truncated)
        }
    }

    @Test func codeActionsAndRenameUseNativePromptsAndNeovimsOwnLogic() async throws {
        try await withEditor { editor in
            #expect(try await editor.run(.codeAction).contains("No language server"))
            #expect(try await editor.lua(Self.server) == .bool(true))
            var notices = editor.notices.makeAsyncIterator()
            try await editor.watchPrompts(enabled: true)

            #expect(try await editor.run(.codeAction) == "")
            guard case .select(let menu)? = await next(&notices) else {
                Issue.record("no native code action menu")
                return
            }
            #expect(menu.kind == "codeaction")
            #expect(menu.items.count == 2 && menu.items[0].contains("Add a header"))
            try await editor.answerSelect(menu.id, index: 1)
            _ = try await editor.lua("vim.wait(1000, function() return vim.fn.getline(1) == '-- header' end)")
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("-- header"))

            // Dismissed: nothing happens, and the callback runs once with nil.
            #expect(try await editor.run(.codeAction) == "")
            guard case .select(let second)? = await next(&notices) else {
                Issue.record("no second menu")
                return
            }
            try await editor.answerSelect(second.id, index: nil)
            try await editor.answerSelect(second.id, index: 1)
            _ = try await editor.lua("vim.wait(200)")
            #expect(try await editor.lua("return vim.fn.getline(2)") == .string("local Greeter = {}"))

            _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, { 3, 18 })")
            #expect(try await editor.run(.rename) == "")
            guard case .input(let field)? = await next(&notices) else {
                Issue.record("no native rename field")
                return
            }
            #expect(field.text == "hello")
            try await editor.answerInput(field.id, text: "greet")
            _ = try await editor.lua("vim.wait(1000, function() return vim.fn.getline(3):find('greet') ~= nil end)")
            #expect(try await editor.lua("return vim.fn.getline(3)") == .string("function Greeter.greet() end"))

            try await editor.watchPrompts(enabled: false)
            #expect(
                try await editor.lua("return debug.getinfo(vim.ui.select, 'S').source:match('vim/ui%.lua$') ~= nil")
                    == .bool(true))
            #expect(
                try await editor.lua("return debug.getinfo(vim.ui.input, 'S').source:match('vim/ui%.lua$') ~= nil")
                    == .bool(true))
        }
    }

    @Test func referencesAreGroupedWithTheirLineTextInEachClientsEncoding() async throws {
        try await withEditor { editor in
            #expect(try await editor.references().error.contains("No language server"))
            #expect(try await editor.lua(Self.server) == .bool(true))
            _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, { 2, 18 })")
            let result = try await editor.references()
            #expect(result.error == "" && result.name == "hello")
            #expect(try await editor.lua("return _G.reference_context") == .bool(true))
            // The duplicate is dropped; the current file comes first, then by path.
            #expect(result.references.map(\.match.path) == ["greeter.lua", "long.lua", "other.lua"])
            let here = result.references[0].match
            #expect(here.line == 2 && here.column == 18 && here.text == "function Greeter.hello() end")
            #expect(here.range == 17..<22)
            // other.lua is not loaded: its text comes from disk, and the UTF-16
            // position after "é" becomes the right byte column.
            let other = result.references[2].match
            #expect(other.text == "local é = Greeter.hello()" && other.column == 20 && other.range == 19..<24)
            // A 705-byte line keeps a window around the match.
            let long = result.references[1].match
            #expect(long.column == 501 && long.text.utf8.count == 325 && long.range == 120..<125)
            #expect(try await editor.references(limit: 2).truncated)
            #expect(try await editor.jump(to: result.references[2]) == "")
            #expect(
                try await editor.lua("return { vim.fn.expand('%:t'), vim.fn.line('.'), vim.fn.col('.') }")
                    == .array([.string("other.lua"), .int(5), .int(20)]))
        }
    }

    @Test func callHierarchyExpandsBothWaysAndKeepsTheServersItems() async throws {
        try await withEditor { editor in
            #expect(try await editor.prepareCalls().error.contains("No language server"))
            #expect(try await editor.lua(Self.server) == .bool(true))
            _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, { 2, 18 })")
            let roots = try await editor.prepareCalls()
            #expect(roots.error == "")
            let root = try #require(roots.nodes.first)
            #expect(root.name == "hello" && root.kindName == "Function" && root.site == nil)
            #expect(root.definition.match.path == "greeter.lua" && root.definition.match.line == 2)

            // The item goes back with its data field, or the stand-in refuses it.
            let incoming = try await editor.calls(.incoming, of: root.id)
            #expect(incoming.error == "")
            let caller = try #require(incoming.nodes.first)
            #expect(caller.name == "caller" && caller.calls == 2)
            #expect(caller.definition.match.path == "other.lua")
            let site = try #require(caller.site)
            #expect(site.match.path == "other.lua" && site.match.line == 5 && site.match.column == 20)
            let none = try await editor.calls(.incoming, of: caller.id)
            #expect(none.nodes.isEmpty && none.error == "")

            // Outgoing call sites are in the function being expanded.
            let outgoing = try await editor.calls(.outgoing, of: root.id)
            let callee = try #require(outgoing.nodes.first)
            #expect(callee.name == "print" && callee.calls == 1)
            #expect(callee.site?.match.path == "greeter.lua" && callee.site?.match.line == 2)

            // A server without outgoing calls for an item says so plainly.
            let unsupported = try await editor.calls(.outgoing, of: callee.id).error
            #expect(unsupported == "stand-in does not list callees", "\(unsupported)")
            #expect(try await editor.calls(.incoming, of: 999).error.contains("out of date"))
            #expect(try await editor.jump(to: site) == "")
            #expect(
                try await editor.lua("return { vim.fn.expand('%:t'), vim.fn.line('.'), vim.fn.col('.') }")
                    == .array([.string("other.lua"), .int(5), .int(20)]))
        }
    }

    @Test func aConfiguredPickerKeepsItsPlace() async throws {
        try await withEditor { editor in
            _ = try await editor.lua("_G.mine = function() end vim.ui.select = _G.mine")
            try await editor.watchPrompts(enabled: true)
            #expect(try await editor.lua("return vim.ui.select == _G.mine") == .bool(true))
            #expect(
                try await editor.lua("return debug.getinfo(vim.ui.input, 'S').source:match('vim/ui%.lua$') == nil")
                    == .bool(true))
            try await editor.watchPrompts(enabled: false)
            #expect(try await editor.lua("return vim.ui.select == _G.mine") == .bool(true))
        }
    }
}
