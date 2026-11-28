-- A separate Markdown buffer keeps the conversation readable by Markdown renderers.
local M = {}
local ns = vim.api.nvim_create_namespace("glance_chat")

-- Even with laststatus=0, stacked splits paint the row between windows
-- using StatusLine or StatusLineNC. Blend that row into the owning pane.
local function blend_split_divider(win)
  vim.wo[win].statusline = " "
  vim.api.nvim_win_call(win, function()
    local highlights = vim.opt_local.winhighlight:get()
    highlights.StatusLine = highlights.Normal or "Normal"
    highlights.StatusLineNC = highlights.NormalNC or highlights.Normal or "NormalNC"
    vim.opt_local.winhighlight = highlights
  end)
end

-- Draw pane borders in window chrome, outside the selectable/copyable text.
local function pane_border(win, label)
  local text = "╭─ " .. label:gsub("%s+", " ") .. " "
  local fill = math.max(1, vim.api.nvim_win_get_width(win) - vim.fn.strdisplaywidth(text) - 1)
  local bar = "%#GlancePaneBorder#" .. text:gsub("%%", "%%%%") .. "%<" .. string.rep("─", fill) .. "╮"
  if vim.wo[win].winbar ~= bar then vim.wo[win].winbar = bar end
end

local function has_input(chat)
  return chat.prompt_win and vim.api.nvim_win_is_valid(chat.prompt_win)
end

local function leave_input(chat)
  if chat.floating and has_input(chat) then
    vim.api.nvim_win_close(chat.prompt_win, true)
    chat.prompt_win, chat.floating = nil, false
  end
  vim.cmd.stopinsert()
  vim.api.nvim_set_current_win(chat.win)
end

local function setup_input(chat)
  local buf = vim.api.nvim_create_buf(false, true)
  chat.input = buf
  vim.bo[buf].bufhidden = "hide" -- retain drafts across layout changes
  vim.bo[buf].filetype = "glance_input"
  local function submit()
    local question = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    if vim.trim(question) == "" then return end
    leave_input(chat)
    if chat.on_prompt and chat.on_prompt(question, chat.scope) then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
      M.select_scope(chat, chat.project)
    end
  end
  vim.keymap.set({ "i", "n" }, "<CR>", submit, { buffer = buf })
  vim.keymap.set("i", "<S-CR>", "<CR>", { buffer = buf })
  vim.keymap.set("i", "<C-j>", "<CR>", { buffer = buf })
  vim.keymap.set({ "i", "n" }, "<C-s>", submit, { buffer = buf })
  vim.keymap.set("n", "<Tab>", function() leave_input(chat) end, { buffer = buf })
  vim.keymap.set("n", "<Esc>", function() leave_input(chat) end, { buffer = buf })
  local scheduled = false
  vim.api.nvim_buf_attach(buf, false, { on_lines = function()
    if scheduled then return end
    scheduled = true
    vim.schedule(function()
      scheduled = false
      if has_input(chat) then M.resize(chat) end
    end)
  end })
end

local function style_input(chat)
  local opts = vim.wo[chat.prompt_win]
  opts.statusline = " "
  opts.number, opts.relativenumber, opts.signcolumn = false, false, "no"
  opts.winfixwidth, opts.list, opts.sidescrolloff = true, false, 0
  opts.foldcolumn, opts.showbreak = "0", ""
  opts.wrap, opts.linebreak, opts.breakindent = true, true, false
  if chat.floating then
    opts.winbar = ""
    vim.api.nvim_win_set_config(chat.prompt_win, { title = " Input · " .. chat.scope.label .. " " })
  else
    pane_border(chat.prompt_win, "Input · " .. chat.scope.label .. " · Enter send")
  end
end

function M.select_scope(chat, scope)
  if chat.scope.key ~= scope.key then
    chat.drafts[chat.scope.key] = vim.api.nvim_buf_get_lines(chat.input, 0, -1, false)
    vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, chat.drafts[scope.key] or { "" })
  end
  chat.scope = scope
  if has_input(chat) then style_input(chat) end
end

function M.reset_input(chat)
  chat.drafts, chat.scope = {}, chat.project
  vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, { "" })
  if has_input(chat) then style_input(chat) end
end

function M.resize(chat)
  if not chat or not vim.api.nvim_win_is_valid(chat.win) then return end
  pane_border(chat.tree_win, "View")
  pane_border(chat.win, chat.activity or "AI Chat")
  local height = vim.api.nvim_win_get_height(chat.win)
  if has_input(chat) and not chat.floating and height < 5 and vim.api.nvim_get_current_win() ~= chat.prompt_win then
    vim.api.nvim_win_close(chat.prompt_win, true)
    chat.prompt_win = nil
    return
  elseif not has_input(chat) and height >= 11 then
    chat.floating = false
    chat.prompt_win = vim.api.nvim_open_win(chat.input, false, {
      win = chat.win, split = "below", height = 1,
    })
    blend_split_divider(chat.prompt_win)
    style_input(chat)
  end
  if not has_input(chat) then return end
  local win = chat.prompt_win
  local current = vim.api.nvim_win_get_height(win)
  if chat.floating then
    local width = math.max(1, vim.api.nvim_win_get_width(chat.win) - 2)
    if vim.api.nvim_win_get_width(win) ~= width then vim.api.nvim_win_set_config(win, { width = width }) end
  else
    pane_border(win, "Input · " .. chat.scope.label .. " · Enter send")
  end
  local rows = vim.api.nvim_win_text_height(win, {}).all
  local header = vim.fn.getwininfo(win)[1].winbar
  local limit = chat.floating and height or height + current - 5
  local wanted = math.max(1, math.min(limit, rows + header))
  if wanted ~= current then vim.api.nvim_win_set_height(win, wanted) end
end

function M.open(tree_win, project_label)
  blend_split_divider(tree_win)
  local split
  local nui_ok, Split = pcall(require, "nui.split")
  local win
  if nui_ok then
    split = Split({
      relative = { type = "win", winid = tree_win }, position = "bottom",
      size = { height = math.max(5, math.floor(vim.api.nvim_win_get_height(tree_win) * 0.4)) },
      enter = false,
    })
    split:mount()
    win = split.winid
  else
    win = vim.api.nvim_win_call(tree_win, function()
      vim.cmd("belowright " .. math.max(5, math.floor(vim.api.nvim_win_get_height(tree_win) * 0.4))
        .. "split")
      return vim.api.nvim_get_current_win()
    end)
  end
  local buf = split and split.bufnr or vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)
  blend_split_divider(win)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  -- render-markdown caches buffer options on its first FileType attachment.
  -- Supply the read-only transcript's overrides before that happens.
  local available, markdown = pcall(require, "render-markdown")
  if available and markdown.render then
    vim.api.nvim_buf_call(buf, function() vim.cmd("noautocmd setlocal filetype=markdown") end)
    markdown.render({ buf = buf, win = {}, config = {
      anti_conceal = { enabled = false },
      win_options = { concealcursor = { rendered = "nvic" } },
    } })
  end
  vim.bo[buf].filetype = "markdown"
  vim.wo[win].concealcursor = "nvic"
  vim.bo[buf].modifiable = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].breakindent = false
  vim.wo[win].list = false
  vim.wo[win].sidescrolloff = 0
  vim.wo[win].winbar = ""
  local project = { label = project_label or "Ask project", key = "project" }
  local chat = { win = win, tree_win = tree_win, buf = buf, split = split, lines = { "" }, drafts = {}, scope = project, project = project }
  setup_input(chat)
  M.resize(chat)
  vim.keymap.set("n", "q", function() require("glance").close() end, { buffer = buf })
  vim.keymap.set("n", "<Esc>", function() require("glance").close() end, { buffer = buf })
  vim.keymap.set("n", "<Tab>", function()
    if vim.api.nvim_win_is_valid(tree_win) then vim.api.nvim_set_current_win(tree_win) end
  end, { buffer = buf })
  vim.keymap.set("n", "i", function() M.prompt(chat) end, { buffer = buf })
  vim.keymap.set("n", "a", function() M.prompt(chat) end, { buffer = buf })
  return chat
end

function M.prompt(chat, scope)
  if not chat or not vim.api.nvim_win_is_valid(chat.win) then return end
  M.select_scope(chat, scope or chat.project)
  if not has_input(chat) then
    chat.floating = true
    local width = math.max(1, vim.api.nvim_win_get_width(chat.win) - 2)
    chat.prompt_win = vim.api.nvim_open_win(chat.input, false, {
      relative = "win", win = chat.win, row = 0, col = 0, width = width,
      height = math.min(2, vim.api.nvim_win_get_height(chat.win)), border = "rounded",
      title = chat.scope.label,
    })
  end
  vim.api.nvim_set_current_win(chat.prompt_win)
  -- Apply the input layout after WinEnter, which can restore other window options.
  style_input(chat)
  M.resize(chat)
  vim.cmd.startinsert()
end

function M.close(chat)
  if not chat then return end
  if chat.prompt_win and vim.api.nvim_win_is_valid(chat.prompt_win) then
    vim.api.nvim_win_close(chat.prompt_win, true)
  end
  if vim.api.nvim_buf_is_valid(chat.input) then vim.api.nvim_buf_delete(chat.input, { force = true }) end
  if chat.split then chat.split:unmount()
  elseif vim.api.nvim_win_is_valid(chat.win) then vim.api.nvim_win_close(chat.win, true) end
end

function M.render(chat, turns, show_reasoning, frame, title)
  if not chat or not vim.api.nvim_win_is_valid(chat.win)
      or not vim.api.nvim_buf_is_valid(chat.buf) then return end
  local lines, groups = { title or "New session", "" }, { "Title" }
  local activity
  local function label(text, group)
    for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
      lines[#lines + 1] = line
      groups[#lines] = group
    end
  end
  if chat.status then
    label(chat.status, "Comment")
    lines[#lines + 1] = ""
  end
  for _, turn in ipairs(turns) do
    if turn.question then
      label("You", "Identifier")
      if turn.scope then label(turn.scope, "Comment") end
      for _, line in ipairs(vim.split(turn.question, "\n", { plain = true })) do
        lines[#lines + 1] = "> " .. line
      end
      lines[#lines + 1] = ""
    end
    if turn.pending or turn.answer or turn.error then
      label("Assistant", "Title")
      lines[#lines + 1] = ""
    end
    if show_reasoning and turn.reasoning and turn.reasoning ~= "" then
      lines[#lines + 1] = "**Model-provided reasoning**"
      vim.list_extend(lines, vim.split(turn.reasoning, "\n", { plain = true }))
      lines[#lines + 1] = ""
    end
    if turn.answer and turn.answer ~= "" then
      vim.list_extend(lines, vim.split(turn.answer, "\n", { plain = true }))
    end
    if turn.pending then
      local status = turn.status or "Generating…"
      for i = #(turn.steps or {}), 1, -1 do
        local step = turn.steps[i]
        if step.kind == "tool" and step.text ~= "" then
          status = status .. " · " .. step.text:match("^[^\n]*")
          break
        end
      end
      -- Keep activity out of the Markdown body, even inside an unfinished fence.
      activity = (frame or "◐") .. " " .. status
    end
    if turn.error then label("Answer unavailable: " .. turn.error, "DiagnosticError") end
    lines[#lines + 1] = ""
  end
  chat.activity = activity and ("AI Chat · " .. activity) or nil
  if #turns == 0 and not chat.status then
    lines[3] = "No conversation yet. Press `i` to ask this session."
  end
  -- Include styling in the diff: identical text can be either a role or model output.
  local old = chat.lines or {}
  local start = 1
  local previous = chat.groups or {}
  while start <= #old and start <= #lines and old[start] == lines[start]
      and previous[start] == groups[start] do start = start + 1 end
  local old_end, new_end = #old, #lines
  while old_end >= start and new_end >= start and old[old_end] == lines[new_end]
      and previous[old_end] == groups[new_end] do
    old_end, new_end = old_end - 1, new_end - 1
  end
  if start <= old_end or start <= new_end then
    local view = vim.api.nvim_win_call(chat.win, vim.fn.winsaveview)
    local follow = vim.api.nvim_win_call(chat.win, function() return vim.fn.line("w$") >= #old end)
    vim.api.nvim_buf_clear_namespace(chat.buf, ns, start - 1, old_end)
    vim.bo[chat.buf].modifiable = true
    vim.api.nvim_buf_set_lines(chat.buf, start - 1, old_end, false,
      vim.list_slice(lines, start, new_end))
    vim.bo[chat.buf].modifiable = false
    for row = start, new_end do
      if groups[row] then
        vim.api.nvim_buf_add_highlight(chat.buf, ns, groups[row], row - 1, 0, -1)
      end
    end
    vim.api.nvim_win_call(chat.win, function()
      if follow then vim.api.nvim_win_set_cursor(chat.win, { #lines, 0 })
      else vim.fn.winrestview(view) end
    end)
  end
  pane_border(chat.win, chat.activity or "AI Chat")
  chat.lines, chat.groups = lines, groups
end

return M
