local M = {}

-- Only canonical, existing files inside the project can become navigation targets.
function M.parse(text, directory)
  if type(text) ~= "string" then return nil, "OpenCode returned no answer" end
  local payload = vim.trim(text):match("^```json%s*(.-)%s*```$")
    or vim.trim(text):match("^```%s*(.-)%s*```$") or text
  local ok, data = pcall(vim.json.decode, payload)
  if not ok or type(data) ~= "table" or type(data.answer) ~= "string" then
    return vim.trim(text), {}
  end
  local root = vim.uv.fs_realpath(directory)
  if not root then return nil, "Project directory is unavailable" end
  local files, seen = {}, {}
  for index, item in ipairs(type(data.files) == "table" and data.files or {}) do
    if index > 20 then break end
    if type(item) == "table" and type(item.path) == "string"
        and item.path ~= "" and item.path:sub(1, 1) ~= "/"
        and type(item.line) == "number" and item.line % 1 == 0
        and item.line >= 1 and item.line <= 1000000 then
      local path = vim.uv.fs_realpath(root .. "/" .. item.path)
      if path and path:sub(1, #root + 1) == root .. "/"
          and vim.fn.filereadable(path) == 1 then
        local buf = vim.fn.bufadd(path)
        vim.fn.bufload(buf)
        local count = vim.api.nvim_buf_line_count(buf)
        local key = path .. ":" .. item.line
        if item.line <= count and not seen[key] then
          seen[key] = true
          files[#files + 1] = {
            kind = "file", name = path:sub(#root + 2) .. ":" .. item.line,
            path = path, line = item.line, col = 0,
          }
        end
      end
    end
  end
  return vim.trim(data.answer), files
end

return M
