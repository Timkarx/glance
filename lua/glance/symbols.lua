local M = {}

local kinds = {
  function_definition = true, function_declaration = true, function_expression = true,
  arrow_function = true, method_definition = true, method_declaration = true,
  constructor_declaration = true, local_function = true, function_statement = true,
  function_item = true, impl_item = true, function_def = true,
  class_definition = true, class_declaration = true, class_specifier = true,
  struct_item = true, struct_specifier = true, interface_declaration = true,
  enum_declaration = true, enum_item = true, type_declaration = true,
  variable_declarator = true, variable_declaration = true, lexical_declaration = true,
  const_item = true, let_declaration = true, assignment_statement = true,
  field_declaration = true, property_definition = true,
}

local identifiers = {
  identifier = true, property_identifier = true, field_identifier = true,
  type_identifier = true, variable_name = true, name = true,
}

-- Local bindings are useful when selected directly, but expanding every binding
-- inside a function turns the symbol tree into a duplicate reference listing.
local structural = {
  function_definition = true, function_declaration = true, function_expression = true,
  arrow_function = true, method_definition = true, method_declaration = true,
  constructor_declaration = true, local_function = true, function_statement = true,
  function_item = true, impl_item = true, function_def = true,
  class_definition = true, class_declaration = true, class_specifier = true,
  struct_item = true, struct_specifier = true, interface_declaration = true,
  enum_declaration = true, enum_item = true, type_declaration = true,
}

local syntax_kinds = {
  function_definition = "function", function_declaration = "function",
  function_expression = "function", arrow_function = "function",
  local_function = "function", function_statement = "function",
  function_item = "function", function_def = "function",
  method_definition = "method", method_declaration = "method",
  constructor_declaration = "constructor",
  class_definition = "class", class_declaration = "class",
  class_specifier = "class", struct_item = "struct", struct_specifier = "struct",
  interface_declaration = "interface", enum_declaration = "enum",
  enum_item = "enum member", type_declaration = "type",
  impl_item = "implementation",
  variable_declarator = "variable", variable_declaration = "variable",
  lexical_declaration = "variable", let_declaration = "variable",
  assignment_statement = "assignment", field_declaration = "field",
  property_definition = "property", const_item = "constant",
}

-- LSP SymbolKind values. A missing kind remains a neutral "call" in the UI.
local lsp_kinds = {
  [2] = "module", [3] = "namespace", [4] = "package", [5] = "class",
  [6] = "method", [7] = "property", [8] = "field", [9] = "constructor",
  [10] = "enum", [11] = "interface", [12] = "function", [13] = "variable",
  [14] = "constant", [22] = "enum member", [23] = "struct",
  [25] = "operator", [26] = "type parameter",
}

function M.lsp_kind(kind)
  return lsp_kinds[kind]
end

local keywords = {
  ["return"] = true, ["if"] = true, ["for"] = true, ["while"] = true,
  ["else"] = true, ["break"] = true, ["continue"] = true, ["local"] = true,
  ["const"] = true, ["let"] = true, ["class"] = true, ["function"] = true,
  ["async"] = true, ["await"] = true, ["try"] = true, ["catch"] = true,
  ["throw"] = true, ["import"] = true, ["export"] = true, ["match"] = true,
  ["case"] = true, ["switch"] = true, ["yield"] = true,
}

local function keyword_at(buf, row, col)
  local text = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  for start, word in text:gmatch("()([%a_]+)") do
    if start - 1 <= col and col < start - 1 + #word and keywords[word] then
      return word, start - 1
    end
  end
end

local function contains(node, row, col)
  local sr, sc, er, ec = node:range()
  return (row > sr or (row == sr and col >= sc))
    and (row < er or (row == er and col < ec))
end

local function under_cursor(buf, row, col)
  local ok, parser = pcall(vim.treesitter.get_parser, buf)
  if not ok or not parser then return nil, "No Tree-sitter parser for this buffer" end
  parser:parse()
  local tree = parser:trees()[1]
  if tree then
    local node = tree:root():descendant_for_range(row, col, row, col)
    if node then return node end
  end
  return parser:named_node_for_range({ row, col, row, col })
end

local function name_of(node, buf)
  local name = node:field("name")[1]
  if not name and (node:type() == "arrow_function" or node:type() == "function_expression") then
    local parent = node:parent()
    if parent and parent:type() == "variable_declarator" then
      name = parent:field("name")[1]
    end
  end
  if not name then
    name = node:field("declarator")[1]
    if name then name = name:field("name")[1] or name end
  end
  if name then
    local text = vim.treesitter.get_node_text(name, buf)
    if text and #text < 100 then
      local row, col = name:start()
      return text, row, col
    end
  end
  return nil
end

function M.at_cursor(buf, row, col)
  local node, err = under_cursor(buf, row, col)
  if not node then return nil, err or "No symbol at cursor" end
  local keyword, start = keyword_at(buf, row, col)
  if keyword then
    local parent = node
    while parent do
      if parent:type():find("string", 1, true) or parent:type():find("comment", 1, true) then
        keyword = nil
        break
      end
      parent = parent:parent()
    end
  end
  if keyword then
    local symbol = M.from_node(node, buf)
    symbol.name, symbol.row, symbol.col = keyword, row, start
    symbol.name_row, symbol.name_col = row, start
    symbol.end_row, symbol.end_col, symbol.keyword = row, start + #keyword, true
    symbol.type_label = "keyword"
    return symbol
  end
  if not node:named() and node:type():match("^%a") then return M.from_node(node, buf) end
  local token = node
  while node and not kinds[node:type()] do node = node:parent() end
  return M.from_node(node or token, buf)
end

function M.at_token(buf, row, col)
  local node, err = under_cursor(buf, row, col)
  if not node then return nil, err or "No symbol at cursor" end
  return M.from_node(node, buf)
end

function M.is_reference(buf, row, col)
  local node = under_cursor(buf, row, col)
  if not node or not identifiers[node:type()] then return false end
  local parent = node:parent()
  while parent do
    if kinds[parent:type()] then
      local name = parent:field("name")[1]
      if name and contains(name, row, col) then return false end
      break
    end
    parent = parent:parent()
  end
  return true
end

function M.from_node(node, buf)
  local sr, sc, er, ec = node:range()
  local lines = vim.api.nvim_buf_get_lines(buf, sr, math.min(er + 1, sr + 1), false)
  local label, name_row, name_col = name_of(node, buf)
  local type_label = syntax_kinds[node:type()] or "symbol"
  if node:type() == "assignment_statement" then
    local local_name = (lines[1] or ""):match("^%s*local%s+([%a_][%w_]*)%s*=")
    if local_name then
      label, name_row = local_name, sr
      name_col = (lines[1] or ""):find(local_name, 1, true) - 1
      type_label = "variable"
    end
  end
  label = label or (lines[1] or node:type()):gsub("^%s+", ""):sub(1, 80)
  return { kind = "symbol", name = label, type_label = type_label,
    buf = buf, row = sr, col = sc,
    name_row = name_row or sr, name_col = name_col or sc,
    end_row = er, end_col = ec, node = node, children = nil }
end

function M.children(symbol)
  if not symbol.node or symbol.keyword then return {} end
  local result = {}
  local function visit(node)
    for child in node:iter_children() do
      if structural[child:type()] then
        table.insert(result, M.from_node(child, symbol.buf))
      else
        visit(child)
      end
    end
  end
  visit(symbol.node)
  return result
end

function M.source(symbol, limit)
  if symbol.keyword then
    return (vim.api.nvim_buf_get_lines(symbol.buf, symbol.row, symbol.row + 1, false)[1] or ""):sub(1, limit or 12000)
  end
  local lines = vim.api.nvim_buf_get_lines(symbol.buf, symbol.row, symbol.end_row + 1, false)
  local text = table.concat(lines, "\n")
  return text:sub(1, limit or 12000)
end

function M.at_location(path, line, character, encoding, client)
  if vim.fn.filereadable(path) ~= 1 then return nil, "Function file is unavailable" end
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  if client and client.id then vim.lsp.buf_attach_client(buf, client.id) end
  if vim.bo[buf].filetype == "" then
    vim.bo[buf].filetype = vim.filetype.match({ filename = path }) or ""
  end
  local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ""
  local col = vim.str_byteindex(text, encoding or "utf-16", character)
  return M.at_cursor(buf, line - 1, col)
end

return M
