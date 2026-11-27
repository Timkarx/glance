local symbols = require("glance.symbols")

local M = {}

function M.is_test(path)
  if type(path) ~= "string" then return false end
  local normalized = "/" .. path:lower():gsub("\\", "/") .. "/"
  for _, directory in ipairs({ "test", "tests", "__tests__", "spec", "specs", "e2e" }) do
    if normalized:find("/" .. directory .. "/", 1, true) then return true end
  end
  local name = path:lower():gsub("\\", "/"):match("([^/]+)$") or ""
  return name:match("%.test%.[^.]+$") ~= nil
    or name:match("%.spec%.[^.]+$") ~= nil
    or name:match("^test_") ~= nil
    or name:match("^spec_") ~= nil
    or name:match("_test%.[^.]+$") ~= nil
    or name:match("_spec%.[^.]+$") ~= nil
end

local function within(root, path)
  return path:sub(1, #root + 1) == root .. "/"
end

local function matches_name(proposed, actual)
  if type(proposed) ~= "string" or proposed == "" then return false end
  -- Models often include the owning class or module; Tree-sitter returns the
  -- declaration's local name. Accept only an exact final identifier.
  return proposed == actual or proposed:match("[%.:]([^%.:]+)$") == actual
end

function M.parse(text, directory)
  if type(text) ~= "string" or #text > 32000 then return nil, "Trace response is too large" end
  local payload = vim.trim(text):match("^```json%s*(.-)%s*```$")
    or vim.trim(text):match("^```%s*(.-)%s*```$") or text
  local ok, data = pcall(vim.json.decode, payload)
  if not ok or type(data) ~= "table" or type(data.nodes) ~= "table"
      or type(data.edges) ~= "table" or #data.nodes > 20 or #data.edges > 40 then
    return nil, "OpenCode did not return a valid Glance trace"
  end
  local root = vim.uv.fs_realpath(directory)
  if not root then return nil, "Repository directory is unavailable" end
  local by_id, order, edges, incoming = {}, {}, {}, {}
  for _, item in ipairs(data.nodes) do
    if type(item) == "table" and type(item.id) == "string" and type(item.path) == "string"
        and not M.is_test(item.path)
        and item.path:sub(1, 1) ~= "/" and type(item.line) == "number" and item.line >= 1
        and item.line % 1 == 0 and item.line <= 1000000 and type(item.character) == "number"
        and item.character >= 0 and item.character % 1 == 0 and item.character < 100000
        and not by_id[item.id] then
      local path = vim.uv.fs_realpath(directory .. "/" .. item.path)
      if path and within(root, path) and not M.is_test(path)
          and vim.fn.filereadable(path) == 1 then
        local valid, symbol = pcall(symbols.at_location, path, item.line, item.character, "utf-16")
        if type(item.name) == "string" and (not valid or not symbol
            or not matches_name(item.name, symbol.name)) then
          -- Models frequently point to the declaration keyword instead of its name.
          local buf = vim.fn.bufadd(path)
          vim.fn.bufload(buf)
          local line = vim.api.nvim_buf_get_lines(buf, item.line - 1, item.line, false)[1] or ""
          local short_name = item.name:match("[%.:]([^%.:]+)$") or item.name
          local start = line:find(short_name, 1, true)
          if start then
            local character = vim.str_utfindex(line, "utf-16", start - 1)
            valid, symbol = pcall(symbols.at_location, path, item.line, character, "utf-16")
          end
        end
        if valid and symbol and not symbol.keyword and matches_name(item.name, symbol.name)
            and symbol.row + 1 == item.line then
          local kind = symbol.node and symbol.node:type() or ""
          if kind:find("function", 1, true) or kind:find("method", 1, true)
              or kind:find("constructor", 1, true) then
            by_id[item.id] = {
              kind = "proposal", name = symbol.name, type_label = symbol.type_label, path = path,
              line = symbol.name_row + 1, col = symbol.name_col,
              source = symbol, children = {},
            }
            order[#order + 1] = item.id
          end
        end
      end
    end
  end
  if #order == 0 then return nil, "Trace contains no resolvable repository functions" end
  for _, edge in ipairs(data.edges) do
    if type(edge) == "table" and edge.kind == "calls" and by_id[edge.from] and by_id[edge.to] then
      edges[edge.from] = edges[edge.from] or {}
      edges[edge.from][#edges[edge.from] + 1] = {
        to = edge.to, reason = type(edge.reason) == "string" and edge.reason:sub(1, 300) or "",
      }
      incoming[edge.to] = true
    end
  end
  local function build(id, visited, depth, reason)
    local symbol = by_id[id]
    local node = {
      kind = symbol.kind, name = symbol.name, type_label = symbol.type_label, path = symbol.path,
      line = symbol.line, col = symbol.col, source = symbol.source, children = {},
      proposed_reason = reason,
      summary = reason and ("AI-proposed connection (unverified): " .. reason) or nil,
    }
    if depth >= 5 then return node end
    local next_visited = vim.tbl_extend("force", {}, visited)
    next_visited[id] = true
    for _, edge in ipairs(edges[id] or {}) do
      if not next_visited[edge.to] then
        node.children[#node.children + 1] = build(edge.to, next_visited, depth + 1, edge.reason)
      end
    end
    return node
  end
  local roots = {}
  for _, id in ipairs(order) do
    if not incoming[id] then roots[#roots + 1] = build(id, {}, 0) end
  end
  if #roots == 0 then roots[1] = build(order[1], {}, 0) end
  return {
    name = "AI trace: " .. (type(data.title) == "string" and data.title:sub(1, 60) or "Call graph"),
    kind = "section", children = roots,
  }
end

-- A model's edge is never treated as fact unless the language server reports it.
function M.verify(tree, cb)
  local calls = require("glance.calls")
  local parents = {}
  local function collect(node)
    if node.kind == "proposal" and #node.children > 0 then parents[#parents + 1] = node end
    for _, child in ipairs(node.children or {}) do collect(child) end
  end
  collect(tree)
  if #parents == 0 then return cb() end
  local remaining = #parents
  local function done()
    remaining = remaining - 1
    if remaining == 0 then cb() end
  end
  for _, parent in ipairs(parents) do
    calls.prepare(parent.source, function(entry)
      if not entry then return done() end
      calls.expand(entry, "outgoing", function(found)
        for _, child in ipairs(parent.children) do
          for _, candidate in ipairs(found or {}) do
            if child.path == candidate.path and child.line == candidate.line then
              child.verified = true
              child.summary = "LSP-verified call: " .. (child.proposed_reason or "")
              break
            end
          end
        end
        done()
      end)
    end)
  end
end

return M
