vim.opt.runtimepath:append(vim.fn.getcwd())
local ai = require('glance.ai')
ai.list = function(_, cb) cb({}) end
local glance = require('glance')
glance.setup()
assert(vim.fn.exists(':GlanceAsk') == 0)
vim.cmd('Glance') -- unnamed, no parser or LSP
local chat = vim.api.nvim_get_current_win()
assert(vim.bo.filetype == 'markdown')
local view
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'glance' then view = win end
end
local function header() return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(view), 0, 1, false)[1] end
assert(header() == 'Glance')
local loc = { path = 'tests/fixtures/other.lua', line = 1 }
local project_turns = 0
ai.ask_repo = function(_, question, cb)
  project_turns = project_turns + 1
  local views = {}
  if project_turns == 1 then
    views = {
      { kind = 'walkthrough', data = { title = 'First', steps = { {
        symbol = 'remote', label = 'Enter the nested function and return its result', environment = 'Lambda',
        location = { path = loc.path, startLine = 1, endLine = 3 },
      } } } },
      { kind = 'locations', data = { title = 'Second', locations = { { label = 'Entry', location = loc } } } },
    }
  end
  cb('Project answer', nil, views)
end
local function submit(win, key, question)
  vim.api.nvim_set_current_win(win)
  vim.api.nvim_feedkeys(key, 'x', false)
  assert(vim.bo.filetype == 'glance_input')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { question })
  vim.api.nvim_feedkeys(vim.keycode('<CR>'), 'x', false)
  assert(vim.api.nvim_get_current_win() == chat)
end
submit(chat, 'i', 'Show me the code')
assert(header() == 'Glance • Locations 2/2')
vim.api.nvim_set_current_win(view)
vim.api.nvim_feedkeys('[', 'x', false)
assert(header() == 'Glance • Walkthrough 1/2')
submit(chat, 'a', 'Project follow-up')
assert(header() == 'Glance • Walkthrough 1/2')
local narrow
ai.ask = function(symbol, _, _, cb) narrow = symbol; cb('Scoped answer') end
vim.api.nvim_win_set_width(view, 26)
vim.api.nvim_exec_autocmds('WinResized', {})
vim.api.nvim_set_current_win(view)
vim.api.nvim_win_set_cursor(view, { 4, 0 }) -- continuation of the explanation
local buf = vim.api.nvim_win_get_buf(view)
local function marks(buffer, ns)
  return vim.api.nvim_buf_get_extmarks(buffer, vim.api.nvim_get_namespaces()[ns], 0, -1, { details = true })
end
local styled = false
for _, mark in ipairs(marks(buf, 'glance')) do
  if mark[2] == 3 and mark[4].hl_group == 'GlanceWalkthroughDescription' then styled = true end
end
assert(styled, 'walkthrough description lost its styling')
local lines = vim.api.nvim_buf_get_lines(buf, 2, 5, false)
assert(lines[1]:match('1%. remote$') and lines[2]:match('^    Enter') and lines[3]:match('^    %S'))
vim.api.nvim_feedkeys('\r', 'x', false)
assert(#marks(buf, 'glance_selection') == vim.api.nvim_buf_line_count(buf) - 2)
local source = vim.fn.bufnr(loc.path)
local range = marks(source, 'glance_jump')[1]
assert(range[2] == 0 and range[4].end_row == 3)
submit(view, 'a', 'Explain this location')
assert(narrow.name == 'remote' and narrow.name_row == 0 and narrow.end_row == 2)
local transcript = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
assert(transcript:find('Ask about', 1, true) and transcript:find('Ask project', 1, true))
assert(project_turns == 2 and header() == 'Glance • Walkthrough 1/2')
glance.close()
print('glance scoped chat and view navigation test passed')
