local calls = require("glance.calls")
local M = {}

local function section(name)
  return { kind = "section", name = name, children = {} }
end

-- Resolve again when rendering: the file (or its symlink) may have changed since the turn.
local function link(directory, loc, label)
  if not loc then return section(label) end
  local path = vim.uv.fs_realpath(directory .. "/" .. loc.path)
  local base = path and vim.fs.basename(path) or ""
  local stat = path and vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" or path:sub(1, #directory + 1) ~= directory .. "/"
      or base:match("%.env$") or base:match("%.env%.") or vim.fn.filereadable(path) ~= 1 then
    return section(label .. " (source unavailable)")
  end
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  if vim.bo[buf].filetype == "" then vim.bo[buf].filetype = vim.filetype.match({ filename = path }) or "" end
  local line = loc.startLine or loc.line
  local last = loc.endLine or line
  if last < line or last > vim.api.nvim_buf_line_count(buf) then return section(label .. " (range unavailable)") end
  local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1]
  if not text or (loc.character or 0) > vim.str_utfindex(text, "utf-16") then
    return section(label .. " (position unavailable)")
  end
  return { kind = "location", name = label, type_label = "↳", path = path, buf = buf,
    line = line, end_line = loc.endLine, col = vim.str_byteindex(text, "utf-16", loc.character or 0), children = {} }
end

local function operation(directory, item, number)
  local label = item.symbol or item.location.path
  if number then
    label = number .. ". " .. label
  end
  local row = link(directory, item.location, label)
  row.description = item.label
  if not row.buf then return row end
  row.symbol_name = item.symbol
  local range = tostring(row.line)
  if row.end_line and row.end_line ~= row.line then range = range .. "–" .. row.end_line end
  if number then
    row.detail = "[" .. (item.environment or "Unknown") .. "] " .. item.location.path .. ":" .. range
  else
    local excerpt = vim.api.nvim_buf_get_lines(row.buf, row.line - 1, row.line, false)[1]
    row.detail = range .. "  " .. vim.trim(excerpt)
  end
  return row
end

local function call_tree(node, data, config, directory, refresh)
  local direction = data.direction == "callers" and "incoming" or "outgoing"
  local depth = math.min(config.max_depth, data.depth or 1)
  local remaining = config.max_results
  local function expand(parent, entry, level, ancestors)
    calls.expand(entry, direction, function(children, err)
      if not refresh() then return end
      parent.children = {}
      for _, child in ipairs(children or {}) do
        if remaining <= 0 then break end
        remaining = remaining - 1
        child.relation = direction
        table.insert(parent.children, child)
        local key = child.path .. ":" .. child.line .. ":" .. child.col
        if level < depth and not ancestors[key] and child.path:sub(1, #directory + 1) == directory .. "/" then
          expand(child, child.entry, level + 1, vim.tbl_extend("force", ancestors, { [key] = true }))
        end
      end
      if #parent.children == 0 then
        parent.children = { section(err or (remaining <= 0 and "Result limit reached" or "No reported " .. data.direction)) }
      end
      refresh()
    end)
  end
  node.children = { section("Loading " .. data.direction .. "…") }
  calls.prepare({ buf = node.buf, name_row = node.line - 1, name_col = node.col }, function(entry, err)
    if not refresh() then return end
    if entry then expand(node, entry, 1, {}) else node.children = { section(err or "Call hierarchy unavailable") }; refresh() end
  end)
end

local type_nodes = { struct_specifier = true, union_specifier = true, class_specifier = true,
  struct_item = true, union_item = true, type_spec = true, class_definition = true,
  class_declaration = true, interface_declaration = true, type_alias_declaration = true }
local field_nodes = { field_declaration = true, property_declaration = true, public_field_definition = true,
  property_signature = true, annotated_assignment = true }

-- clangd hover exposes target-specific size, alignment and field offsets when available.
local function compiler_layout(node, client, refresh)
  local detail = section("Compiler layout unavailable")
  table.insert(node.children, detail)
  if not client then return end
  local line = vim.api.nvim_buf_get_lines(node.buf, node.line - 1, node.line, false)[1] or ""
  client:request("textDocument/hover", {
    textDocument = vim.lsp.util.make_text_document_params(node.buf),
    position = { line = node.line - 1, character = vim.str_utfindex(line, client.offset_encoding, node.col) },
  }, function(err, result)
    if err or not result or not result.contents or not refresh() then return end
    local facts = {}
    for _, text in ipairs(vim.lsp.util.convert_input_to_markdown_lines(result.contents)) do
      local plain = vim.trim(text:gsub("[*`]", ""))
      if plain:lower():match("^size:") or plain:lower():match("^offset:")
          or plain:lower():match("^alignment:") or plain:lower():match("^padding:") then
        facts[#facts + 1] = plain
      end
    end
    if #facts > 0 then detail.name = "clangd · " .. table.concat(facts, " · "); refresh() end
  end, node.buf)
end

local function type_layout(node, data, config, refresh)
  local ok, decl = pcall(function()
    local parser = vim.treesitter.get_parser(node.buf)
    parser:parse()
    return vim.treesitter.get_node({ bufnr = node.buf, pos = { node.line - 1, node.col }, ignore_injections = true })
  end)
  while ok and decl and not type_nodes[decl:type()] do decl = decl:parent() end
  local fields = {}
  local function visit(parent)
    for child in parent:iter_children() do
      if #fields >= config.max_results then return end
      local kind = child:type()
      if field_nodes[kind] or (kind == "assignment" and child:field("type")[1]) then
        local name = child:field("name")[1] or child:field("declarator")[1] or child:field("left")[1] or child
        local row, col = name:start()
        local text = vim.treesitter.get_node_text(child, node.buf):gsub("%s+", " ")
        fields[#fields + 1] = { kind = "location", name = text, type_label = "field", path = node.path,
          buf = node.buf, line = row + 1, col = col, children = {} }
      elseif not type_nodes[kind] and not kind:find("method") and not kind:find("function") then
        visit(child)
      end
    end
  end
  if ok and decl then visit(decl) end
  node.children = fields
  if #fields == 0 then table.insert(fields, section("No source fields resolved")) end
  if data.mode == "bytes" then
    local client = vim.lsp.get_clients({ bufnr = node.buf, name = "clangd", method = "textDocument/hover" })[1]
    for _, field in ipairs(fields) do
      if client and field.buf then compiler_layout(field, client, refresh) end
    end
    compiler_layout(node, client, refresh)
  end
end

function M.build(view, directory, config, refresh)
  local data, kind = view.data, view.kind
  local root = section(data.title)
  if kind == "locations" then
    local groups = {}
    for _, item in ipairs(data.locations) do
      local path = item.location.path
      if not groups[path] then
        groups[path] = section(path)
        groups[path].file_group = true
        table.insert(root.children, groups[path])
      end
      table.insert(groups[path].children, operation(directory, item))
    end
  elseif kind == "walkthrough" then
    for i, step in ipairs(data.steps) do
      table.insert(root.children, operation(directory, step, i))
    end
  elseif kind == "diagram" then
    local nodes, rows = {}, {}
    for _, item in ipairs(data.nodes) do
      nodes[item.id] = item
      rows[item.id] = link(directory, item.location, item.label)
      table.insert(root.children, rows[item.id])
    end
    for _, edge in ipairs(data.edges) do
      local target = nodes[edge.to]
      table.insert(rows[edge.from].children, link(directory, target.location, "─ " .. edge.label .. " → " .. target.label))
    end
  else
    local loc = data.location
    local node = link(directory, loc, loc.path .. ":" .. loc.line)
    root.children = { node }
    if node.buf then
      if kind == "call_tree" then call_tree(node, data, config, directory, refresh)
      elseif kind == "type_layout" then type_layout(node, data, config, refresh) end
    end
  end
  return root
end

return M
