local transport = require("glance.transport")
local symbols = require("glance.symbols")

local M = {}

function M.conversation(directory, model)
  return { directory = vim.uv.fs_realpath(directory) or directory, model = model, busy = false }
end

function M.list(directory, cb)
  transport.request(directory, "sessionsList", {}, function(output, err)
    if not output then return cb(nil, err) end
    cb(output.sessions or {})
  end)
end

function M.attach(conversation, id, cb)
  transport.request(conversation.directory, "sessionsAttach", { sessionID = id }, function(output, err)
    if not output then return cb(false, err) end
    conversation.id = output.sessionID
    cb(true)
  end)
end

function M.history(conversation, cb)
  if not conversation.id then return cb(nil, "No Glance session selected") end
  transport.request(conversation.directory, "sessionsHistory",
    { sessionID = conversation.id }, function(output, err)
      cb(output and output.messages, err)
    end)
end

local function target(symbol, directory)
  if not symbol or not symbol.buf then return nil, "No symbol is selected" end
  local path = vim.api.nvim_buf_get_name(symbol.buf)
  if path == "" then return nil, "Save the selected buffer before asking Glance" end
  local root = vim.uv.fs_realpath(directory) or directory
  local real = vim.uv.fs_realpath(path)
  if not real or real:sub(1, #root + 1) ~= root .. "/" then
    return nil, "Selected file is outside the Glance repository"
  end
  local data = {
    path = real:sub(#root + 2),
    startLine = (symbol.name_row or symbol.row) + 1,
    startCharacter = vim.str_utfindex(
      vim.api.nvim_buf_get_lines(symbol.buf, symbol.name_row or symbol.row,
        (symbol.name_row or symbol.row) + 1, false)[1] or "",
      "utf-16", symbol.name_col or symbol.col),
    name = symbol.name,
  }
  -- The server's file attachment sees disk contents, not an unsaved Neovim buffer.
  if vim.bo[symbol.buf].modified then data.snapshot = symbols.source(symbol, 12000) end
  return data
end

local function request(conversation, method, fields, cb)
  if conversation.busy then return cb(nil, "A Glance AI request is already running") end
  conversation.busy = true
  local function finish(output, err)
    conversation.busy = false
    cb(output, err)
  end
  local function send()
    fields.sessionID = conversation.id
    transport.request(conversation.directory, method, fields, finish)
  end
  if conversation.id then return send() end
  transport.request(conversation.directory, "sessionsCreate", { model = conversation.model },
    function(output, err)
      if not output then return finish(nil, err) end
      conversation.id = output.sessionID
      if conversation.on_created then conversation.on_created(conversation.id) end
      send()
    end)
end

function M.summarize(symbol, cb, _, conversation)
  local selected, err = target(symbol, conversation.directory)
  if not selected then return cb(nil, err) end
  request(conversation, "summarize", { target = selected }, function(output, problem)
    cb(output and output.text, problem)
  end)
end

function M.ask(symbol, question, _, cb, _, conversation)
  local selected, err = target(symbol, conversation.directory)
  if not selected then return cb(nil, err) end
  request(conversation, "ask", { target = selected, question = question }, function(output, problem)
    cb(output and output.text, problem)
  end)
end

function M.trace(symbol, question, conversation, cb)
  local selected, err = target(symbol, conversation.directory)
  if not selected then return cb(nil, err) end
  if require("glance.trace").is_test(selected.path) then
    return cb(nil, "Function traces exclude test files")
  end
  request(conversation, "trace", { target = selected, question = question }, function(output, problem)
    cb(output and vim.json.encode(output), problem)
  end)
end

function M.ask_repo(conversation, question, cb)
  request(conversation, "askProject", { question = question }, function(output, problem)
    cb(output and vim.json.encode(output), problem)
  end)
end

return M
