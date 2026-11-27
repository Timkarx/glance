vim.opt.runtimepath:append(vim.fn.getcwd())
vim.cmd("edit tests/fixtures/symbols.lua")
local root = vim.fn.getcwd()
local repo = require("glance.repo")
local answer, files = repo.parse(vim.json.encode({
  answer = "See the implementation.",
  files = {
    { path = "tests/fixtures/other.lua", line = 1 },
    { path = "tests/fixtures/other.lua", line = 1 },
    { path = "tests/fixtures/other.lua", line = 100 },
    { path = "../outside.lua", line = 1 },
    { path = "/etc/passwd", line = 1 },
  },
}), root)
assert(answer == "See the implementation." and #files == 1)
assert(files[1].path == root .. "/tests/fixtures/other.lua" and files[1].line == 1)
local plain, none = repo.parse("Plain reply", root)
assert(plain == "Plain reply" and #none == 0)

local ai = require("glance.ai")
local transport = require("glance.transport")
local original_request = transport.request
local submitted
transport.request = function(_, method, input, cb)
  if method == "sessionsCreate" then return cb({ sessionID = "ses_repo" }) end
  submitted = { method = method, input = input }
  cb({ answer = "Answer", files = {} })
end
ai.ask_repo(ai.conversation(root), "How does remote work?", function() end)
assert(submitted.method == "askProject" and submitted.input.question == "How does remote work?")
transport.request = original_request
ai.list = function(_, cb) cb({}) end
local original_ask = ai.ask_repo
local prompts = {}
ai.ask_repo = function(_, question, cb)
  prompts[#prompts + 1] = question
  cb(vim.json.encode({
    answer = "Answer for " .. question,
    files = { { path = "tests/fixtures/other.lua", line = 1 } },
  }))
end
local glance = require("glance")
glance.setup()
local origin = vim.api.nvim_get_current_win()
vim.cmd("GlanceAsk")
local popup = vim.api.nvim_get_current_win()
local popup_config = vim.api.nvim_win_get_config(popup)
assert(popup_config.relative == "win" and popup_config.border ~= nil
  and popup_config.title[1][1]:find("Ask project", 1, true))
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Where is remote?" })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
assert(vim.wait(300, function() return #prompts == 1 end))
assert(prompts[1] == "Where is remote?")
assert(vim.api.nvim_get_current_win() ~= origin)
local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
assert(table.concat(lines, "\n"):find("Relevant files", 1, true))
local file_line
for index, line in ipairs(lines) do
  if line:find("other.lua:1", 1, true) then file_line = index; break end
end
assert(file_line)
local view = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_cursor(view, { file_line, 0 })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
assert(vim.api.nvim_get_current_win() == view)
assert(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(origin)) == root .. "/tests/fixtures/other.lua")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
assert(vim.wait(300, function()
  return vim.api.nvim_buf_get_name(0) == root .. "/tests/fixtures/other.lua"
end))
assert(vim.api.nvim_win_get_cursor(0)[1] == 1)
vim.api.nvim_set_current_win(view)
vim.cmd("GlanceAsk")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Follow-up?" })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
assert(vim.wait(300, function() return #prompts == 2 end))
lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
assert(table.concat(lines, "\n"):find("Answer for Where is remote?", 1, true))
assert(table.concat(lines, "\n"):find("Answer for Follow-up?", 1, true))
ai.ask_repo = original_ask
glance.close()
print("glance repo test passed")
