vim.opt.runtimepath:append(vim.fn.getcwd())
local fixture_dir = vim.fn.getcwd() .. "/glance-fixture-" .. vim.fn.getpid()
vim.fn.mkdir(fixture_dir, "p")
local fixture = fixture_dir .. "/tree.lua"
vim.fn.writefile(vim.fn.readfile("tests/fixtures/tree.lua"), fixture)
vim.cmd("edit " .. vim.fn.fnameescape(fixture))
vim.bo.filetype = "lua"

local symbols = require("glance.symbols")
local calls = require("glance.calls")
assert(symbols.lsp_kind(6) == "method")
assert(symbols.lsp_kind(12) == "function")
assert(symbols.lsp_kind(nil) == nil)
local symbol = assert(symbols.at_cursor(0, 0, 16))
assert(symbol.name == "invoke")
local children = symbols.children(symbol)
assert(#children == 1 and children[1].name == "nested",
  "Only nested definitions should appear beneath a function, not its local bindings")

local original_clients = vim.lsp.get_clients
local uri = vim.uri_from_bufnr(0)
vim.lsp.get_clients = function()
  return { {
    offset_encoding = "utf-16",
    supports_method = function() return true end,
    request = function(_, method, _, cb)
      assert(method == "textDocument/references")
      local location = { uri = uri, range = { start = { line = 2, character = 17 } } }
      cb(nil, { location, location, {
        uri = uri, range = { start = { line = 0, character = 15 } },
      } })
    end,
  } }
end
local references
calls.references(symbol, function(items) references = items end)
assert(vim.wait(500, function() return references ~= nil end))
assert(#references == 1, "Duplicate and declaration references should be hidden")
vim.lsp.get_clients = original_clients

-- A call reached through the outgoing branch must not bounce back into its
-- incoming callers (and vice versa) at larger configured depths.
local original_prepare, original_expand, original_references = calls.prepare, calls.expand, calls.references
local path = vim.api.nvim_buf_get_name(0)
local expanded = {}
calls.references = function(_, cb) cb({}) end
calls.prepare = function(item, cb)
  cb({ item = { name = item.name }, buf = item.buf, client = { offset_encoding = "utf-16" } })
end
calls.expand = function(entry, direction, cb)
  expanded[#expanded + 1] = entry.item.name .. ":" .. direction
  if entry.item.name ~= "invoke" then return cb({}) end
  cb({ {
    kind = "call", type_label = "call", name = direction == "outgoing" and "callee" or "caller",
    path = path, line = 4, col = 17,
    site_path = path, site_line = 7, site_col = 9, context = "callee()",
    entry = { item = {
      name = direction == "outgoing" and "callee" or "caller",
      selectionRange = { start = { line = 3, character = 17 } },
    }, buf = 0, client = { offset_encoding = "utf-16" } },
  } })
end
require("glance").setup({ max_depth = 5 })
vim.api.nvim_win_set_cursor(0, { 1, 16 })
require("glance").open()
assert(vim.wait(500, function()
  local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  return text:find("callee", 1, true) and text:find("caller", 1, true)
end))
local rendered = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
assert(rendered:find("\nfunction  invoke", 1, true))
assert(rendered:find("\n  function  nested", 1, true))
assert(rendered:find("\n  calls (1)", 1, true))
assert(rendered:find("\n    call  callee", 1, true))
assert(rendered:find("call  callee", 1, true)) -- no LSP kind in this fixture
assert(rendered:find("call  callee  callee()", 1, true))
assert(not rendered:find(path, 1, true) and not rendered:find(" ← ", 1, true))
local tree_lines = vim.api.nvim_buf_get_lines(0, 1, -1, false)
local tree_text = table.concat(tree_lines, "\n")
assert(not tree_text:find("◆", 1, true) and not tree_text:find("•", 1, true))
vim.api.nvim_win_set_width(0, 24)
vim.api.nvim_exec_autocmds("WinResized", {})
local narrow = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local call_row
for index, line in ipairs(narrow) do
  if line:find("callee", 1, true) and line:find("call", 1, true) then
    call_row = index
    assert(line:match("^    call"), "wrapped call must retain its depth")
    break
  end
end
assert(call_row and narrow[call_row + 1]:match("^    callee%(%)"),
  "wrapped call continuation must retain its depth")
for _, line in ipairs(narrow) do
  assert(vim.fn.strdisplaywidth(line) <= 24, line)
end
assert(not vim.tbl_contains(expanded, "callee:incoming"))
assert(not vim.tbl_contains(expanded, "caller:outgoing"))
require("glance").close()
calls.prepare, calls.expand, calls.references = original_prepare, original_expand, original_references
vim.fn.delete(fixture_dir, "rf")
print("glance tree test passed")
