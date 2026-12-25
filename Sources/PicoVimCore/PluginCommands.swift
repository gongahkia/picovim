/// A PicoVim panel that a plugin's command can open in place of its own.
package enum NativePanel: String, Sendable, CaseIterable {
    case undoHistory
    case sourceControl
}

extension NeovimSession {
    /// While `enabled`, `:UndotreeToggle` and a bare `:Git` or `:G` open
    /// PicoVim's panel, so the user's own keys for them do too. With
    /// arguments, `:Git` stays fugitive's. Disabling puts the plugins'
    /// commands back.
    package func watchPluginCommands(_ panels: Set<NativePanel>) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.pluginCommandScript),
                .array([.int(capabilities.channel), .array(panels.map { .string($0.rawValue) })]),
            ])
    }

    private static let pluginCommandScript = #"""
        local channel, panels = ...
        local api = vim.api
        local key = '__picovim_commands_' .. channel
        if _G[key] then _G[key]() end
        _G[key] = nil
        if #panels == 0 then return end

        local originals = {}
        local wanted = {}
        for _, panel in ipairs(panels) do
          if panel == 'undoHistory' then wanted.UndotreeToggle = panel end
          if panel == 'sourceControl' then wanted.Git, wanted.G = panel, panel end
        end
        local own = 'Opens in PicoVim'
        -- Neovim 0.12 has a field for the description that older ones put in the definition.
        local function ours(command) return command.desc == own or command.definition == own end

        -- The plugin's own definition, as `:command` takes it. nil for a Lua
        -- command, which cannot be put back, such as lazy.nvim's stand-in.
        local function definition(command)
          if command.callback or command.definition == '' or command.definition:find('<SID>', 1, true)
            or command.definition:find('s:', 1, true) then return end
          local parts = { 'command!' }
          if command.bang then parts[#parts + 1] = '-bang' end
          if command.bar then parts[#parts + 1] = '-bar' end
          if command.register then parts[#parts + 1] = '-register' end
          if command.nargs ~= '0' then parts[#parts + 1] = '-nargs=' .. command.nargs end
          if command.range then
            parts[#parts + 1] = command.range == '.' and '-range' or '-range=' .. command.range
          end
          if command.complete then
            parts[#parts + 1] = '-complete=' .. command.complete
              .. (command.complete_arg and ',' .. command.complete_arg or '')
          end
          return parts
        end

        local function wrap()
          local commands = api.nvim_get_commands({})
          for name, panel in pairs(wanted) do
            local command = commands[name]
            local parts = command and not ours(command) and definition(command)
            if parts then
              local hidden = 'PicoVimOriginal' .. name
              vim.cmd(table.concat(parts, ' ') .. ' ' .. hidden .. ' ' .. command.definition)
              originals[name] = table.concat(parts, ' ') .. ' ' .. name .. ' ' .. command.definition
              api.nvim_create_user_command(name, function(call)
                if call.args == '' and not call.bang and call.range == 0 then
                  return vim.rpcnotify(channel, 'picovim_open', { panel = panel })
                end
                local run = { cmd = hidden, bang = call.bang or nil, mods = call.smods }
                if call.args ~= '' then run.args = { call.args } end
                if call.range == 1 then run.range = { call.line2 } end
                if call.range == 2 then run.range = { call.line1, call.line2 } end
                vim.cmd(run)
              end, {
                force = true, desc = own, bang = command.bang, bar = command.bar,
                nargs = tonumber(command.nargs) or command.nargs, range = command.range and tonumber(command.range) or command.range and true or nil,
                complete = command.complete_arg and command.complete .. ',' .. command.complete_arg or command.complete,
              })
            end
          end
        end

        local group = api.nvim_create_augroup('PicoVimCommands' .. channel, { clear = true })
        api.nvim_create_autocmd('User', { group = group, pattern = 'LazyLoad', callback = vim.schedule_wrap(wrap) })
        api.nvim_create_autocmd('VimEnter', { group = group, callback = vim.schedule_wrap(wrap) })
        wrap()
        _G[key] = function()
          pcall(api.nvim_del_augroup_by_id, group)
          local commands = api.nvim_get_commands({})
          for name, original in pairs(originals) do
            if commands[name] and ours(commands[name]) then vim.cmd(original) end
            pcall(api.nvim_del_user_command, 'PicoVimOriginal' .. name)
          end
        end
        """#
}
