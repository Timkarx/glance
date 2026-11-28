vim.opt.runtimepath:append(vim.fn.getcwd())
local views = require("glance.views")
local calls = require("glance.calls")
local path = vim.fn.tempname() .. ".c"
vim.fn.writefile({ "struct Pair {", "  char flag;", "  int value;", "};" }, path)
local root = vim.uv.fs_realpath(vim.fs.dirname(path))
local loc = { path = vim.fs.basename(path), line = 1, character = 7 }
local function build(kind, data)
  data.title = "Example"
  return views.build({ kind = kind, data = data }, root, { max_results = 10, max_depth = 3 }, function() return true end)
end
local items = { { label = "Type", location = loc }, { label = "Member", location = { path = loc.path, line = 3 } } }
local groups = build("locations", { locations = items }).children
assert(#groups == 1 and #groups[1].children == 2)
assert(groups[1].children[2].detail == "3  int value;")
local steps = build("walkthrough", { steps = items }).children
assert(steps[2].description == "Member" and steps[2].line == 3)
local item = { symbol = "Pair", label = "Stores the fields", environment = "Server",
  location = { path = loc.path, startLine = 1, endLine = 4 } }
local step = build("walkthrough", { steps = { item } }).children[1]
local entry = build("locations", { locations = { item } }).children[1].children[1]
assert(entry.name == "Pair" and entry.description == "Stores the fields" and entry.detail == "1–4  struct Pair {")
assert(step.name == "1. Pair" and step.description == "Stores the fields" and step.detail == "[Server] " .. loc.path .. ":1–4")
assert(step.line == 1 and step.end_line == 4)
item.location.endLine = 5
assert(build("locations", { locations = { item } }).children[1].children[1].kind == "section")
local diagram = build("diagram", { nodes = { { id = "a", label = "A" }, { id = "b", label = "B", location = loc } },
  edges = { { from = "a", to = "b", label = "contains" } } })
assert(diagram.children[1].children[1].path == vim.uv.fs_realpath(path))
local fields = build("type_layout", { location = loc, mode = "bytes" }).children[1].children
assert(fields[1].name == "char flag;" and fields[2].name == "int value;", vim.inspect(fields))
assert(fields[3].name == "Compiler layout unavailable")
calls.prepare = function(symbol, cb) assert(symbol.name_col == 7); cb({}) end
calls.expand = function(_, direction, cb)
  assert(direction == "incoming")
  cb({ { name = "caller", path = path, line = 3, col = 2 } })
end
local tree = build("call_tree", { location = loc, direction = "callers" })
assert(tree.children[1].children[1].name == "caller")
vim.fn.delete(path)
assert(build("walkthrough", { steps = items }).children[1].kind == "section")
print("glance tool views test passed")
