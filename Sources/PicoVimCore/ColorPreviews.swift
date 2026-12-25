/// A colour written in a buffer and shown on screen: a hex colour anywhere,
/// or a CSS colour name in CSS-like files.
package struct ColorSwatch: Equatable, Sendable {
    package let window: Int
    package let buffer: Int
    /// 1-based line, 0-based byte column and byte length in the buffer.
    package let line: Int
    package let byteColumn: Int
    package let text: String
    /// Where its first character is on screen, 0-based, and how many cells
    /// of that screen row it covers.
    package let row: Int
    package let column: Int
    package let width: Int

    package init(
        window: Int, buffer: Int, line: Int, byteColumn: Int, text: String, row: Int, column: Int, width: Int
    ) {
        self.window = window
        self.buffer = buffer
        self.line = line
        self.byteColumn = byteColumn
        self.text = text
        self.row = row
        self.column = column
        self.width = width
    }

    /// The colour as 0xRRGGBB, or nil if the text is not one.
    package var rgb: Int? { Self.parse(text)?.rgb }
    /// Its opacity, 0...1; 1 when the text gives none.
    package var alpha: Double { Self.parse(text)?.alpha ?? 1 }
    /// Whether the text carries an alpha channel (#rgba or #rrggbbaa).
    package var hasAlpha: Bool { text.hasPrefix("#") && (text.count == 5 || text.count == 9) }

    package static func parse(_ text: String) -> (rgb: Int, alpha: Double)? {
        if let named = CSSColors.names[text.lowercased()] { return (named, 1) }
        guard text.hasPrefix("#") else { return nil }
        let digits = Array(text.dropFirst())
        guard [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        let full: [Character] = digits.count <= 4 ? digits.flatMap { [$0, $0] } : digits
        guard let value = Int(String(full.prefix(6)), radix: 16) else { return nil }
        let alpha = full.count == 8 ? Double(Int(String(full.suffix(2)), radix: 16) ?? 255) / 255 : 1
        return (value, alpha)
    }

    /// `rgb` and `alpha` written in this swatch's own style: #rgb grows to
    /// #rrggbb, alpha is kept only where the text had it, the original's
    /// letter case is kept, and a colour name becomes lowercase hex.
    package func replacement(rgb: Int, alpha: Double) -> String {
        var hex = String(format: "%06x", rgb & 0xFF_FFFF)
        if hasAlpha { hex += String(format: "%02x", Int((min(max(alpha, 0), 1) * 255).rounded())) }
        let upper = text.hasPrefix("#") && text.contains { $0.isUppercase }
        return "#" + (upper ? hex.uppercased() : hex)
    }
}

package struct ColorSnapshot: Equatable, Sendable {
    package let swatches: [ColorSwatch]
    /// Rectangles floats and the completion menu cover, where no swatch is drawn.
    package let covers: [IndentGuides.Cover]

    package init(swatches: [ColorSwatch] = [], covers: [IndentGuides.Cover] = []) {
        self.swatches = swatches
        self.covers = covers
    }

    init(_ info: [String: Value]) {
        var swatches: [ColorSwatch] = []
        if case .array(let items)? = info["swatches"] {
            for item in items.prefix(500) {
                guard case .array(let parts) = item, parts.count == 8, case .int(let window) = parts[0],
                    case .int(let buffer) = parts[1], case .int(let line) = parts[2],
                    case .int(let byteColumn) = parts[3], case .string(let text) = parts[4],
                    case .int(let row) = parts[5], case .int(let column) = parts[6], case .int(let width) = parts[7],
                    row >= 0, column >= 0, width > 0, ColorSwatch.parse(text) != nil
                else { continue }
                swatches.append(
                    ColorSwatch(
                        window: Int(clamping: window), buffer: Int(clamping: buffer), line: Int(clamping: line),
                        byteColumn: Int(clamping: byteColumn), text: text, row: Int(clamping: row),
                        column: Int(clamping: column), width: Int(clamping: width)))
            }
        }
        self.init(swatches: swatches, covers: IndentGuides(["covers": info["covers"] ?? .null]).covers)
    }
}

extension NeovimSession {
    /// Sends `picovim_colors` while `enabled`: every hex colour (#rgb, #rgba,
    /// #rrggbb, #rrggbbaa) on the visible lines of ordinary windows, and CSS
    /// colour names in CSS-like filetypes, with where each is on screen; and
    /// the rectangles floats cover. Sent soon after a scroll, edit, resize or
    /// fold change, and only when it differs. nvim-colorizer and
    /// mini.hipatterns, when loaded, keep the job.
    package func watchColors(enabled: Bool) async throws {
        let names = Value.array(CSSColors.names.keys.sorted().map { .string($0) })
        try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.colorScript), .array([.int(capabilities.channel), .bool(enabled), names])])
    }

    /// Replaces `expected` at a buffer position with `replacement`, joined to
    /// the previous change's undo step when `join`. Returns false, changing
    /// nothing, if the text there is no longer `expected` or the buffer
    /// cannot be changed.
    package func replaceColor(
        buffer: Int, line: Int, byteColumn: Int, expected: String, replacement: String, join: Bool
    ) async throws -> Bool {
        let result = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.replaceScript),
                .array([
                    .int(buffer), .int(line), .int(byteColumn), .string(expected),
                    .string(replacement), .bool(join),
                ]),
            ])
        return result == .bool(true)
    }

    private static let replaceScript = #"""
        local buffer, line, column, expected, replacement, join = ...
        local api = vim.api
        if not api.nvim_buf_is_valid(buffer) or not vim.bo[buffer].modifiable then return false end
        local ok, text = pcall(api.nvim_buf_get_text, buffer, line - 1, column, line - 1, column + #expected, {})
        if not ok or text[1] ~= expected then return false end
        return api.nvim_buf_call(buffer, function()
          if join then pcall(vim.cmd.undojoin) end
          return pcall(api.nvim_buf_set_text, buffer, line - 1, column, line - 1, column + #expected, { replacement })
        end)
        """#

    private static let colorScript = #"""
        local channel, enabled, names = ...
        local api, fn = vim.api, vim.fn
        local group = api.nvim_create_augroup('PicoVimColors' .. channel, { clear = true })
        local namespace = api.nvim_create_namespace('picovim_colors')
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_colors', payload) end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, namespace, {})
          return notify({})
        end
        local named = {}
        for _, name in ipairs(names) do named[name] = true end
        local css = { css = true, scss = true, sass = true, less = true, stylus = true, html = true,
          svelte = true, vue = true, astro = true }

        local function add(swatches, window, buffer, line, start, text, info)
          if #swatches >= 500 then return end
          local first = fn.screenpos(window, line, start)
          if first.row == 0 then return end
          local last = fn.screenpos(window, line, start + #text - 1)
          local right = info.wincol - 1 + info.width
          local width
          if last.row == first.row and last.col >= first.col then
            width = last.endcol - first.col + 1
          else
            width = right - (first.col - 1)
          end
          if width > 0 then
            swatches[#swatches + 1] = { window, buffer, line, start - 1, text, first.row - 1, first.col - 1, width }
          end
        end

        local function scan(window, swatches)
          local buffer = api.nvim_win_get_buf(window)
          if vim.bo[buffer].buftype ~= '' and vim.bo[buffer].buftype ~= 'acwrite' then return end
          local info = fn.getwininfo(window)[1]
          local with_names = css[vim.bo[buffer].filetype] == true
          local last_line = math.min(info.botline, api.nvim_buf_line_count(buffer))
          local lines = api.nvim_buf_get_lines(buffer, info.topline - 1, last_line, false)
          for index, text in ipairs(lines) do
            local line = info.topline + index - 1
            local folded = api.nvim_win_call(window, function() return fn.foldclosed(line) end)
            if folded == -1 and #text <= 4000 then
              for start, digits in text:gmatch('()#(%x+)') do
                local n = #digits
                local after = text:sub(start + 1 + n, start + 1 + n)
                if (n == 3 or n == 4 or n == 6 or n == 8) and not after:match('[%w_]') then
                  add(swatches, window, buffer, line, start, '#' .. digits, info)
                end
              end
              if with_names then
                for start, word in text:gmatch('()(%a+)') do
                  local before = start > 1 and text:sub(start - 1, start - 1) or ''
                  local after = text:sub(start + #word, start + #word)
                  if named[word:lower()] and not before:match('[%w_%-#]') and not after:match('[%w_%-]') then
                    add(swatches, window, buffer, line, start, word, info)
                  end
                end
              end
            end
          end
        end

        local last
        local function send()
          if package.loaded['colorizer'] or package.loaded['mini.hipatterns'] then
            if last ~= 'aside' then
              last = 'aside'
              notify({})
            end
            return
          end
          local swatches, covers = {}, {}
          for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
            local config = api.nvim_win_get_config(window)
            if config.relative == '' then
              scan(window, swatches)
            elseif not config.hide then
              local info = fn.getwininfo(window)[1]
              if info then
                local border = (config.border and config.border ~= 'none' and #config.border > 0) and 1 or 0
                covers[#covers + 1] = { info.winrow - 1, info.wincol - 1, info.width + 2 * border,
                  info.height + 2 * border }
              end
            end
          end
          local pum = fn.pum_getpos()
          if pum and pum.row and not _G.__picovim_popup then
            covers[#covers + 1] = { pum.row, pum.col, pum.width + (pum.scrollbar and 1 or 0), pum.height }
          end
          local payload = { swatches = swatches, covers = covers }
          local encoded = vim.mpack.encode(payload)
          if encoded == last then return end
          last = encoded
          notify(payload)
        end

        local pending = false
        local function soon()
          if pending then return end
          pending = true
          vim.defer_fn(function()
            pending = false
            send()
          end, 30)
        end
        local shown = {}
        api.nvim_set_decoration_provider(namespace, {
          on_win = function(_, window, buffer, top, bottom)
            local ok, height = pcall(api.nvim_win_text_height, window, { start_row = top, end_row = bottom })
            local key = top .. ':' .. bottom .. ':' .. api.nvim_buf_get_changedtick(buffer) .. ':'
              .. (ok and height.all or '') .. ':' .. api.nvim_win_call(window, function()
                return fn.winsaveview().leftcol
              end)
            if shown[window] ~= key then
              shown[window] = key
              soon()
            end
            return false
          end,
        })
        api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'BufWinEnter', 'WinEnter', 'WinNew', 'WinClosed',
          'TabEnter', 'TextChanged', 'TextChangedI', 'InsertLeave', 'VimResized', 'FileType', 'CompleteChanged',
          'CompleteDone' }, { group = group, callback = soon })
        send()
        """#
}

/// The CSS colour names (CSS Color Module Level 4), as 0xRRGGBB.
package enum CSSColors {
    package static let names: [String: Int] = [
        "aliceblue": 0xF0F8FF, "antiquewhite": 0xFAEBD7, "aqua": 0x00FFFF, "aquamarine": 0x7FFFD4,
        "azure": 0xF0FFFF, "beige": 0xF5F5DC, "bisque": 0xFFE4C4, "black": 0x000000,
        "blanchedalmond": 0xFFEBCD, "blue": 0x0000FF, "blueviolet": 0x8A2BE2, "brown": 0xA52A2A,
        "burlywood": 0xDEB887, "cadetblue": 0x5F9EA0, "chartreuse": 0x7FFF00, "chocolate": 0xD2691E,
        "coral": 0xFF7F50, "cornflowerblue": 0x6495ED, "cornsilk": 0xFFF8DC, "crimson": 0xDC143C,
        "cyan": 0x00FFFF, "darkblue": 0x00008B, "darkcyan": 0x008B8B, "darkgoldenrod": 0xB8860B,
        "darkgray": 0xA9A9A9, "darkgreen": 0x006400, "darkgrey": 0xA9A9A9, "darkkhaki": 0xBDB76B,
        "darkmagenta": 0x8B008B, "darkolivegreen": 0x556B2F, "darkorange": 0xFF8C00, "darkorchid": 0x9932CC,
        "darkred": 0x8B0000, "darksalmon": 0xE9967A, "darkseagreen": 0x8FBC8F, "darkslateblue": 0x483D8B,
        "darkslategray": 0x2F4F4F, "darkslategrey": 0x2F4F4F, "darkturquoise": 0x00CED1, "darkviolet": 0x9400D3,
        "deeppink": 0xFF1493, "deepskyblue": 0x00BFFF, "dimgray": 0x696969, "dimgrey": 0x696969,
        "dodgerblue": 0x1E90FF, "firebrick": 0xB22222, "floralwhite": 0xFFFAF0, "forestgreen": 0x228B22,
        "fuchsia": 0xFF00FF, "gainsboro": 0xDCDCDC, "ghostwhite": 0xF8F8FF, "gold": 0xFFD700,
        "goldenrod": 0xDAA520, "gray": 0x808080, "green": 0x008000, "greenyellow": 0xADFF2F,
        "grey": 0x808080, "honeydew": 0xF0FFF0, "hotpink": 0xFF69B4, "indianred": 0xCD5C5C,
        "indigo": 0x4B0082, "ivory": 0xFFFFF0, "khaki": 0xF0E68C, "lavender": 0xE6E6FA,
        "lavenderblush": 0xFFF0F5, "lawngreen": 0x7CFC00, "lemonchiffon": 0xFFFACD, "lightblue": 0xADD8E6,
        "lightcoral": 0xF08080, "lightcyan": 0xE0FFFF, "lightgoldenrodyellow": 0xFAFAD2, "lightgray": 0xD3D3D3,
        "lightgreen": 0x90EE90, "lightgrey": 0xD3D3D3, "lightpink": 0xFFB6C1, "lightsalmon": 0xFFA07A,
        "lightseagreen": 0x20B2AA, "lightskyblue": 0x87CEFA, "lightslategray": 0x778899,
        "lightslategrey": 0x778899, "lightsteelblue": 0xB0C4DE, "lightyellow": 0xFFFFE0, "lime": 0x00FF00,
        "limegreen": 0x32CD32, "linen": 0xFAF0E6, "magenta": 0xFF00FF, "maroon": 0x800000,
        "mediumaquamarine": 0x66CDAA, "mediumblue": 0x0000CD, "mediumorchid": 0xBA55D3,
        "mediumpurple": 0x9370DB, "mediumseagreen": 0x3CB371, "mediumslateblue": 0x7B68EE,
        "mediumspringgreen": 0x00FA9A, "mediumturquoise": 0x48D1CC, "mediumvioletred": 0xC71585,
        "midnightblue": 0x191970, "mintcream": 0xF5FFFA, "mistyrose": 0xFFE4E1, "moccasin": 0xFFE4B5,
        "navajowhite": 0xFFDEAD, "navy": 0x000080, "oldlace": 0xFDF5E6, "olive": 0x808000,
        "olivedrab": 0x6B8E23, "orange": 0xFFA500, "orangered": 0xFF4500, "orchid": 0xDA70D6,
        "palegoldenrod": 0xEEE8AA, "palegreen": 0x98FB98, "paleturquoise": 0xAFEEEE,
        "palevioletred": 0xDB7093, "papayawhip": 0xFFEFD5, "peachpuff": 0xFFDAB9, "peru": 0xCD853F,
        "pink": 0xFFC0CB, "plum": 0xDDA0DD, "powderblue": 0xB0E0E6, "purple": 0x800080,
        "rebeccapurple": 0x663399, "red": 0xFF0000, "rosybrown": 0xBC8F8F, "royalblue": 0x4169E1,
        "saddlebrown": 0x8B4513, "salmon": 0xFA8072, "sandybrown": 0xF4A460, "seagreen": 0x2E8B57,
        "seashell": 0xFFF5EE, "sienna": 0xA0522D, "silver": 0xC0C0C0, "skyblue": 0x87CEEB,
        "slateblue": 0x6A5ACD, "slategray": 0x708090, "slategrey": 0x708090, "snow": 0xFFFAFA,
        "springgreen": 0x00FF7F, "steelblue": 0x4682B4, "tan": 0xD2B48C, "teal": 0x008080,
        "thistle": 0xD8BFD8, "tomato": 0xFF6347, "turquoise": 0x40E0D0, "violet": 0xEE82EE,
        "wheat": 0xF5DEB3, "white": 0xFFFFFF, "whitesmoke": 0xF5F5F5, "yellow": 0xFFFF00,
        "yellowgreen": 0x9ACD32,
    ]
}
