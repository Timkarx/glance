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
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find(text, 1, true) ~= nil
  end), "Missing " .. text)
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
vim.api.nvim_win_set_width(0, 24)
vim.api.nvim_exec_autocmds("WinResized", {})
for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
  if line:find("│", 1, true) then assert(vim.fn.strdisplaywidth(line) <= 24) end
end
ai.summarize = original_summary
glance.close()

-- Questions and follow-ups appear inline and keep separate per-symbol histories.
vim.cmd("edit " .. vim.fn.fnameescape(other))
vim.bo.filetype = "lua"
vim.api.nvim_win_set_cursor(0, { 1, 16 })
glance.open()
local original_input, original_ask = vim.ui.input, ai.ask
local inputs = { "What does this do?", "Why return nested?", "Will this fail?", "Will this fail?" }
local histories, defaults = {}, {}
vim.ui.input = function(options, cb)
  defaults[#defaults + 1] = options.default
  cb(table.remove(inputs, 1))
end
ai.ask = function(_, question, turns, cb)
  histories[#histories + 1] = #turns
  if question == "Will this fail?" and #histories == 3 then cb(nil, "Provider unavailable")
  elseif #histories == 1 then cb("# Heading\n- **bold** and `code`\n```lua\n  return 42\n```")
  else cb("This response explains the selected function and wraps in the narrow view.", nil) end
end
for _, expected in ipairs({ "What does this do?", "Why return nested?", "Provider unavailable",
    "Will this fail?" }) do
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.api.nvim_feedkeys("a", "x", false)
  wait_for(expected)
end
assert(vim.deep_equal(histories, { 0, 1, 2, 2 }))
assert(defaults[4] == "Will this fail?")
lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local count = 0
for _, line in ipairs(lines) do
  if line:find("? Will this fail?", 1, true) then count = count + 1 end
end
assert(count == 1)
assert(table.concat(lines, "\n"):find("• bold and code", 1, true))
local formatting = {}
for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().glance,
  0, -1, { details = true })) do
  formatting[mark[4].hl_group] = true
end
assert(formatting.GlanceMarkdownHeading and formatting.GlanceMarkdownStrong
  and formatting.GlanceMarkdownInlineCode and formatting.GlanceMarkdownCode)
local answer_line
for i, line in ipairs(lines) do
  if line:find("return 42", 1, true) then answer_line = i; break end
end
assert(answer_line)
vim.api.nvim_win_set_cursor(0, { answer_line, 0 })
vim.api.nvim_feedkeys("v", "x", false)
assert(vim.bo.filetype == "markdown")
assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "# Heading")
assert(vim.api.nvim_buf_get_lines(0, 2, 3, false)[1] == "```lua")
vim.api.nvim_feedkeys("q", "x", false)
assert(vim.bo.filetype == "glance")
vim.api.nvim_win_set_width(0, 24)
vim.api.nvim_exec_autocmds("WinResized", {})
for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
  if line:find("? ", 1, true) or line:find("│ ", 1, true) then
    assert(vim.fn.strdisplaywidth(line) <= 24)
  end
end
lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local nested_line
for i, line in ipairs(lines) do
  if line:find("function  nested", 1, true) then nested_line = i; break end
end
assert(nested_line)
vim.api.nvim_win_set_cursor(0, { nested_line, 0 })
vim.ui.input = function(_, cb) cb("What about nested?") end
vim.api.nvim_feedkeys("a", "x", false)
assert(histories[#histories] == 0)
vim.ui.input, ai.ask = original_input, original_ask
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
local excluded = vim.api.nvim_get_current_win()
glance.open()
assert(vim.api.nvim_get_current_win() == excluded and vim.bo.filetype ~= "glance",
  "Opening a test file must not create a function tree")
vim.fn.delete(fixture_dir, "rf")
print("glance smoke test passed")
