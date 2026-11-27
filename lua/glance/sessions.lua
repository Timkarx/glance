local M = {}

function M.path()
  return vim.fn.stdpath("data") .. "/glance/sessions.json"
end

local function canonical(directory)
  return vim.uv.fs_realpath(directory) or directory
end

local function load()
  local file, open_err = io.open(M.path(), "r")
  if not file then
    if vim.uv.fs_stat(M.path()) then return nil, open_err end
    return { version = 1, entries = {} }
  end
  local text = file:read("*a")
  file:close()
  local ok, data = pcall(vim.json.decode, text)
  if not ok or type(data) ~= "table" or data.version ~= 1 or type(data.entries) ~= "table" then
    return nil, "Glance session index is invalid; refusing to overwrite it"
  end
  for _, entry in ipairs(data.entries) do
    if type(entry) ~= "table" or type(entry.directory) ~= "string"
        or type(entry.id) ~= "string" or type(entry.updated) ~= "number" then
      return nil, "Glance session index is invalid; refusing to overwrite it"
    end
  end
  return data
end

local function save(data)
  local path = M.path()
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local temporary = path .. "." .. vim.fn.getpid() .. "." .. vim.uv.hrtime() .. ".tmp"
  local fd, err = vim.uv.fs_open(temporary, "w", 384) -- 0600
  if not fd then return nil, err end
  local encoded = vim.json.encode(data)
  local written, write_err = vim.uv.fs_write(fd, encoded, 0)
  vim.uv.fs_close(fd)
  if written ~= #encoded then
    vim.uv.fs_unlink(temporary)
    return nil, write_err
  end
  local renamed, rename_err = vim.uv.fs_rename(temporary, path)
  if not renamed then
    vim.uv.fs_unlink(temporary)
    return nil, rename_err
  end
  return true
end

function M.list(directory)
  local data, err = load()
  if not data then return nil, err end
  local result = {}
  for _, entry in ipairs(data.entries) do
    if type(entry) == "table" and entry.directory == canonical(directory)
        and type(entry.id) == "string" and entry.id:match("^ses_[%w_]+$") then
      result[#result + 1] = entry
    end
  end
  table.sort(result, function(a, b) return (a.updated or 0) > (b.updated or 0) end)
  return result
end

function M.remember(directory, id, title)
  if type(id) ~= "string" or not id:match("^ses_[%w_]+$") then return nil, "Invalid session ID" end
  local data, err = load()
  if not data then return nil, err end
  local root = canonical(directory)
  for _, entry in ipairs(data.entries) do
    if entry.directory == root and entry.id == id then
      entry.updated = os.time()
      return save(data)
    end
  end
  data.entries[#data.entries + 1] = {
    directory = root, id = id, title = title or "Glance · read-only exploration",
    updated = os.time(),
  }
  return save(data)
end

function M.forget(directory, id)
  local data, err = load()
  if not data then return nil, err end
  local root = canonical(directory)
  data.entries = vim.tbl_filter(function(entry)
    return entry.directory ~= root or entry.id ~= id
  end, data.entries)
  return save(data)
end

return M
