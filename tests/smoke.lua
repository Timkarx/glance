vim.opt.runtimepath:append(vim.fn.getcwd())
require("glance.ai").list = function(_, cb) cb({}) end
local fixture_dir = vim.fn.getcwd() .. "/glance-fixture-" .. vim.fn.getpid()
vim.fn.mkdir(fixture_dir, "p")
for _, name in ipairs({ "symbols.lua", "other.lua" }) do
  vim.fn.writefile(vim.fn.readfile("tests/fixtures/" .. name), fixture_dir .. "/" .. name)
end
vim.cmd("edit " .. vim.fn.fnameescape(fixture_dir .. "/symbols.lua"))
vim.bo.filetype = "lua"

local symbols = require("glance.symbols")
local path = vim.api.nvim_buf_get_name(0)
local other = fixture_dir .. "/other.lua"
local uri = vim.uri_from_fname(path)
local other_uri = vim.uri_from_fname(other)
local test_uri = vim.uri_from_fname(vim.fn.getcwd() .. "/tests/fixtures/other.lua")
local original_clients = vim.lsp.get_clients
local empty_calls, empty_responses, empty_done = false, 0, false
local client = {
  offset_encoding = "utf-16",
  supports_method = function() return true end,
  request = function(_, method, params, cb)
    if method == "textDocument/definition" then
      cb(nil, { uri = uri, range = { start = { line = 0, character = 6 } } })
    elseif method == "textDocument/references" then
      cb(nil, {
        { uri = other_uri, range = { start = { line = 4, character = 9 } } },
        { uri = other_uri, range = { start = { line = 4, character = 9 } } },
        { uri = test_uri, range = { start = { line = 4, character = 9 } } },
      })
    elseif method == "textDocument/prepareCallHierarchy" then
      if params.position.line == 0 then cb(nil, {})
      else
        cb(nil, { { name = "outer", kind = 12, uri = uri,
          selectionRange = { start = { line = 2, character = 15 } } } })
      end
    elseif method == "callHierarchy/outgoingCalls" then
      if empty_calls then
        empty_responses = empty_responses + 1
        cb(nil, {})
        if empty_responses == 2 then vim.schedule(function() empty_done = true end) end
        return
      end
      cb(nil, { { to = { name = "remote", kind = 12, uri = test_uri,
        selectionRange = { start = { line = 0, character = 15 } },
        range = { start = { line = 0, character = 0 } } },
        fromRanges = { { start = { line = 3, character = 9 } } } }, { to = { name = "remote", kind = 12, uri = other_uri,
        selectionRange = { start = { line = 0, character = 15 } },
        range = { start = { line = 0, character = 0 } } },
        fromRanges = { { start = { line = 3, character = 9 } } } } })
    elseif method == "callHierarchy/incomingCalls" then
      if empty_calls then
        empty_responses = empty_responses + 1
        cb(nil, {})
        if empty_responses == 2 then vim.schedule(function() empty_done = true end) end
        return
      end
      cb(nil, { { from = { name = "remote", kind = 12, uri = test_uri,
        selectionRange = { start = { line = 0, character = 15 } },
        range = { start = { line = 0, character = 0 } } },
        fromRanges = { { start = { line = 4, character = 9 } } } }, { from = { name = "remote", kind = 12, uri = other_uri,
        selectionRange = { start = { line = 0, character = 15 } },
        range = { start = { line = 0, character = 0 } } },
        fromRanges = { { start = { line = 4, character = 9 } } } } })
    else
      cb({ message = "unexpected method " .. method })
    end
  end,
}
vim.lsp.get_clients = function() return { client } end
local glance = require("glance")
glance.setup({ width = 48, max_depth = 3 })

local function wait_for(text)
  assert(vim.wait(500, function()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n")
          :find(text, 1, true) then return true end
    end
    return false
  end), "Missing " .. text)
end

local function conversation()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.bo[buf].filetype == "markdown" and vim.bo[buf].buftype == "nofile" then
      return win, vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
  end
  error("Missing Markdown conversation")
end

-- A variable use resolves to its declaration, and references across files open by default.
vim.api.nvim_win_set_cursor(0, { 4, 10 })
local origin = vim.api.nvim_get_current_win()
glance.open()
wait_for("references (1)")
wait_for("return nested()")
local view = vim.api.nvim_get_current_win()
for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(0, "n")) do
  assert(mapping.lhs ~= "l" and mapping.lhs ~= "o" and mapping.lhs ~= "i")
end
local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local mentions = 0
for _, line in ipairs(lines) do
  if line:find("use  VALUE", 1, true) then mentions = mentions + 1 end
end
assert(mentions == 1, "duplicate references should not appear in the tree")
assert(not table.concat(lines, "\n"):find("other.lua:", 1, true))
assert(lines[2]:find("VALUE"))
assert(lines[2]:find("variable  VALUE", 1, true), lines[2])
local reference_line
for i, line in ipairs(lines) do
  if line:find("use  VALUE", 1, true) then reference_line = i; break end
end
assert(reference_line)
vim.api.nvim_win_set_cursor(view, { reference_line, 0 })
vim.api.nvim_feedkeys("\r", "x", false)
assert(vim.api.nvim_get_current_win() == view)
assert(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(origin)) == other)
assert(vim.api.nvim_win_get_cursor(origin)[1] == 5)
local selection = vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().glance_selection,
  0, -1, { details = true })
assert(selection[1] and selection[1][2] == reference_line - 1
  and selection[1][4].line_hl_group == "GlanceSelected")
local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(origin),
  vim.api.nvim_get_namespaces().glance_jump,
  0, -1, { details = true })
assert(marks[1] and marks[1][2] == 4 and marks[1][4].line_hl_group == "GlanceJumpLine")
vim.api.nvim_win_set_cursor(view, { 2, 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(view) })
assert(#vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(view),
  vim.api.nvim_get_namespaces().glance_selection, 0, -1, {}) == 0)
vim.api.nvim_win_set_cursor(view, { reference_line, 0 })
vim.api.nvim_feedkeys("\r", "x", false)
assert(vim.api.nvim_get_current_win() == view)
vim.api.nvim_feedkeys("\r", "x", false)
assert(vim.api.nvim_get_current_win() == origin)
assert(#vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(view),
  vim.api.nvim_get_namespaces().glance_selection, 0, -1, {}) == 0)
vim.api.nvim_set_current_win(view)
vim.api.nvim_win_set_cursor(view, { reference_line, 0 })
vim.api.nvim_feedkeys("d", "x", false)
assert(vim.wait(100, function() return vim.api.nvim_buf_get_name(0) == path end))
assert(vim.api.nvim_win_get_cursor(0)[1] == 1)
marks = vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().glance_jump,
  0, -1, { details = true })
assert(marks[1] and marks[1][2] == 0)
glance.close()

-- The function's call sections are populated without expanding or toggling anything.
vim.api.nvim_win_set_cursor(0, { 3, 16 })
glance.open()
wait_for("calls (1)")
wait_for("called by (1)")
wait_for("remote")
lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local groups = {}
local colored = {}
for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().glance,
  0, -1, { details = true })) do
  groups[mark[4].hl_group] = true
  colored[mark[2] + 1] = colored[mark[2] + 1] or {}
  colored[mark[2] + 1][mark[4].hl_group] = true
end
assert(groups.GlanceOutgoing and groups.GlanceIncoming)
for i, line in ipairs(lines) do
  if line:find("calls (1)", 1, true) and lines[i + 1] and lines[i + 1]:find("remote") then
    assert(colored[i + 1].GlanceOutgoing)
  elseif line:find("called by (1)", 1, true) and lines[i + 1] and lines[i + 1]:find("remote") then
    assert(colored[i + 1].GlanceIncoming)
  end
end
assert(table.concat(lines, "\n"):find("function  outer", 1, true))
assert(table.concat(lines, "\n"):find("function  remote", 1, true))
local call_line
for i, line in ipairs(lines) do
  if line:find("function  remote", 1, true) then call_line = i; break end
end
assert(call_line)
assert(not table.concat(lines, "\n"):find(" ← ", 1, true))
view = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_cursor(view, { call_line, 0 })
vim.api.nvim_feedkeys("d", "x", false)
assert(vim.wait(100, function() return vim.api.nvim_buf_get_name(0) == other end))
assert(vim.api.nvim_win_get_cursor(0)[1] == 1)
vim.api.nvim_set_current_win(view)
vim.api.nvim_win_set_cursor(view, { call_line, 0 })
vim.api.nvim_feedkeys("\r", "x", false)
assert(vim.api.nvim_get_current_win() == view)
assert(vim.api.nvim_win_get_cursor(origin)[1] == 4)
vim.api.nvim_feedkeys("\r", "x", false)
assert(vim.wait(100, function() return vim.api.nvim_buf_get_name(0) == path end))
assert(vim.api.nvim_win_get_cursor(0)[1] == 4)
glance.close()

-- Empty outgoing/incoming relationships must not leave section markers behind.
empty_calls = true
vim.api.nvim_win_set_cursor(0, { 3, 16 })
glance.open()
assert(vim.wait(500, function() return empty_done end))
lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
for _, line in ipairs(lines) do
  assert(not line:find("calls (", 1, true) and not line:find("called by (", 1, true))
end
glance.close()

-- Exact token selection works even without an LSP (e.g. a keyword).
vim.lsp.get_clients = original_clients
vim.api.nvim_win_set_cursor(0, { 4, 2 })
local keyword = symbols.at_cursor(0, 3, 2)
assert(keyword and keyword.name == "return", keyword and keyword.name)
glance.open()
assert(vim.api.nvim_buf_get_lines(0, 1, 2, false)[1]:find("return"))
local ai = require("glance.ai")
local original_summary = ai.summarize
ai.summarize = function(_, cb)
  cb("A longer summary that must wrap within the available width of this view.")
end
vim.api.nvim_feedkeys("s", "x", false)
wait_for("A longer summary")
assert(table.concat(select(2, conversation()), "\n"):find("A longer summary", 1, true))
vim.api.nvim_win_set_width(0, 24)
vim.api.nvim_exec_autocmds("WinResized", {})
for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
  assert(vim.fn.strdisplaywidth(line) <= 24, line)
end
ai.summarize = original_summary
glance.close()

-- Pending generations animate, accept streamed text and opt-in reasoning, then settle.
vim.api.nvim_win_set_cursor(0, { 4, 2 })
glance.open()
local finish_summary, send_progress
ai.summarize = function(_, cb, _, _, progress)
  finish_summary, send_progress = cb, progress
end
vim.api.nvim_feedkeys("s", "x", false)
assert(vim.wo[conversation()].winbar:find("Generating…", 1, true))
local tree_cursor = vim.api.nvim_win_get_cursor(0)
local first_frame = vim.wo[conversation()].winbar
assert(vim.wait(500, function()
  return vim.wo[conversation()].winbar ~= first_frame
end), "spinner did not animate")
assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), tree_cursor),
  "spinner moved the tree cursor")
send_progress({ status = "Writing answer…", text = "Partial summary", reasoning = "Model note",
  steps = { { kind = "tool", text = "read · src/" .. string.rep("long-directory/", 4) },
    { kind = "reasoning", text = "Model note" }, { kind = "text", text = "Partial summary" } } })
wait_for("Partial summary")
wait_for("Model note")
local chat_win = conversation()
local chat_cursor = vim.api.nvim_win_get_cursor(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 2, 0 })
assert(vim.wait(350, function()
  return vim.api.nvim_win_get_cursor(chat_win)[1] == 2
end), "streaming moved the conversation cursor")
vim.api.nvim_win_set_cursor(chat_win, chat_cursor)
vim.api.nvim_win_set_width(0, 20)
vim.api.nvim_exec_autocmds("WinResized", {})
for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
  assert(vim.fn.strdisplaywidth(line) <= 20, line)
end
local small_win = conversation()
assert(vim.wo[small_win].winbar:find("read · src/", 1, true))
vim.api.nvim_feedkeys("R", "x", false)
assert(not table.concat(select(2, conversation()), "\n"):find("Model note", 1, true))
finish_summary("Final summary")
wait_for("Final summary")
assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("Glance", 1, true))
send_progress({ status = "Late", text = "Stale summary", reasoning = "" })
assert(not table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("Stale summary", 1, true))
ai.summarize = original_summary
glance.close()
send_progress({ status = "Late", text = "Closed", reasoning = "" })

-- Symbol questions use the shared composer and keep answers in the Markdown chat.
vim.cmd("edit " .. vim.fn.fnameescape(other))
vim.bo.filetype = "lua"
vim.api.nvim_win_set_cursor(0, { 1, 16 })
glance.open()
view = vim.api.nvim_get_current_win()
local original_ask = ai.ask
local function ask_scoped(question)
  vim.api.nvim_set_current_win(view)
  vim.api.nvim_feedkeys("a", "x", false)
  assert(vim.bo.filetype == "glance_input")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { question })
  vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
end
local last_symbol, asked = nil, 0
ai.ask = function(symbol, question, _, cb)
  last_symbol, asked = symbol.name, asked + 1
  if asked == 3 then cb(nil, "Provider unavailable")
  else cb("# Heading\n- **bold** and `code`\n```lua\n  return 42\n```") end
end
for _, question in ipairs({ "What does this do?", "Why return nested?", "Will this fail?", "Will this fail?" }) do
  vim.api.nvim_win_set_cursor(view, { 2, 0 })
  ask_scoped(question)
end
vim.api.nvim_set_current_win(view)
chat_win, lines = conversation()
local count = 0
for _, line in ipairs(lines) do
  if line:find("> Will this fail?", 1, true) then count = count + 1 end
end
assert(count == 2, "failed question and its retry should both appear in the session chat")
assert(table.concat(lines, "\n"):find("- **bold** and `code`", 1, true))
assert(vim.bo[vim.api.nvim_win_get_buf(chat_win)].filetype == "markdown")
local roles = { You = 0, Assistant = 0 }
for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(chat_win),
    vim.api.nvim_get_namespaces().glance_chat, 0, -1, {})) do
  local label = lines[mark[2] + 1]
  if roles[label] then roles[label] = roles[label] + 1 end
end
assert(roles.You == 4 and roles.Assistant == 4, "every turn has two highlighted roles")
local answer_line
for i, line in ipairs(lines) do
  if line:find("return 42", 1, true) then answer_line = i; break end
end
assert(answer_line)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.api.nvim_feedkeys("v", "x", false)
assert(vim.bo.filetype == "markdown")
assert(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("# Heading", 1, true))
vim.api.nvim_set_current_win(view)
assert(vim.bo.filetype == "glance")
vim.api.nvim_win_set_width(0, 24)
vim.api.nvim_exec_autocmds("WinResized", {})
for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
  assert(vim.fn.strdisplaywidth(line) <= 24, line)
end
lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local nested_line
for i, line in ipairs(lines) do
  if line:find("function  nested", 1, true) then nested_line = i; break end
end
assert(nested_line)
vim.api.nvim_win_set_cursor(0, { nested_line, 0 })
ask_scoped("What about nested?")
assert(last_symbol == "nested")
ai.ask = original_ask
glance.close()

-- Symbol requests carry a location, not a pasted definition.
local transport = require("glance.transport")
local original_request = transport.request
local submitted
transport.request = function(_, method, input, cb)
  if method == "sessionsCreate" then return cb({ sessionID = "ses_smoke" }) end
  submitted = { method = method, input = input }
  cb({ text = "Answer." })
end
local result
local symbol = symbols.at_location(other, 1, 15, "utf-16")
ai.ask(symbol, "Follow-up?", {}, function(answer) result = answer end, nil,
  ai.conversation(vim.fn.getcwd(), "openai/gpt-6-sol"))
assert(vim.wait(100, function() return result ~= nil end))
assert(result == "Answer.")
assert(submitted.method == "ask" and submitted.input.question == "Follow-up?")
assert(submitted.input.target.path == vim.fn.fnamemodify(other, ":."))
assert(submitted.input.target.snapshot == nil)
transport.request = original_request
vim.cmd("edit tests/fixtures/symbols.lua")
glance.open()
assert(vim.bo.filetype == "markdown", "Test files should open project chat without a tree")
glance.close()
vim.fn.delete(fixture_dir, "rf")
print("glance smoke test passed")
