local M = {}
local symbols = require("glance.symbols")

local function source_line(path, line)
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ""
  end
  if vim.fn.filereadable(path) ~= 1 then return "" end
  local file = io.open(path, "r")
  if not file then return "" end
  local text = ""
  for _ = 1, line do text = file:read("*l") or "" end
  file:close()
  return text
end

local function client_for(buf)
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    if client:supports_method("textDocument/prepareCallHierarchy", buf) then return client end
  end
end

local function request(client, method, params, buf, cb)
  client:request(method, params, function(err, result)
    vim.schedule(function()
      if err then cb(nil, err.message or tostring(err))
      else cb(result or {}) end
    end)
  end, buf)
end

function M.definition_at(buf, row, col, cb)
  local client
  for _, candidate in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    if candidate:supports_method("textDocument/definition", buf) then
      client = candidate
      break
    end
  end
  if not client then return cb(nil, "No LSP server with definition support") end
  local text = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  request(client, "textDocument/definition", {
    textDocument = vim.lsp.util.make_text_document_params(buf),
    position = { line = row, character = vim.str_utfindex(text, client.offset_encoding or "utf-16", col) },
  }, buf, function(result, err)
    if err then return cb(nil, err) end
    if result.uri or result.targetUri then result = { result } end
    for _, location in ipairs(result) do
      local uri = location.targetUri or location.uri
      local range = location.targetSelectionRange or location.targetRange or location.range
      if uri and range and uri:match("^file://") then
        local symbol = require("glance.symbols").at_location(vim.uri_to_fname(uri),
          range.start.line + 1, range.start.character, client.offset_encoding, client)
        if symbol then return cb(symbol) end
      end
    end
    cb(nil, "No definition found at cursor")
  end)
end

function M.references(symbol, cb)
  local client
  for _, candidate in ipairs(vim.lsp.get_clients({ bufnr = symbol.buf })) do
    if candidate:supports_method("textDocument/references", symbol.buf) then
      client = candidate
      break
    end
  end
  if not client then return cb(nil, "No LSP server with references support") end
  local text = vim.api.nvim_buf_get_lines(symbol.buf, symbol.name_row, symbol.name_row + 1, false)[1] or ""
  request(client, "textDocument/references", {
    textDocument = vim.lsp.util.make_text_document_params(symbol.buf),
    position = { line = symbol.name_row,
      character = vim.str_utfindex(text, client.offset_encoding or "utf-16", symbol.name_col) },
    context = { includeDeclaration = false },
  }, symbol.buf, function(locations, err)
    if err then return cb(nil, err) end
    local nodes = {}
    local definition_path = vim.api.nvim_buf_get_name(symbol.buf)
    local seen = {}
    local name_line = vim.api.nvim_buf_get_lines(
      symbol.buf, symbol.name_row, symbol.name_row + 1, false)[1] or ""
    local definition_col = vim.str_utfindex(
      name_line, client.offset_encoding or "utf-16", symbol.name_col)
    for _, location in ipairs(locations) do
      if location.uri and location.uri:match("^file://") and location.range then
        local path = vim.uri_to_fname(location.uri)
        local line = location.range.start.line + 1
        local col = location.range.start.character
        local key = path .. ":" .. line .. ":" .. col
        if not seen[key] and not (path == definition_path
            and line == symbol.name_row + 1 and col == definition_col) then
          seen[key] = true
          table.insert(nodes, { kind = "reference", name = symbol.name,
            path = definition_path, line = symbol.name_row + 1, col = symbol.name_col,
            site_path = path, site_line = line, site_col = col,
            encoding = client.offset_encoding or "utf-16",
            context = vim.trim(source_line(path, line)):sub(1, 100), children = {} })
        end
      end
    end
    cb(nodes)
  end)
end

function M.prepare(symbol, cb)
  local client = client_for(symbol.buf)
  if not client then return cb(nil, "No LSP server with call hierarchy support") end
  local params = vim.lsp.util.make_text_document_params(symbol.buf)
  local line = vim.api.nvim_buf_get_lines(symbol.buf, symbol.name_row, symbol.name_row + 1, false)[1] or ""
  local encoding = client.offset_encoding or "utf-16"
  local character = vim.str_utfindex(line, encoding, symbol.name_col)
  request(client, "textDocument/prepareCallHierarchy", {
    textDocument = params, position = { line = symbol.name_row, character = character },
  }, symbol.buf, function(items, err)
    if err then return cb(nil, err) end
    if not items[1] then return cb(nil, "No call hierarchy for this function") end
    cb({ client = client, item = items[1], buf = symbol.buf })
  end)
end

function M.expand(entry, direction, cb)
  local method = direction == "incoming" and "callHierarchy/incomingCalls" or "callHierarchy/outgoingCalls"
  request(entry.client, method, { item = entry.item }, entry.buf, function(result, err)
    if err then return cb(nil, err) end
    local nodes = {}
    for _, call in ipairs(result) do
      local item = direction == "incoming" and call.from or call.to
      local site = item and (call.fromRanges and call.fromRanges[1] or item.range or item.selectionRange)
      local site_uri = direction == "incoming" and item and item.uri or entry.item.uri
      local definition = item and (item.selectionRange or item.range)
      if item and item.uri and site_uri and site and definition then
        local path = vim.uri_to_fname(item.uri)
        local site_path = vim.uri_to_fname(site_uri)
        local site_line = site.start.line + 1
        table.insert(nodes, { kind = "call", name = item.name,
          type_label = symbols.lsp_kind(item.kind) or "call", path = path,
          line = definition.start.line + 1, col = definition.start.character,
          site_path = site_path, site_line = site_line, site_col = site.start.character,
          context = vim.trim(source_line(site_path, site_line)):sub(1, 100),
        entry = { client = entry.client, item = item, buf = entry.buf }, direction = direction,
        children = nil, expanded = false })
      end
    end
    cb(nodes)
  end)
end

return M
