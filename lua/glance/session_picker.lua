local M = {}
local ns = vim.api.nvim_create_namespace("glance_session_picker")

local function fit(text, width)
  if vim.fn.strdisplaywidth(text) <= width then return text end
  return vim.fn.strcharpart(text, 0, math.max(0, width - 2)) .. "…"
end

function M.open(opts)
  local width = math.max(24, math.min(68, vim.o.columns - 4))
  local height = math.max(3, math.min(#opts.records + 2, vim.o.lines - 4))
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor", row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2), width = width, height = height,
    border = "rounded", title = " Glance sessions ", title_pos = "center",
    style = "minimal",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  local picker = { win = win, buf = buf, records = opts.records }
  local closed = false
  local function on_close()
    if closed then return end
    closed = true
    opts.on_close()
  end
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win), once = true, callback = on_close,
  })
  local function selected()
    local row = vim.api.nvim_win_get_cursor(win)[1]
    return row == 2 and "new" or picker.records[row - 2], row
  end
  function picker.close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    on_close()
  end
  function picker.render()
    if not vim.api.nvim_win_is_valid(win) then return end
    local cursor = vim.api.nvim_win_get_cursor(win)[1]
    local lines = { " a/↵ attach   d delete   n new   A attach ID   q close", "  + New session" }
    for _, record in ipairs(picker.records) do
      lines[#lines + 1] = fit("  " .. os.date("%Y-%m-%d",
        math.floor((record.updated or 0) / ((record.updated or 0) > 100000000000 and 1000 or 1)))
        .. "  " .. (record.title or "Glance") .. "  (" .. record.id:sub(-8) .. ")", width - 1)
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.api.nvim_win_set_cursor(win, { math.min(math.max(cursor, 2), #lines), 0 })
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for index, record in ipairs(picker.records) do
      if record.id == opts.current_id() then
        vim.api.nvim_buf_set_extmark(buf, ns, index + 1, 0, {
          line_hl_group = "GlanceSelected",
          virt_text = { { "●", "GlanceSelected" } }, virt_text_pos = "overlay",
        })
      end
    end
  end
  vim.keymap.set("n", "q", picker.close, { buffer = buf })
  vim.keymap.set("n", "<Esc>", picker.close, { buffer = buf })
  local function attach()
    local choice = selected()
    if not choice then return end
    picker.close()
    if choice == "new" then opts.on_new() else opts.on_attach(choice) end
  end
  vim.keymap.set("n", "a", attach, { buffer = buf })
  vim.keymap.set("n", "<CR>", attach, { buffer = buf })
  vim.keymap.set("n", "n", function() picker.close(); opts.on_new() end, { buffer = buf })
  vim.keymap.set("n", "A", function()
    picker.close()
    vim.ui.input({ prompt = "OpenCode session ID: " }, function(id)
      if id and vim.trim(id) ~= "" then opts.on_import(vim.trim(id)) end
    end)
  end, { buffer = buf })
  vim.keymap.set("n", "d", function()
    local choice = selected()
    if not choice or choice == "new" then return end
    vim.ui.input({ prompt = "Type DELETE to permanently delete " .. (choice.title or choice.id)
      .. " from OpenCode: " }, function(confirmation)
      if confirmation ~= "DELETE" or not vim.api.nvim_win_is_valid(win) then return end
      opts.on_delete(choice, function(ok)
        if not ok or not vim.api.nvim_win_is_valid(win) then return end
        picker.render()
      end)
    end)
  end, { buffer = buf })
  picker.render()
  local row = 2
  for index, record in ipairs(picker.records) do
    if record.id == opts.current_id() then row = index + 2; break end
  end
  vim.api.nvim_win_set_cursor(win, { row, 0 })
  return picker
end

return M
