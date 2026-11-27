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
      { kind = 'walkthrough', data = { title = 'First', steps = { { label = 'Entry', location = loc } } } },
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
vim.api.nvim_win_set_cursor(view, { 3, 0 })
submit(view, 'a', 'Explain this location')
assert(narrow.name_row == 0 and vim.api.nvim_buf_get_name(narrow.buf):find(loc.path, 1, true))
local transcript = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
assert(transcript:find('Ask about', 1, true) and transcript:find('Ask project', 1, true))
assert(project_turns == 2 and header() == 'Glance • Walkthrough 1/2')
glance.close()
print('glance scoped chat and view navigation test passed')
