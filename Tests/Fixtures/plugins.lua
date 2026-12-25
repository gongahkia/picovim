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
if ({gitsigns=1, telescope=1, telescopepicker=1, snackspicker=1, fugitive=1, diffview=1, gitblame=1, gitsignsblame=1, gitgutter=1, minidiff=1})[scenario] then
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
-- Scenarios that load a plugin late, as lazy.nvim does on an event, call this
-- from the test after PicoVim's observers are running.
_G.fixture_load = load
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
function setup.colors()
  load('catppuccin', 'tokyonight.nvim', 'kanagawa.nvim', 'gruvbox.nvim', 'rose-pine', 'nord.nvim', 'transparent.nvim')
  require('transparent').setup({})
end
function setup.conform()
  load('conform.nvim')
  -- A formatter conform must find by name on PATH, run as a job.
  fn.mkdir('bin')
  fn.writefile({'#!/bin/sh', "exec sed 's/  */ /g'"}, 'bin/picofmt')
  fn.setfperm('bin/picofmt', 'rwxr-xr-x')
  vim.env.PATH = fn.getcwd() .. '/bin:' .. vim.env.PATH
  fn.writefile({'local  spaced  =  1'}, 'format.lua')
  require('conform').setup({
    formatters_by_ft={lua={'picofmt'}},
    formatters={picofmt={command='picofmt', stdin=true}},
  })
end
function setup.trouble()
  load('trouble.nvim')
  require('trouble').setup({icons={indent={}, folder_closed='', folder_open='', kinds={}}})
end
function setup.todo()
  load('plenary.nvim', 'todo-comments.nvim')
  fn.writefile({'local x = 1', '-- TODO: pico task'}, 'todo.lua')
  vim.wo.signcolumn = 'yes'
  require('todo-comments').setup({
    colors={info={'#2563eb'}},
    keywords={TODO={icon='T', color='info'}},
  })
end
function setup.notify()
  load('nvim-notify')
  require('notify').setup({background_colour='#000000', stages='fade', timeout=false})
  vim.notify = require('notify')
end
function setup.noice()
  load('nui.nvim', 'nvim-notify', 'noice.nvim')
  require('notify').setup({background_colour='#000000', stages='static', timeout=false})
  require('noice').setup({cmdline={view='cmdline_popup'}, messages={view='notify'}})
end
function setup.fidget()
  load('fidget.nvim')
  require('fidget').setup({})
end
function setup.fugitive()
  load('vim-fugitive')
  api.nvim_set_hl(0, 'DiffText', {bg='#aa00aa'})
end
function setup.diffview()
  load('diffview.nvim')
  require('diffview').setup({use_icons=false})
end
function setup.dap()
  load('nvim-dap', 'nvim-nio', 'nvim-dap-ui')
  vim.wo.signcolumn = 'yes'
  require('dapui').setup()
end
function setup.dapinspect()
  load('nvim-dap')
  local dap = require('dap')
  dap.adapters.pico = {type='executable', command='python3', args={(peer:gsub('lsp%-peer%.py$', 'dap-peer.py'))}}
  dap.configurations.lua = {{type='pico', request='launch', name='Pico launch', program='${file}'}}
end
function setup.flash()
  load('flash.nvim')
  require('flash').setup({})
  api.nvim_set_hl(0, 'FlashLabel', {fg='#000000', bg='#ff00ff'})
  vim.keymap.set({'n', 'x', 'o'}, 's', function() require('flash').jump() end)
end
function setup.toggleterm()
  load('toggleterm.nvim')
  require('toggleterm').setup({direction='float', shell='/bin/sh'})
end
function setup.fzflua()
  load('fzf-lua')
  require('fzf-lua').setup({
    files={raw_cmd='ls -1 *.lua', previewer=false, git_icons=false, file_icons=false,
           multiprocess=false},
    winopts={preview={hidden=true}},
  })
end
function setup.lazygit()
  load('plenary.nvim', 'lazygit.nvim')
end
function setup.zenmode()
  load('zen-mode.nvim')
  require('zen-mode').setup({window={width=60, backdrop=0.9}})
end
function setup.twilight()
  load('twilight.nvim')
  fn.writefile({'local function first()', '  return 1', 'end', '', 'local function second()', '  return 2', 'end'},
               'twilight.lua')
  require('twilight').setup({context=0, treesitter=true})
end
function setup.undotree()
  load('undotree')
end
function setup.markdown()
  load('vim-markdown')
  fn.writefile({'# Heading', '', 'Some **bold** text', '', '## Second', '', 'More text'}, 'notes.md')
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
function setup.packages()
  -- Real lazy.nvim and mason with local plugins and an offline registry
  -- whose tool builds with a shell command, for the native Packages panel.
  load('lazy.nvim', 'mason.nvim')
  require('lazy').setup({
    {dir=root .. '/oil.nvim', name='oil.nvim', cmd='Oil', opts={default_file_explorer=false}},
    {dir=root .. '/nvim-autopairs', name='nvim-autopairs'},
  }, {
    install={missing=false}, checker={enabled=false}, change_detection={enabled=false},
    pkg={enabled=false}, rocks={enabled=false}, readme={enabled=false},
  })
  package.preload['picovim-mason-registry'] = function()
    return {picotool='picovim-mason-picotool', picolint='picovim-mason-picolint', picobad='picovim-mason-picobad'}
  end
  for _, name in ipairs({'picotool', 'picolint', 'picobad'}) do
    package.preload['picovim-mason-' .. name] = function()
      return {
        name=name, description='PicoVim fixture tool', homepage='https://example.invalid',
        licenses={'MIT'}, languages={'Lua'}, categories={'Formatter'},
        source={id='pkg:generic/picovim/' .. name .. '@1.2.0',
                build={run=name == 'picobad' and 'exit 3' or 'printf "#!/bin/sh\\necho ' .. name .. '\\n" > ' .. name .. ' && chmod +x ' .. name}},
        bin={[name]=name},
      }
    end
  end
  require('mason').setup({registries={'lua:picovim-mason-registry'}})
  require('mason-registry').refresh()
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
function setup.telescopepicker()
  load('plenary.nvim','telescope.nvim')
  require('telescope').setup({defaults={file_ignore_patterns={}}})
  vim.keymap.set('n','<C-p>',function()
    require('telescope.builtin').find_files({find_command={'git','ls-files'},prompt_title='Find fixture'})
  end)
end

function setup.snackspicker()
  load('snacks.nvim')
  require('snacks').setup({picker={enabled=true},animate={enabled=false}})
  vim.keymap.set('n','<C-p>',function() Snacks.picker.git_files({title='Find fixture'}) end)
end

function setup.harpoon()
  load('plenary.nvim', 'harpoon')
  require('harpoon'):setup()
end

function setup.avante()
  -- Never asked anything, so the key is never sent; without one it prompts.
  vim.env.ANTHROPIC_API_KEY = 'unused'
  load('nui.nvim', 'plenary.nvim', 'avante.nvim')
  vim.g.avante_loaded = 1 -- set up by the test, once Neovim has started
  -- Its compiled library, needed only to ask something.
  for _, name in ipairs({ 'avante_templates', 'avante_tokenizers', 'avante_repo_map', 'avante_html2md', 'avante_llm' }) do
    package.preload[name] = function() return setmetatable({}, { __index = function() return function() return {} end end }) end
  end
end

function setup.codecompanion()
  load('plenary.nvim', 'codecompanion.nvim')
end

function setup.copilotchat()
  load('plenary.nvim', 'CopilotChat.nvim')
end

function setup.coc()
  local home = fn.stdpath('data') .. '/coc'
  fn.mkdir(home, 'p')
  fn.writefile({ vim.json.encode({ ['suggest.noselect'] = false, ['suggest.minTriggerInputLength'] = 2 }) },
    home .. '/coc-settings.json')
  vim.g.coc_config_home, vim.g.coc_data_home, vim.g.coc_disable_startup_warning = home, home, 1
  vim.opt.updatetime = 100
  load('coc.nvim')
  vim.cmd('runtime plugin/coc.vim')
end

function setup.harpoon1()
  load('plenary.nvim', 'harpoon1')
  require('harpoon').setup({})
end

function setup.minipick()
  load('mini.nvim')
  require('mini.pick').setup({})
  vim.keymap.set('n','<C-p>',function()
    MiniPick.start({source={name='Find fixture', items={'alpha.lua', 'zeta.lua'}}})
  end)
end

function setup.vimplug()
  load('vim-plug')
  vim.cmd('runtime plug.vim')
  vim.g.plug_window = 'enew'
  vim.fn['plug#begin'](fn.stdpath('data') .. '/plugged')
  vim.cmd("Plug 'example/missing.nvim'")
  vim.cmd("Plug '" .. root .. "/oil.nvim'")
  vim.cmd("Plug '" .. root .. "/undotree', { 'on': 'UndotreeToggle' }")
  vim.fn['plug#end']()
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
function setup.gitgutter()
  vim.o.updatetime = 50
  load('vim-gitgutter')
end
function setup.minidiff()
  load('mini.nvim')
  require('mini.diff').setup({delay={text_change=10}})
end
function setup.airline()
  load('vim-airline')
end
function setup.lightline()
  load('lightline.vim')
end
function setup.ministatusline()
  load('mini.nvim')
  require('mini.statusline').setup({use_icons=false})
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

-- Plugins PicoVim's own surfaces stand aside for.
function setup.satellite()
  load('satellite.nvim')
  require('satellite').setup()
end
function setup.nvimscrollbar()
  load('nvim-scrollbar')
  require('scrollbar').setup()
end
function setup.scrollview() end -- loaded late by the test
function setup.persistence()
  load('persistence.nvim')
  require('persistence').setup()
end
function setup.autosession()
  load('auto-session')
  require('auto-session').setup({auto_save=false, auto_restore=false, auto_create=false})
end
function setup.possession()
  load('plenary.nvim', 'possession.nvim')
  require('possession').setup({autosave={current=false, cwd=false, tmp=false}, silent=true})
end
function setup.minisessions() end -- loaded late by the test
function setup.dropbar()
  load('dropbar.nvim')
  require('dropbar').setup()
end
function setup.barbecue()
  load('nvim-web-devicons', 'nvim-navic', 'barbecue.nvim')
  require('barbecue').setup({attach_navic=false})
end
function setup.gitblame()
  load('git-blame.nvim')
  require('gitblame').setup({enabled=true})
end
function setup.gitsignsblame()
  load(fn.has('nvim-0.11') == 1 and 'gitsigns.nvim' or 'gitsigns-legacy')
  require('gitsigns').setup({current_line_blame=true})
end
function setup.mdplugins()
  -- None of these conflicts with the native preview, which opens only on ⇧⌘V
  -- in its own panel: markdown-preview and peek open a browser or window on
  -- request, render-markdown draws inside the buffer.
  -- Neovim ships the Markdown parser render-markdown needs.
  load('markdown-preview.nvim', 'peek.nvim', 'render-markdown.nvim')
  require('render-markdown').setup({})
  fn.writefile({'# Title', '', 'Some *text* here.', '', '- item'}, 'notes.md')
end
-- Plugins the 19 December surfaces stand aside for. Each is only put on the
-- runtimepath here; the test requires it later, as a lazy loader would,
-- after PicoVim's own surface is already showing.
local nested = {'local M = {}', 'function M.outer()', '  local function inner()'}
for i = 1, 40 do nested[#nested + 1] = '    local v' .. i .. ' = "#ff8800"' end
vim.list_extend(nested, {'  end', 'end', 'return M'})
function setup.tscontext()
  -- Its plugin/ file starts it as soon as it is on the runtimepath, so the
  -- test adds it later, as lazy.nvim does.
  vim.g.picovim_tscontext = root .. '/nvim-treesitter-context'
  fn.writefile(nested, 'nested.lua')
end
function setup.colorizer()
  load('nvim-colorizer.lua')
  fn.writefile({'a { color: #ff8800; background: red; }'}, 'paint.css')
end
function setup.hipatterns()
  load('mini.hipatterns')
  fn.writefile({'a { color: #ff8800; background: red; }'}, 'paint.css')
end
function setup.lightbulbplugin()
  load('nvim-lightbulb')
  fn.writefile({'local fixable = 1'}, 'bulb.lua')
  api.nvim_create_autocmd('FileType', {pattern='lua', callback=function(event)
    vim.lsp.start({name='picovim-test-peer', root_dir=fn.getcwd(), cmd={'python3', peer}}, {bufnr=event.buf})
  end})
end
-- A neotest adapter for files named *_spec.txt, where each line
-- "test NAME" is a test; a test whose name holds "fail" fails, one whose
-- name holds "slow" takes two seconds. It runs `sleep`, so no test tool is
-- needed.
local function fake_neotest_adapter()
  local Tree = require('neotest.types').Tree
  local adapter = { name = 'picovim-fake' }
  function adapter.root(dir) return dir end
  function adapter.filter_dir() return true end
  function adapter.is_test_file(path) return path:match('_spec%.txt$') ~= nil end
  function adapter.discover_positions(path)
    local lines = require('neotest.lib').files.read_lines(path)
    local list = { { id = path, type = 'file', path = path, name = vim.fs.basename(path), range = { 0, 0, #lines, 0 } } }
    for index, line in ipairs(lines) do
      local name = line:match('^test (%S+)')
      if name then
        list[#list + 1] = { { id = path .. '::' .. name, type = 'test', path = path, name = name,
          range = { index - 1, 0, index - 1, #line } } }
      end
    end
    return Tree.from_list(list, function(position) return position.id end)
  end
  function adapter.build_spec(args)
    local slow = false
    for _, position in args.tree:iter() do
      if position.name:match('slow') then slow = true end
    end
    return { command = { 'sleep', slow and '2' or '0.1' } }
  end
  function adapter.results(_, _, tree)
    local results = {}
    for _, position in tree:iter() do
      if position.type == 'test' then
        results[position.id] = { status = position.name:match('fail') and 'failed' or 'passed', short = position.name }
      end
    end
    return results
  end
  return adapter
end

function setup.neotest()
  load('nvim-nio', 'neotest')
  fn.writefile({ 'test adds', 'test fails_on_zero', '', 'test slow_sum' }, 'math_spec.txt')
  fn.writefile({ 'test parses' }, 'parse_spec.txt')
  require('neotest').setup({ adapters = { fake_neotest_adapter() } })
end

local function minimap_file()
  local lines = {}
  for i = 1, 200 do lines[i] = 'local value_' .. i .. ' = ' .. i end
  fn.writefile(lines, 'long.lua')
end

function setup.neominimap()
  minimap_file()
end

function setup.minimap()
  minimap_file()
end

function setup.tinyinline()
  load('tiny-inline-diagnostic.nvim')
  fn.writefile({'local unused = 2'}, 'diag.lua')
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
