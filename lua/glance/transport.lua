local M = {}
local job, next_id, pending, partial = nil, 0, {}, ""

local function fail_all(reason)
  local callbacks = pending
  pending, job, partial = {}, nil, ""
  vim.schedule(function()
    for _, request in pairs(callbacks) do request.callback(nil, reason) end
  end)
end

local function line_received(line)
  if line == "" then return end
  local ok, response = pcall(vim.json.decode, line)
  if not ok or type(response) ~= "table" then return end
  local request = pending[response.id]
  if not request then return end
  if response.progress then
    if request.progress then vim.schedule(function()
      if pending[response.id] == request then request.progress(response.progress) end
    end) end
    return
  end
  pending[response.id] = nil
  vim.schedule(function() request.callback(response.output, response.error) end)
end

local function start()
  if job then return true end
  if vim.fn.executable("node") ~= 1 then return nil, "Node.js is required for Glance AI" end
  local bridge = vim.api.nvim_get_runtime_file("opencode-plugin/bridge.js", false)[1]
  if not bridge then return nil, "Glance OpenCode bridge is missing from runtimepath" end
  partial = ""
  local id = vim.fn.jobstart({ "node", bridge }, {
    on_stdout = function(_, data)
      if not data then return end
      for index, part in ipairs(data) do
        if index == 1 then partial = partial .. part else
          line_received(partial)
          partial = part
        end
      end
    end,
    on_stderr = function(_, data)
      local text = vim.trim(table.concat(data or {}, "\n"))
      if text ~= "" then vim.schedule(function()
        vim.notify("Glance bridge: " .. text:sub(1, 300), vim.log.levels.WARN)
      end) end
    end,
    on_exit = function() fail_all("OpenCode bridge exited") end,
  })
  if id <= 0 then return nil, "Could not start Glance OpenCode bridge" end
  job = id
  return true
end

function M.request(directory, method, input, callback, progress)
  local ok, err = start()
  if not ok then return callback(nil, err) end
  next_id = next_id + 1
  local id = next_id
  pending[id] = { callback = callback, progress = progress }
  local sent = vim.fn.chansend(job, vim.json.encode({
    id = id, directory = directory, method = method,
    input = input and next(input) and input or vim.empty_dict(),
  }) .. "\n")
  if sent == 0 then
    pending[id] = nil
    return callback(nil, "Could not send Glance request")
  end
  vim.defer_fn(function()
    local waiting = pending[id]
    if not waiting then return end
    pending[id] = nil
    vim.fn.chansend(job, vim.json.encode({ method = "cancel", input = { id = id } }) .. "\n")
    waiting.callback(nil, "OpenCode request timed out")
  end, 180000)
end

return M
