/// One `:help` topic.
package struct HelpTopic: Sendable, Equatable {
    package let tag: String
    /// The help file it is in, such as `quickfix.txt`.
    package let file: String

    package init(tag: String, file: String) {
        self.tag = tag
        self.file = file
    }
}

extension NeovimSession {
    /// Every help topic on 'runtimepath', Neovim's and the plugins'.
    package func helpTopics() async throws -> [HelpTopic] {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    #"""
                    local tags, files, seen = {}, {}, {}
                    for _, path in ipairs(vim.api.nvim_get_runtime_file('doc/tags', true)) do
                      local file = io.open(path)
                      if file then
                        for line in file:lines() do
                          local tag, name = line:match('^([^\t]+)\t([^\t]+)')
                          if tag and tag:sub(1, 1) ~= '!' and not seen[tag] then
                            seen[tag] = true
                            tags[#tags + 1], files[#files + 1] = tag, name
                          end
                        end
                        file:close()
                      end
                    end
                    return { tags, files }
                    """#),
                .array([]),
            ])
        guard case .array(let lists) = reply, lists.count == 2, case .array(let tags) = lists[0],
            case .array(let files) = lists[1], tags.count == files.count
        else { throw NeovimError.malformed("help topics") }
        let topics = zip(tags, files).compactMap { tag, file -> (key: String, topic: HelpTopic)? in
            guard case .string(let tag) = tag, case .string(let file) = file else { return nil }
            return (tag.lowercased(), HelpTopic(tag: tag, file: file))
        }
        // Of two that differ only in case, `quickfix` before `Quickfix`.
        return topics.sorted { $0.key == $1.key ? $0.topic.tag > $1.topic.tag : $0.key < $1.key }.map(\.topic)
    }

    /// Opens a topic with `:help`, or `:vertical help`. Neovim's error, or empty.
    package func help(_ tag: String, beside: Bool) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local tag, beside = ...
                    if vim.api.nvim_win_get_config(0).relative ~= '' then pcall(vim.cmd, 'wincmd p') end
                    local ok, err = pcall(vim.cmd.help, { args = { tag }, mods = { vertical = beside } })
                    if ok then return '' end
                    return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
                    """),
                .array([.string(tag), .bool(beside)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }
}
