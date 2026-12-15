-- The test prefixes this chunk with local "root", "scenario" and "peer" constants;
-- peer is the stdio LSP test server.
-- Only this scenario's dependencies enter the disposable runtimepath.
local api, fn = vim.api, vim.fn
vim.g.mapleader = ' '
vim.o.swapfile = false
vim.o.mouse = 'a'
vim.o.termguicolors = true
vim.o.hidden = true
vim.o.laststatus = 2
vim.o.showmode = false
vim.o.timeoutlen = 5000
vim.o.completeopt = 'menu,menuone,noselect'
vim.o.shiftwidth = 2
vim.o.expandtab = true
fn.mkdir(fn.stdpath('data'), 'p')
fn.mkdir('workspace')
vim.cmd('cd workspace')
fn.writefile({'local PicoCandidate = 42', 'if true then', 'print(PicoCandidate)', 'end'}, 'alpha.lua')
fn.writefile({'-- opened zeta fixture'}, 'zeta.lua')

local function git(args)
  local cmd = {'git', '-c', 'user.email=fixture@example.invalid', '-c', 'user.name=Fixture'}
  fn.system(vim.list_extend(cmd, args))
  assert(vim.v.shell_error == 0, 'fixture git failed')
end
if scenario == 'gitsigns' or scenario == 'telescope' then
  git({'init', '-q'})
  git({'add', 'alpha.lua', 'zeta.lua'})
  git({'commit', '-qm', 'Disposable fixture'})
end
local function load(...)
  for _, name in ipairs({...}) do
    local directory = root .. '/' .. name
    assert(fn.isdirectory(directory) == 1, 'missing pinned dependency: ' .. name)
    vim.opt.rtp:prepend(directory)
    if fn.isdirectory(directory .. '/after') == 1 then vim.opt.rtp:append(directory .. '/after') end
  end
end
local setup = {}
local modern_lsp = fn.has('nvim-0.11.3') == 1
function setup.lspconfig()
  load(modern_lsp and 'nvim-lspconfig' or 'lspconfig-legacy')
  fn.writefile({'{}'}, '.luarc.json')
  fn.writefile({'local greeting = 1', 'local diagnose = 2'}, 'beta.lua')
  vim.diagnostic.config({virtual_text=true, signs={text={[vim.diagnostic.severity.ERROR]='E'}}})
  vim.keymap.set('n', 'K', function() vim.lsp.buf.hover({border='rounded'}) end)
  local cmd = {'python3', peer}
  if modern_lsp then
    -- lspconfig supplies filetypes and root markers; only the command changes.
    vim.lsp.config('lua_ls', {cmd=cmd})
    vim.lsp.enable('lua_ls')
  else
    require('lspconfig').lua_ls.setup({cmd=cmd})
  end
end
function setup.luasnip()
  load('nvim-cmp', 'cmp_luasnip', 'LuaSnip', 'friendly-snippets')
  local ls, cmp = require('luasnip'), require('cmp')
  require('luasnip.loaders.from_vscode').load({paths={root .. '/friendly-snippets'}, include={'lua'}})
  cmp.setup({
    snippet={expand=function(args) ls.lsp_expand(args.body) end},
    completion={autocomplete=false}, sources={{name='luasnip'}},
    mapping={['<C-Space>']=cmp.mapping.complete(),['<CR>']=cmp.mapping.confirm({select=true})},
  })
  -- The usual pair: Tab forward and Shift-Tab back through placeholders.
  vim.keymap.set({'i','s'}, '<Tab>', function() ls.jump(1) end)
  vim.keymap.set({'i','s'}, '<S-Tab>', function() ls.jump(-1) end)
end
function setup.autopairs()
  load('nvim-cmp', 'nvim-autopairs')
  local cmp = require('cmp')
  -- A function candidate, so confirming it lets autopairs add the brackets.
  cmp.register_source('pico_function', {complete=function(_, _, callback)
    callback({{label='PicoFunc', kind=require('cmp.types').lsp.CompletionItemKind.Function}})
  end})
  cmp.setup({
    completion={autocomplete=false}, sources={{name='pico_function'}},
    mapping={['<C-Space>']=cmp.mapping.complete(),['<CR>']=cmp.mapping.confirm({select=true})},
  })
  require('nvim-autopairs').setup({fast_wrap={}})
  cmp.event:on('confirm_done', require('nvim-autopairs.completion.cmp').on_confirm_done())
  -- Fast wrap labels use Search; a distinct colour lets the test find them.
  api.nvim_set_hl(0, 'Search', {fg='#000000', bg='#ff00ff'})
end
function setup.comment()
  load('Comment.nvim')
  require('Comment').setup()
end
function setup.ibl()
  load('indent-blankline.nvim')
  fn.writefile({'local function outer()', '  if true then', '    print(1)', '  end', 'end'}, 'nest.lua')
  fn.writefile({'local function tabbed()', '\tif true then', '\t\tprint(2)', '\tend', 'end'}, 'tabs.lua')
  local long = {}
  for i = 1, 3000 do long[i] = string.rep('  ', i % 6) .. 'x' .. i .. ' = ' .. i end
  fn.writefile(long, 'long.lua')
  -- Distinct colours let the test tell guides and the scope guide apart.
  api.nvim_set_hl(0, 'IblIndent', {fg='#00ff00'})
  api.nvim_set_hl(0, 'IblScope', {fg='#ff8800'})
  require('ibl').setup({indent={char='│'}, scope={enabled=true, show_start=false, show_end=false}})
end
function setup.mason()
  load('mason.nvim', modern_lsp and 'nvim-lspconfig' or 'lspconfig-legacy',
       modern_lsp and 'mason-lspconfig.nvim' or 'mason-lspconfig-legacy')
  -- An empty local registry: opening the UI must not reach the network.
  package.preload['picovim-mason-registry'] = function() return {} end
  require('mason').setup({
    registries={'lua:picovim-mason-registry'},
    ui={border='rounded', check_outdated_packages_on_open=false},
  })
  require('mason-lspconfig').setup(modern_lsp and {automatic_enable=false} or {})
end
function setup.lazy()
  load('lazy.nvim')
  require('lazy').setup({
    {dir=root .. '/oil.nvim', cmd='Oil', opts={default_file_explorer=false}},
  }, {
    install={missing=false}, checker={enabled=false}, change_detection={enabled=false},
    pkg={enabled=false}, rocks={enabled=false}, readme={enabled=false},
  })
end
function setup.telescope()
  load('plenary.nvim','telescope.nvim')
  require('telescope').setup({defaults={file_ignore_patterns={},preview=false}})
  vim.keymap.set('n','<C-p>',function()
    require('telescope.builtin').find_files({find_command={'git','ls-files'},prompt_title='Find fixture'})
  end)
end
function setup.snacks()
  load('snacks.nvim')
  require('snacks').setup({picker={enabled=true},animate={enabled=false}})
  vim.keymap.set('n','<C-p>',function()
    Snacks.picker.buffers({title='Pick fixture', unloaded=true, current=false, preview=false})
  end)
end
function setup.nvimtree()
  load('nvim-tree.lua','nvim-web-devicons')
  require('nvim-tree').setup({disable_netrw=true,hijack_netrw=false,git={enable=false}})
end
function setup.neotree()
  load('plenary.nvim','nui.nvim','nvim-web-devicons','neo-tree.nvim')
  require('neo-tree').setup({enable_git_status=false,enable_diagnostics=false})
end
function setup.oil()
  load('oil.nvim')
  require('oil').setup({default_file_explorer=false,columns={}})
  vim.keymap.set('n','<C-n>', '<Cmd>Oil<CR>')
end
function setup.whichkey()
  load('which-key.nvim')
  vim.keymap.set('n','<leader>k', '<Cmd>edit zeta.lua<CR>', {desc='Open fixture'})
  require('which-key').setup({delay=0,icons={mappings=false,keys={}}})
end
function setup.bufferline()
  load('nvim-web-devicons','bufferline.nvim')
  require('bufferline').setup({options={always_show_bufferline=true,show_buffer_icons=false}})
end
function setup.lualine()
  load('lualine.nvim')
  require('lualine').setup({
    options={icons_enabled=false,theme='auto',section_separators='',component_separators=''},
    sections={lualine_a={'mode'},lualine_b={'filename'},lualine_c={},lualine_x={},lualine_y={},lualine_z={}},
  })
end
function setup.cmp()
  load('nvim-cmp','cmp-buffer')
  local cmp = require('cmp')
  cmp.setup({
    completion={autocomplete=false},sources={{name='buffer'}},
    mapping={['<C-Space>']=cmp.mapping.complete(),['<CR>']=cmp.mapping.confirm({select=true})},
  })
end
function setup.blink()
  load('blink.cmp')
  require('blink.cmp').setup({
    fuzzy={implementation='lua',prebuilt_binaries={download=false}},
    keymap={preset='none',['<C-Space>']={'show'},['<CR>']={'select_and_accept'}},
    sources={default={'buffer'}},completion={menu={auto_show=false},ghost_text={enabled=false}},
  })
end
function setup.gitsigns()
  load(fn.has('nvim-0.11') == 1 and 'gitsigns.nvim' or 'gitsigns-legacy')
  vim.wo.signcolumn = 'yes'
  require('gitsigns').setup({update_debounce=10,signs={change={text='~'}}})
end
function setup.treesitter()
  if fn.has('nvim-0.12') == 1 then
    load('nvim-treesitter')
    vim.opt.rtp:prepend(root .. '/nvim-treesitter/runtime')
    require('nvim-treesitter').setup()
  else
    load('treesitter-legacy')
  end
end

setup[scenario]()
api.nvim_create_autocmd('VimEnter',{once=true,nested=true,callback=function()
  vim.cmd('edit alpha.lua')
  if scenario == 'snacks' or scenario == 'bufferline' then vim.cmd('badd zeta.lua') end
  if scenario == 'treesitter' then
    vim.treesitter.start(0,'lua')
    vim.bo.indentexpr = fn.has('nvim-0.12') == 1
      and "v:lua.require'nvim-treesitter'.indentexpr()" or "nvim_treesitter#indent()"
  end
  vim.g.fixture_loaded = scenario
end})
