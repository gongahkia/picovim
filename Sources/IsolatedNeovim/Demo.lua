-- Loaded only as the private demo profile's init.lua. All paths are relative
-- to the temporary working directory. Space advances one real editor action.
local api = vim.api
vim.o.swapfile = false
vim.o.wrap = false
vim.o.laststatus = 2
vim.o.showtabline = 0
vim.o.showmode = false
vim.o.ruler = false
vim.o.showcmd = false
vim.o.scrolloff = 0
vim.o.termguicolors = true
vim.o.guicursor = "n:block-PicoCursor,i:ver25,r:hor20"
vim.cmd("syntax enable")

local original = 'local city = "Kyoto"'
local source = {
  '-- evening.lua',
  original,
  'local function greet(name)',
  '  return "Hello, " .. name .. "!"',
  'end',
  '',
  'print(greet(city))',
  '-- a + b / c ~= 4;  [x] {y} (z)',
  '-- trailing spaces   ',
  '-- ' .. string.rep('0123456789', 40),
  '',
}
for i = 1, 350 do
  source[#source + 1] = string.format('local value_%03d = %d * 7', i, i)
end

vim.fn.writefile(source, 'evening.lua')
vim.fn.writefile({
  'Typography',
  '',
  'Bold   Italic   Reverse',
  'Underline   Undercurl   Strike',
  '',
  '京都  東京   한글',
  'Cafe' .. vim.fn.nr2char(0x301) .. '   🙂   🚲',
  'Nerd Font  ' .. vim.fn.nr2char(0xe0b0) .. '   ' .. vim.fn.nr2char(0xf121),
  '',
  'Space advances the scene',
  'Keep an eye on the left split.',
}, 'notes.txt')
vim.fn.writefile({ 'Shared buffers', '', 'notes.txt is still listed.', 'This window now shows guide.txt.' }, 'guide.txt')

local function colors(light)
  vim.cmd('colorscheme ' .. (light and 'morning' or 'habamax'))
  local fg = light and '#213347' or '#e0e9f2'
  local bg = light and '#f7f5ee' or '#17202a'
  local panel = light and '#e8e5da' or '#202f3d'
  local accent = light and '#076d65' or '#78dbc4'
  local function hi(group, style) api.nvim_set_hl(0, group, style) end
  hi('Normal', { fg = fg, bg = bg })
  hi('PicoPanel', { fg = fg, bg = panel })
  hi('WinSeparator', { fg = accent, bg = bg })
  hi('PicoCursor', { fg = bg, bg = accent })
  hi('StatusLine', { fg = bg, bg = accent, bold = true })
  hi('StatusLineNC', { fg = fg, bg = panel })
  hi('PicoBold', { bold = true, fg = accent })
  hi('PicoItalic', { italic = true, fg = light and '#773f94' or '#deb1fb' })
  hi('PicoReverse', { reverse = true })
  hi('PicoUnderline', { underline = true, sp = accent })
  hi('PicoUndercurl', { undercurl = true, sp = '#eb6f78' })
  hi('PicoStrike', { strikethrough = true })
end

vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    vim.cmd('silent edit evening.lua')
    vim.cmd('setlocal syntax=lua nowrap')
    local left = api.nvim_get_current_win()
    local code = api.nvim_get_current_buf()
    vim.cmd('silent rightbelow vsplit notes.txt')
    vim.cmd('setlocal nowrap winhighlight=Normal:PicoPanel,NormalNC:PicoPanel')
    local right = api.nvim_get_current_win()
    local notes = api.nvim_get_current_buf()
    local guide = vim.fn.bufadd('guide.txt')
    vim.fn.bufload(guide)
    vim.bo[guide].buflisted = true
    colors(false)
    for _, word in ipairs({ 'Bold', 'Italic', 'Reverse', 'Underline', 'Undercurl', 'Strike' }) do
      vim.fn.matchadd('Pico' .. word, word)
    end
    api.nvim_set_current_win(left)
    local floating
    local step = 0
    local labels = { 'Source', 'Cursor', 'Edit', 'Highlight', 'Scroll', 'Buffer', 'Resize', 'Float', 'Dismiss', 'Day' }

    local function replace(text)
      api.nvim_buf_set_lines(code, 1, 2, false, { text })
      -- Save the generated edit to its own temporary file so normal quit works.
      vim.cmd('silent write')
    end

    local function advance()
      local restarting = step == #labels
      step = step % #labels + 1
      if step == 1 then
        if restarting then
          colors(false)
          vim.cmd('wincmd =')
          replace(original)
        end
        vim.cmd('normal! ggzt')
        api.nvim_win_set_cursor(left, { 2, 6 })
      elseif step == 2 then
        api.nvim_win_set_cursor(left, { 7, 6 })
      elseif step == 3 then
        replace('local city = "Osaka"')
      elseif step == 4 then
        api.nvim_set_hl(0, 'PicoBold', { bold = true, fg = '#ffb454', bg = '#55321a' })
      elseif step == 5 then
        vim.cmd('normal! 24Gzt')
      elseif step == 6 then
        api.nvim_win_set_buf(right, guide)
      elseif step == 7 then
        api.nvim_win_set_width(left, math.max(1, math.floor(vim.o.columns * 0.60)))
      elseif step == 8 then
        local buffer = api.nvim_create_buf(false, true)
        api.nvim_buf_set_lines(buffer, 0, -1, false, { ' Neovim floating window', ' Space to dismiss' })
        vim.bo[buffer].bufhidden = 'wipe'
        floating = api.nvim_open_win(buffer, false, {
          relative = 'editor', row = 3, col = 5, width = 26, height = 2, style = 'minimal', border = 'rounded',
        })
      elseif step == 9 then
        if api.nvim_win_is_valid(floating) then api.nvim_win_close(floating, false) end
      elseif step == 10 then
        colors(true)
        vim.cmd('normal! ggzt')
        api.nvim_win_set_buf(right, notes)
      end
      vim.wo[left].statusline = string.format(' %02d %s ', step, labels[step]) .. '%= %f  %l:%c '
      vim.wo[right].statusline = ' Space  next %= %f '
    end

    vim.keymap.set('n', '<Space>', advance)
    advance()
  end,
})
