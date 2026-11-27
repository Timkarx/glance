vim.opt.runtimepath:append(vim.fn.getcwd())
vim.cmd("edit tests/fixtures/symbols.lua")
vim.bo.filetype = "lua"

local ai = require("glance.ai")
local transport = require("glance.transport")
local symbols = require("glance.symbols")
local trace = require("glance.trace")
local sessions = require("glance.sessions")
local root = vim.fn.getcwd()
local trace_line
for line, text in ipairs(vim.fn.readfile(root .. "/lua/glance/trace.lua")) do
  if text:find("function M.parse(", 1, true) then trace_line = line; break end
end
assert(trace_line)
local index = vim.fn.tempname() .. "/sessions.json"
sessions.path = function() return index end
local symbol = assert(symbols.at_location(root .. "/tests/fixtures/symbols.lua", 3, 15, "utf-16"))
local requests, records = {}, {}
transport.request = function(directory, method, input, cb)
  assert(directory == root, "wrong location: " .. directory)
  requests[#requests + 1] = { method = method, input = input }
  if method == "sessionsCreate" then
    records[1] = { id = "ses_glance_test", title = "Glance", updated = os.time() }
    return cb({ sessionID = "ses_glance_test" })
  elseif method == "sessionsList" then return cb({ sessions = records })
  elseif method == "sessionsAttach" then return cb({ sessionID = input.sessionID })
  elseif method == "sessionsHistory" then return cb({ messages = {
    { role = "user", text = "Previous question" },
    { role = "assistant", text = "Previous answer" },
  } })
  elseif method == "ask" or method == "summarize" then return cb({ text = "Repo-aware answer." })
  elseif method == "trace" then return cb({
    title = "Trace", nodes = { { id = "start", path = "lua/glance/trace.lua",
      line = trace_line, character = 11, name = "M.parse" } }, edges = {},
  })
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
ai.trace(symbol, "Follow run", conversation, function(text, err)
  assert(not text and err == "Function traces exclude test files")
end)
assert(#requests == 3, "Test symbols must not start a trace request")
local trace_symbol = assert(symbols.at_location(root .. "/lua/glance/trace.lua", trace_line, 11, "utf-16"))
ai.trace(trace_symbol, "Follow run", conversation, function(text)
  assert(trace.parse(text, root))
end)
assert(requests[4].method == "trace" and requests[4].input.question == "Follow run")
ai.ask_repo(conversation, "What is this repository?", function(text)
  assert(vim.json.decode(text).answer == "A repository answer")
end)

local restored = ai.conversation(root)
ai.attach(restored, "ses_glance_test", function(ok) assert(ok) end)
assert(restored.id == conversation.id)
assert(requests[#requests].method == "sessionsAttach")

local trace_root = vim.fn.tempname()
vim.fn.mkdir(trace_root .. "/src", "p")
vim.fn.mkdir(trace_root .. "/tests", "p")
trace_root = assert(vim.uv.fs_realpath(trace_root))
vim.fn.writefile(vim.fn.readfile(root .. "/tests/fixtures/symbols.lua"), trace_root .. "/src/symbols.lua")
vim.fn.writefile(vim.fn.readfile(root .. "/tests/fixtures/other.lua"), trace_root .. "/src/other.lua")
vim.fn.writefile(vim.fn.readfile(root .. "/tests/fixtures/other.lua"), trace_root .. "/tests/other.lua")
assert(trace.is_test("tests/other.lua") and trace.is_test("src/thing.test.ts")
  and trace.is_test("src/test_helper.py") and not trace.is_test("src/other.lua"))
local graph = vim.json.encode({
  title = "dispatch to implementation",
  nodes = {
    { id = "caller", path = "src/symbols.lua", line = 3,
      character = 0, name = "Module.outer" },
    { id = "dispatcher", path = "src/other.lua", line = 1,
      character = 0, name = "Service:remote" },
    { id = "target", path = "src/other.lua", line = 2,
      character = 0, name = "Service.nested" },
    { id = "test", path = "tests/other.lua", line = 1, character = 0, name = "remote" },
  },
  edges = {
    { from = "caller", to = "dispatcher", kind = "calls", reason = "dispatch" },
    { from = "dispatcher", to = "target", kind = "calls", reason = "indirect call" },
    { from = "caller", to = "test", kind = "calls", reason = "test call" },
  },
})
local tree = assert(trace.parse(graph, trace_root))
assert(#tree.children == 1 and #tree.children[1].children == 1)
assert(tree.children[1].children[1].children[1].name == "nested")
assert(tree.children[1].children[1].children[1].summary:find("unverified"))
assert(not trace.parse("not JSON", trace_root))
assert(not trace.parse('{"nodes":[{"id":"bad","path":"../other.lua","line":1,"character":0}],"edges":[]}', trace_root))
assert(not trace.parse(vim.json.encode({ nodes = {
  { id = "only", path = "tests/other.lua", line = 1, character = 0, name = "remote" },
}, edges = {} }), trace_root))
local calls = require("glance.calls")
local prepare, expand = calls.prepare, calls.expand
calls.prepare = function(_, cb) cb({}) end
calls.expand = function(_, _, cb)
  cb({ { path = trace_root .. "/src/other.lua", line = 1 } })
end
trace.verify(tree, function() end)
assert(tree.children[1].children[1].verified)
assert(not tree.children[1].children[1].children[1].verified)
calls.prepare, calls.expand = prepare, expand
vim.fn.delete(trace_root, "rf")

-- The old Neovim index is read for migration but never deleted.
assert(sessions.remember(root, "ses_older", "Old Glance"))
local glance = require("glance")
glance.setup()
local original_select = vim.ui.select
local choices
vim.ui.select = function(options, _, cb)
  choices = options
  for _, option in ipairs(options) do
    if option.record and option.record.id == conversation.id then
      return cb(option) -- existing server-backed session
    end
  end
  error("Server-backed session is missing from the picker")
end
vim.cmd("edit lua/glance/trace.lua")
vim.api.nvim_win_set_cursor(0, { trace_line, 11 })
glance.open()
assert(choices and #choices == 4) -- new, import, server session, legacy session
assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("AI:" .. conversation.id:sub(-8), 1, true))
vim.api.nvim_feedkeys("]", "x", false)
assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("History", 1, true))
assert(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("Previous answer", 1, true))
assert(vim.fn.filereadable(index) == 1)
vim.ui.select = function(options, _, cb) cb(options[1]) end
vim.api.nvim_feedkeys("S", "x", false)
assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("AI:new", 1, true))
vim.ui.select = original_select
glance.close()
print("glance session test passed")
