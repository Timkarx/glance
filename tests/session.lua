vim.opt.runtimepath:append(vim.fn.getcwd())
vim.cmd("edit tests/fixtures/symbols.lua")
vim.bo.filetype = "lua"

local ai = require("glance.ai")
local transport = require("glance.transport")
local symbols = require("glance.symbols")
local sessions = require("glance.sessions")
local root = vim.fn.getcwd()
local index = vim.fn.tempname() .. "/sessions.json"
sessions.path = function() return index end
local symbol = assert(symbols.at_location(root .. "/tests/fixtures/symbols.lua", 3, 15, "utf-16"))
local requests, records = {}, {}
local history_messages = {
  { role = "user", text = "Previous question" },
  { role = "assistant", text = "Previous answer" },
}
local delay_history, delayed_history
transport.request = function(directory, method, input, cb)
  assert(directory == root, "wrong location: " .. directory)
  requests[#requests + 1] = { method = method, input = input }
  if method == "sessionsCreate" then
    records[1] = { id = "ses_glance_test", title = "Glance", updated = os.time() }
    return cb({ sessionID = "ses_glance_test" })
  elseif method == "sessionsList" then return cb({ sessions = vim.deepcopy(records) })
  elseif method == "sessionsDelete" then
    for index = #records, 1, -1 do
      if records[index].id == input.sessionID then table.remove(records, index) end
    end
    return cb({ deleted = true })
  elseif method == "sessionsAttach" then return cb({ sessionID = input.sessionID })
  elseif method == "sessionsHistory" then
    if delay_history then delayed_history = cb; return end
    return cb({ messages = vim.deepcopy(history_messages) })
  elseif method == "ask" or method == "summarize" then return cb({ text = "Repo-aware answer." })
  elseif method == "askProject" then return cb({ answer = "A repository answer", files = {} }) end
  error("Unexpected request: " .. method)
end

local conversation = ai.conversation(root, "openai/gpt-6-sol")
local answer
ai.ask(symbol, "Where is it used?", {}, function(text) answer = text end, nil, conversation)
assert(answer == "Repo-aware answer." and conversation.id == "ses_glance_test")
assert(requests[1].method == "sessionsCreate" and requests[1].input.model == "openai/gpt-6-sol")
assert(requests[2].method == "ask")
assert(requests[2].input.target.path == "tests/fixtures/symbols.lua")
assert(requests[2].input.target.startLine == 3 and requests[2].input.target.snapshot == nil)
assert(requests[2].input.question == "Where is it used?")
vim.bo.modified = true
ai.summarize(symbol, function(text) answer = text end, nil, conversation)
assert(requests[3].method == "summarize" and requests[3].input.target.snapshot:find("outer", 1, true))
vim.bo.modified = false
ai.ask_repo(conversation, "What is this repository?", function(text)
  assert(text == "A repository answer")
end)

local restored = ai.conversation(root)
ai.attach(restored, "ses_glance_test", function(ok) assert(ok) end)
assert(restored.id == conversation.id)
assert(requests[#requests].method == "sessionsAttach")

-- The old Neovim index is read for migration but never deleted.
assert(sessions.remember(root, "ses_older", "Old Glance"))
local glance = require("glance")
glance.setup()
vim.cmd("edit lua/glance/repo.lua")
vim.bo.filetype = "lua"
vim.api.nvim_win_set_cursor(0, { 3, 12 })
glance.open()
local picker = vim.api.nvim_get_current_win()
local picker_buf = vim.api.nvim_win_get_buf(picker)
local items = vim.api.nvim_buf_get_lines(picker_buf, 0, -1, false)
assert(#items == 4 and items[1]:find("d delete", 1, true))
local selected_row
for index, item in ipairs(items) do
  if item:find(conversation.id:sub(-8), 1, true) then selected_row = index; break end
end
assert(selected_row)
vim.api.nvim_win_set_cursor(picker, { selected_row, 0 })
vim.api.nvim_feedkeys("a", "x", false)
assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("Glance • Tree 1/1"))
local history
local chat_win
for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].filetype == "markdown" and vim.bo[buf].buftype == "nofile" then
    chat_win = win
    local chat_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert(chat_lines[1] == "Glance")
    history = table.concat(chat_lines, "\n")
  end
end
assert(history and history:find("> Previous question", 1, true)
  and history:find("Previous answer", 1, true), "restored question and answer card")
assert(vim.fn.filereadable(index) == 1)
local tree_win = vim.api.nvim_get_current_win()
records[1].title = "Repository walkthrough"
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_feedkeys("i", "x", false)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "More context?" })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
assert(vim.api.nvim_get_current_win() == chat_win)
local chat_lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(chat_win), 0, -1, false)
assert(chat_lines[1] == "Repository walkthrough")
assert(table.concat(chat_lines, "\n"):find("Previous answer", 1, true))
assert(table.concat(chat_lines, "\n"):find("A repository answer", 1, true))
vim.api.nvim_set_current_win(tree_win)
-- Attaching the active session must refresh history rather than returning early.
history_messages[#history_messages + 1] = { role = "user",
  text = "Question: Later question\nSecond line\nAnswer with repository file/line evidence.\nReturn ONLY JSON" }
history_messages[#history_messages + 1] = { role = "assistant", text = "Later answer" }
delay_history = true
vim.api.nvim_feedkeys("S", "x", false)
vim.api.nvim_feedkeys("a", "x", false) -- popup opens on the current session
local pending_lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(chat_win), 0, -1, false)
assert(table.concat(pending_lines, "\n"):find("Restoring session history", 1, true))
assert(delayed_history)
delay_history = false
delayed_history({ messages = vim.deepcopy(history_messages) })
chat_lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(chat_win), 0, -1, false)
assert(table.concat(chat_lines, "\n"):find("Later answer", 1, true))
assert(table.concat(chat_lines, "\n"):find("You\n> Later question\n> Second line\n\nAssistant\n\nLater answer", 1, true))
assert(not table.concat(chat_lines, "\n"):find("Restoring session history", 1, true))
delay_history = true
vim.api.nvim_feedkeys("S", "x", false)
vim.api.nvim_feedkeys("a", "x", false)
delayed_history(nil, "Context unavailable")
chat_lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(chat_win), 0, -1, false)
assert(table.concat(chat_lines, "\n"):find("History unavailable: Context unavailable", 1, true))
assert(table.concat(chat_lines, "\n"):find("Later answer", 1, true))
delay_history = false
vim.api.nvim_feedkeys("S", "x", false)
assert(vim.api.nvim_get_current_win() ~= tree_win)
local active_picker_buf = vim.api.nvim_get_current_buf()
local highlighted = vim.api.nvim_buf_get_extmarks(active_picker_buf,
  vim.api.nvim_get_namespaces().glance_session_picker, 0, -1, { details = true })
assert(#highlighted == 1 and highlighted[1][4].line_hl_group == "GlanceSelected")
vim.api.nvim_feedkeys("n", "x", false)
for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].filetype == "markdown" then
    assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "New session")
    assert(not table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      :find("Previous answer", 1, true))
  end
end
local original_input = vim.ui.input
vim.api.nvim_feedkeys("S", "x", false)
picker = vim.api.nvim_get_current_win()
picker_buf = vim.api.nvim_win_get_buf(picker)
for index, item in ipairs(vim.api.nvim_buf_get_lines(picker_buf, 0, -1, false)) do
  if item:find(conversation.id:sub(-8), 1, true) then
    vim.api.nvim_win_set_cursor(picker, { index, 0 })
  end
end
vim.ui.input = function(_, cb) cb("no") end
vim.api.nvim_feedkeys("d", "x", false)
assert(#records == 1, "deletion must require explicit confirmation")
vim.ui.input = function(_, cb) cb("DELETE") end
vim.api.nvim_feedkeys("d", "x", false)
assert(requests[#requests].method == "sessionsDelete")
assert(#records == 0)
assert(#sessions.list(root) == 1) -- unrelated legacy session is preserved
assert(#vim.api.nvim_buf_get_lines(picker_buf, 0, -1, false) == 3)
vim.ui.input = original_input
vim.api.nvim_feedkeys("q", "x", false)
glance.close()
print("glance session test passed")
