-- Private, interactive profile. All files live under the disposable working directory.
local api = vim.api
vim.fn.writefile({tostring(vim.fn.getpid())}, '.smoke-pid')
vim.g.mapleader = ' '
vim.o.mouse = 'a'
vim.o.hidden = true
vim.o.swapfile = false
vim.o.splitright = true
vim.o.wrap = false
vim.o.cursorline = true
vim.o.termguicolors = true
vim.o.laststatus = 2
vim.o.statusline = ' SMOKE  %f %m%r%=%l:%c '
vim.o.guicursor = 'n-v:block,i:ver25,r:hor25'
vim.cmd('syntax enable')

local source = {
  '-- PicoVim input',
  'local greeting = "hello, 世界 · かな · 한글 · 🙂"',
  '-- Try i, type <Esc> literally, then press Escape or jk.',
  '-- Drag to select. Copy, Cut, Paste, Undo and Save use Command.',
  '-- Ctrl-P / F6 toggles the float. Space t toggles light/dark.',
  '-- gt switches workspace. Ctrl-W l / h changes split.',
  '-- Try :SmokeTabline, :SmokeBar and :SmokeHorizontal.',
}
for i = 1, 260 do source[#source + 1] = ('local line_%03d = %d'):format(i, i) end
vim.fn.mkdir('left')
vim.fn.mkdir('right')
vim.fn.writefile(source, 'left/input.lua')
vim.fn.writefile({
  '-- Other split', '-- Select either input.lua from both splits.',
  '-- Ctrl-N toggles buffers. Space h clears search highlighting.',
  '-- :SmokeTerminal starts cat. Exit with Ctrl-\\ Ctrl-N then :bd!',
  '-- Modify a file and try Close. Return to save with :wa.',
  '-- This entire workspace is deleted on quit.',
}, 'right/input.lua')
vim.fn.writefile({'Workspace two', 'Use gt to return to the two splits.'}, 'notes.txt')

local floating
local function toggle_float()
  if floating and api.nvim_win_is_valid(floating) then
    api.nvim_win_close(floating, false)
    return
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  api.nvim_buf_set_lines(buf, 0, -1, false, {'PicoVim popover', 'F6 or Ctrl-P to dismiss'})
  floating = api.nvim_open_win(buf, false, {
    relative = 'editor', row = 5, col = 6, width = 28, height = 2, border = 'single', focusable = true,
  })
end
local function command(name, fn)
  api.nvim_create_user_command('Smoke' .. name, fn, {})
end
command('Float', toggle_float)
command('Horizontal', function() vim.cmd('split') end)
command('Terminal', function()
  vim.cmd('terminal cat')
  vim.cmd('startinsert')
end)
command('Tabline', function()
  vim.o.tabline = vim.o.tabline == '' and ' CUSTOM TABS %=%t ' or ''
end)
command('Bar', function()
  vim.wo.winbar = vim.wo.winbar == '' and ' Custom breadcrumb %t ' or ''
end)
command('Theme', function()
  vim.cmd('colorscheme ' .. (vim.g.colors_name == 'morning' and 'slate' or 'morning'))
end)
api.nvim_create_autocmd('BufEnter', {
  callback = function() vim.g.smoke_visits = (vim.g.smoke_visits or 0) + 1 end,
})
vim.keymap.set('i', 'jk', '<Esc>')
vim.keymap.set('n', '<leader>h', '<Cmd>nohlsearch<CR>')
vim.keymap.set('n', '<leader>t', '<Cmd>SmokeTheme<CR>')
vim.keymap.set('n', '<leader>fg', toggle_float)
vim.keymap.set('n', '<C-p>', toggle_float)
vim.keymap.set('n', '<F6>', toggle_float)
vim.keymap.set('n', '<C-n>', '<Cmd>bnext<CR>')
vim.keymap.set('n', [[<C-\>]], '<Cmd>SmokeTerminal<CR>')
api.nvim_create_autocmd('VimEnter', {
  once = true,
  nested = true,
  callback = function()
    vim.cmd('edit left/input.lua')
    vim.cmd('vsplit right/input.lua')
    vim.cmd('wincmd h')
    vim.cmd('tabedit notes.txt')
    vim.cmd('tabfirst')
    vim.cmd('colorscheme slate')
  end,
})
