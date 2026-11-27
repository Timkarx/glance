local symbols = require("glance.symbols")
local calls = require("glance.calls")
local ai = require("glance.ai")
local trace = require("glance.trace")
local markdown = require("glance.markdown")
local repo = require("glance.repo")
local sessions = require("glance.sessions")

local M = {}
local state
local opening = 0
local ns = vim.api.nvim_create_namespace("glance")
local jump_ns = vim.api.nvim_create_namespace("glance_jump")
local selection_ns = vim.api.nvim_create_namespace("glance_selection")
local highlighted
local prompt_win
local config = { width = 52, max_depth = 3, max_results = 30 }

local function notify(message)
  vim.notify("Glance: " .. message, vim.log.levels.WARN)
end

local function valid()
  return state and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_buf_is_valid(state.buf)
end

local function wrap(text, width)
  local result, current = {}, ""
  local function flush()
    if current ~= "" then table.insert(result, current); current = "" end
  end
  for word in text:gmatch("%S+") do
    if current ~= "" then
      if vim.fn.strdisplaywidth(current .. " " .. word) <= width then
        current = current .. " " .. word
        word = ""
      else
        flush()
      end
    end
    for index = 0, vim.fn.strchars(word) - 1 do
      local char = vim.fn.strcharpart(word, index, 1)
      if current ~= "" and vim.fn.strdisplaywidth(current .. char) > width then flush() end
      current = current .. char
    end
  end
  flush()
  return #result > 0 and result or { "" }
end

local function render()
  if not valid() then return end
  local previous = state.entries and state.entries[vim.api.nvim_win_get_cursor(state.win)[1]]
  local lines, entries = {}, {}
  local function add(text, node, primary, relation, role, detail, label_start)
    lines[#lines + 1] = text
    entries[#lines] = { node = node, primary = primary, relation = relation, role = role,
      detail = detail, label_start = label_start }
  end
  add("Glance " .. state.active .. "/" .. #state.trees .. " " .. state.trees[state.active].name
    .. "  AI:" .. (state.conversation.id and state.conversation.id:sub(-8) or "new")
    .. "  [/] trees  S sessions  <CR> preview / again jump  d def  a ask  t trace  s summary  v preview  q quit", nil)
  local function visit(node, depth, inherited_relation)
    local relation = node.relation or inherited_relation
    local label = node.name
    if node.kind == "call" or node.kind == "reference" then
      if node.context ~= "" then label = label .. "  " .. node.context end
      if node.external then label = label .. "  (dependency; not expanded)" end
    end
    local kind
    if node.kind == "reference" then kind = "use"
    elseif node.kind == "file" then kind = "file"
    elseif node.kind == "proposal" then
      kind = (node.verified and "verified " or "proposed ") .. (node.type_label or "function")
    elseif node.kind == "call" then kind = node.type_label or "call"
    elseif node.kind ~= "section" then kind = node.type_label or "symbol" end
    local prefix = string.rep("  ", depth) .. (kind and kind .. "  " or "")
    add(prefix .. label, node, true, relation, nil, nil, #prefix)
    local function markdown_message(text, marker, role)
      local message_prefix = string.rep("  ", depth + 1) .. marker
      for _, segment in ipairs(markdown.render(text, message_prefix, vim.api.nvim_win_get_width(state.win))) do
        add(segment.text, node, false, relation, role, {
          kind = segment.kind, marks = segment.marks, start = segment.start, source = text,
        })
      end
    end
    if node.summary then
      markdown_message(node.summary, "│ ", "summary")
    end
    if node.trace_error then
      local error_prefix = string.rep("  ", depth + 1) .. "│ "
      for _, line in ipairs(wrap((node.trace_pending and "Trace: " or "Trace unavailable: ")
          .. node.trace_error,
          math.max(1, vim.api.nvim_win_get_width(state.win) - vim.fn.strdisplaywidth(error_prefix)))) do
        add(error_prefix .. line, node, false, relation, "error")
      end
    end
    local function message(text, marker, role)
      local message_prefix = string.rep("  ", depth + 1) .. marker
      local width = math.max(1, vim.api.nvim_win_get_width(state.win) - vim.fn.strdisplaywidth(message_prefix))
      for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
        for _, segment in ipairs(wrap(line, width)) do
          add(message_prefix .. segment, node, false, relation, role)
        end
      end
    end
    for _, turn in ipairs(node.questions or {}) do
      message(turn.question, "? ", "question")
      markdown_message(turn.answer, "│ ", "answer")
    end
    if node.ask_question then
      message(node.ask_question, "? ", "question")
      markdown_message(node.ask_pending and "Answering…" or ("Answer unavailable: " .. node.ask_error),
        "│ ", node.ask_pending and "answer" or "error")
    end
    for _, child in ipairs(node.children or {}) do visit(child, depth + 1, relation) end
  end
  visit(state.root, 0)
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  vim.api.nvim_buf_add_highlight(state.buf, ns, "Title", 0, 0, -1)
  for line, entry in ipairs(entries) do
    local node = entry.node
    if node and entry.role then
      local group = entry.role == "question" and "GlanceQuestion"
        or entry.role == "error" and "GlanceError" or "GlanceAnswer"
      vim.api.nvim_buf_add_highlight(state.buf, ns, group, line - 1, 0, -1)
      local detail = entry.detail
      if detail then
        local special = detail.kind == "heading" and "GlanceMarkdownHeading"
          or detail.kind == "code" and "GlanceMarkdownCode"
          or detail.kind == "fence" and "GlanceMarkdownFence"
          or detail.kind == "list" and "GlanceMarkdownList"
          or detail.kind == "quote" and "GlanceMarkdownQuote"
        if special then vim.api.nvim_buf_add_highlight(state.buf, ns, special, line - 1, 0, -1) end
        for _, mark in ipairs(detail.marks or {}) do
          vim.api.nvim_buf_add_highlight(state.buf, ns, mark.group, line - 1,
            detail.start + mark.start, detail.start + mark.finish)
        end
      end
    elseif node and entry.primary then
      local start = (lines[line]:find(node.name, (entry.label_start or 0) + 1, true) or 1) - 1
      local group = node.kind == "proposal" and (node.verified and "GlanceVerified" or "GlanceProposal")
        or node.kind == "section" and not node.relation and "GlanceSection"
        or entry.relation == "outgoing" and "GlanceOutgoing"
        or entry.relation == "incoming" and "GlanceIncoming"
        or (node.kind == "call" or node.kind == "reference") and "GlanceCall" or "GlanceDefinition"
      vim.api.nvim_buf_add_highlight(state.buf, ns, group, line - 1, start, start + #node.name)
      if node.kind == "call" or node.kind == "reference" then
        vim.api.nvim_buf_add_highlight(state.buf, ns, "GlanceLocation", line - 1, start + #node.name, -1)
      end
    end
  end
  state.entries = entries
  if previous and previous.node then
    for line, entry in ipairs(entries) do
      if entry.node == previous.node and entry.primary == previous.primary
          and entry.role == previous.role then
        vim.api.nvim_win_set_cursor(state.win, { line, 0 })
        break
      end
    end
  end
  vim.api.nvim_buf_clear_namespace(state.buf, selection_ns, 0, -1)
  if state.preview then
    local entry = entries[state.preview.line]
    if entry and entry.node == state.preview.node and entry.primary then
      vim.api.nvim_buf_set_extmark(state.buf, selection_ns, state.preview.line - 1, 0, {
        line_hl_group = "GlanceSelected",
      })
    else
      state.preview = nil
    end
  end
end

local function clear_preview()
  if not valid() then return end
  state.preview = nil
  vim.api.nvim_buf_clear_namespace(state.buf, selection_ns, 0, -1)
end

local function selected()
  if not valid() then return end
  local entry = state.entries[vim.api.nvim_win_get_cursor(state.win)[1]]
  return entry and entry.node
end

local function preview()
  if not valid() then return end
  local entry = state.entries[vim.api.nvim_win_get_cursor(state.win)[1]]
  if not entry or not entry.detail or (entry.role ~= "answer" and entry.role ~= "summary") then
    return notify("Select a summary or answer line to preview")
  end
  local source = entry.detail.source
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(source, "\n", { plain = true }))
  vim.bo[buf].modifiable = false
  local width = math.max(20, math.min(vim.o.columns - 4, math.floor(vim.o.columns * 0.8)))
  local height = math.max(4, math.min(vim.o.lines - 4, math.floor(vim.o.lines * 0.8)))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor", row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    width = width, height = height, style = "minimal",
    border = "rounded", title = "Glance · Markdown", title_pos = "center",
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].breakindent = true
  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  vim.keymap.set("n", "q", close, { buffer = buf })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf })
end

local function navigate(node, use, focus)
  if not node or node.kind == "section" then return end
  local path, row, col, encoding
  if use and node.site_path then
    path, row, col, encoding = node.site_path, node.site_line, node.site_col, node.encoding
    if node.entry then encoding = node.entry.client.offset_encoding or "utf-16" end
  elseif node.kind == "symbol" then
    path = vim.api.nvim_buf_get_name(node.buf)
    row, col = node.name_row + 1, node.name_col
  else
    path, row, col = node.path, node.line, node.col
    if node.entry then encoding = node.entry.client.offset_encoding or "utf-16" end
  end
  if not path or path == "" then return notify("This symbol has no file to jump to") end
  local target = state.origin
  if not vim.api.nvim_win_is_valid(target) then
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if win ~= state.win then target = win; break end
    end
  end
  if not target or not vim.api.nvim_win_is_valid(target) then return end
  local ok, err = pcall(vim.api.nvim_win_call, target, function()
    vim.cmd.edit(vim.fn.fnameescape(path))
  end)
  if not ok then return notify(tostring(err)) end
  local buf = vim.api.nvim_win_get_buf(target)
  if encoding then
    local text = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
    col = vim.str_byteindex(text, encoding, col)
  end
  if not pcall(vim.api.nvim_win_set_cursor, target, { row, col }) then
    return notify("Jump position is no longer available")
  end
  if highlighted and vim.api.nvim_buf_is_valid(highlighted) then
    vim.api.nvim_buf_clear_namespace(highlighted, jump_ns, 0, -1)
  end
  vim.api.nvim_buf_set_extmark(buf, jump_ns, row - 1, 0, {
    line_hl_group = "GlanceJumpLine", priority = 200,
  })
  highlighted = buf
  if focus then vim.api.nvim_set_current_win(target) end
  return true
end

local function project_directory(path)
  local directory = path ~= "" and (vim.fs.root(path, { ".git" })
    or vim.fs.root(path, { "pyproject.toml", "package.json", "go.mod",
      "Cargo.toml", "opencode.json", "opencode.jsonc" })) or nil
  if directory then return directory end
  local cwd = vim.uv.fs_realpath(vim.fn.getcwd())
  local real = path ~= "" and vim.uv.fs_realpath(path) or nil
  return cwd and real and real:sub(1, #cwd + 1) == cwd .. "/" and cwd
    or (path ~= "" and vim.fn.fnamemodify(path, ":h") or vim.fn.getcwd())
end

local function symbol_for(node)
  if node.kind == "symbol" then return node end
  if node.source then return node.source end
  if node.symbol then return node.symbol end
  if not node.entry then return nil, "No definition for this reference" end
  local item = node.entry.item
  local pos = (item.selectionRange or item.range).start
  local symbol, err = symbols.at_location(node.path, pos.line + 1, pos.character,
    node.entry.client.offset_encoding, node.entry.client)
  if symbol then node.symbol = symbol end
  return symbol, err
end

local function section(node, title, children, relation)
  node.children = node.children or {}
  local child = { kind = "section", name = title, children = children or {}, relation = relation }
  table.insert(node.children, child)
  render()
  return child
end

local function populate(node, depth, ancestors, direction_only)
  if not valid() or depth >= config.max_depth then return end
  local symbol = symbol_for(node)
  if symbol then
    node.children = vim.tbl_filter(function(child)
      return not trace.is_test(vim.api.nvim_buf_get_name(child.buf))
    end, symbols.children(symbol))
    while #node.children > config.max_results do table.remove(node.children) end
    if depth + 1 < config.max_depth then
      for _, child in ipairs(node.children) do populate(child, depth + 1, ancestors) end
    end
  else
    node.children = {}
  end
  render()
  local current = state
  local function fill(direction, fetch, ancestry)
    fetch(function(children, err)
      if state ~= current or not valid() then return end
      if err or not children or #children == 0 then return end
      local visible = {}
      local seen = {}
      for _, child in ipairs(children) do
        local key = table.concat({ child.path or "", child.line or "",
          child.site_path or "", child.site_line or "", child.site_col or "" }, ":")
        if not seen[key] and not trace.is_test(child.path)
            and not trace.is_test(child.site_path) then
          seen[key] = true
          if child.kind == "call" then
            local root = current.conversation.directory
            child.external = child.path:sub(1, #root + 1) ~= root .. "/"
              or child.path:find("/node_modules/", 1, true) ~= nil
          end
          visible[#visible + 1] = child
          if #visible >= config.max_results then break end
        end
      end
      if #visible == 0 then return end
      local label = (direction == "outgoing" and "calls (" or "called by (") .. #visible .. ")"
      local group = section(node, label, visible, direction)
      if depth + 2 < config.max_depth then
        for _, child in ipairs(group.children) do
          local key = child.path .. ":" .. child.line
          if child.kind == "call" and not child.external and not ancestry[key] then
            local next_ancestors = vim.tbl_extend("force", {}, ancestry)
            next_ancestors[key] = true
            populate(child, depth + 2, next_ancestors, direction)
          end
        end
      end
    end)
  end
  if node.kind == "symbol" and symbol then
    calls.references(symbol, function(found, err)
      if state ~= current or not valid() then return end
      if not err and found and #found > 0 then
        local visible = vim.tbl_filter(function(child)
          return not trace.is_test(child.path) and not trace.is_test(child.site_path)
        end, found)
        if #visible == 0 then return end
        local group = section(node, "references (" .. math.min(#visible, config.max_results) .. ")")
        for index, child in ipairs(visible) do
          if index > config.max_results then break end
          group.children[#group.children + 1] = child
        end
        render()
      end
    end)
  end
  local function directions(entry)
    for _, direction in ipairs({ "outgoing", "incoming" }) do
      if not direction_only or direction == direction_only then
        fill(direction, function(cb)
          calls.expand(entry, direction, cb)
        end, ancestors)
      end
    end
  end
  if node.entry then
    directions(node.entry)
  elseif symbol then
    calls.prepare(symbol, function(entry)
      if state ~= current or not valid() or not entry then return end
      directions(entry)
    end)
  end
end

function M.close()
  opening = opening + 1
  if valid() then vim.api.nvim_win_close(state.win, true) end
  state = nil
end

local function clear_ai(node)
  node.summary, node.summary_ok, node.summary_pending = nil, nil, nil
  node.questions, node.ask_question, node.ask_error, node.ask_pending = nil, nil, nil, nil
  node.trace_error, node.trace_pending = nil, nil
  for _, child in ipairs(node.children or {}) do clear_ai(child) end
end

local function choose_session(current, auto)
  if current.session_selecting then return end
  if current.conversation.busy then return notify("A Glance AI request is already running") end
  current.session_selecting = true
  ai.list(current.conversation.directory, function(records, err)
  if state ~= current or not valid() then return end
  if not records then
    current.session_selecting = false
    if not auto then notify(err) end
    return
  end
  local legacy = sessions.list(current.conversation.directory)
  local known = {}
  for _, record in ipairs(records) do known[record.id] = true end
  for _, record in ipairs(legacy or {}) do
    if not known[record.id] then records[#records + 1] = record end
  end
  if auto and #records == 0 then current.session_selecting = false; return end
  local function timestamp(record)
    local value = record.updated or 0
    return value > 100000000000 and value / 1000 or value
  end
  table.sort(records, function(a, b) return timestamp(a) > timestamp(b) end)
  local options = {
    { label = "New Glance session", new = true },
    { label = "Attach existing OpenCode session ID…", import = true },
  }
  for _, record in ipairs(records) do
    options[#options + 1] = {
      label = os.date("%Y-%m-%d", math.floor(timestamp(record))) .. "  "
        .. (record.title or "Glance") .. "  (" .. record.id:sub(-8) .. ")",
      record = record,
    }
  end
  vim.ui.select(options, {
    prompt = "Glance sessions · " .. current.conversation.directory,
    format_item = function(item) return item.label end,
  }, function(choice)
    if state ~= current or not valid() then return end
    current.session_selecting = false
    if not choice then return end
    local function activate(conversation)
      if state ~= current or not valid() then return end
      if current.conversation.id == conversation.id and current.conversation.id then return end
      for _, tree in ipairs(current.trees) do clear_ai(tree.root) end
      for index = #current.trees, 1, -1 do
        if current.trees[index].name:match("^AI trace:") or current.trees[index].name == "History" then
          table.remove(current.trees, index)
        end
      end
      current.active = 1
      current.root = current.trees[1].root
      current.conversation = conversation
      render()
    end
    local conversation = ai.conversation(current.conversation.directory, config.model)
    if choice.new then return activate(conversation) end
    local function attach(id)
      ai.attach(conversation, id, function(ok, attach_err)
        if state ~= current or not valid() then return end
        current.session_selecting = false
        if not ok then return notify(attach_err) end
        activate(conversation)
        ai.history(conversation, function(messages, history_err)
          if state ~= current or not valid() or current.conversation ~= conversation then return end
          if not messages then return notify(history_err) end
          local history = { kind = "section", name = "Past AI conversation", children = {} }
          for index = 1, #messages do
            local message = messages[index]
            if message.role == "assistant" and message.text and message.text ~= "" then
              local previous = messages[index - 1]
              history.children[#history.children + 1] = {
                kind = "section", name = "? " .. (previous and previous.role == "user"
                  and previous.text:gsub("%s+", " "):sub(1, 80) or "Response"),
                summary = message.text, children = {},
              }
            end
          end
          if #history.children > 0 then
            current.trees[#current.trees + 1] = { name = "History", root = history }
            render()
          end
        end)
      end)
    end
    if choice.import then
      current.session_selecting = true
      return vim.ui.input({ prompt = "OpenCode session ID: " }, function(id)
        if state ~= current or not valid() then return end
        if not id or vim.trim(id) == "" then current.session_selecting = false; return end
        attach(vim.trim(id))
      end)
    end
    current.session_selecting = true
    attach(choice.record.id)
  end)
  end)
end

local function show(root, origin, directory)
  M.close()
  vim.cmd("botright " .. config.width .. "vnew")
  local win = vim.api.nvim_get_current_win()
  local view = vim.api.nvim_get_current_buf()
  vim.bo[view].buftype = "nofile"
  vim.bo[view].bufhidden = "wipe"
  vim.bo[view].swapfile = false
  vim.bo[view].filetype = "glance"
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].wrap = false
  directory = directory or project_directory(vim.api.nvim_buf_get_name(root.buf))
  local tree = root and { name = "LSP · " .. root.name, root = root }
    or { name = "Questions", root = { kind = "section", name = "Project questions", children = {} } }
  state = {
    win = win, buf = view, origin = origin, root = tree.root, entries = {},
    trees = { tree }, active = 1,
    conversation = ai.conversation(directory, config.model),
  }
  local current = state
  current.conversation.on_created = function()
    if state == current and valid() then render() end
  end
  local function switch(direction)
    local next_index = state.active + direction
    if next_index < 1 then next_index = #state.trees end
    if next_index > #state.trees then next_index = 1 end
    state.active, state.root = next_index, state.trees[next_index].root
    render()
    vim.api.nvim_win_set_cursor(state.win, { 2, 0 })
  end
  -- Brackets commonly prefix longer mappings (for example [j and ]k).
  -- nowait makes each tree switch complete before the next movement key arrives.
  vim.keymap.set("n", "]", function() switch(1) end, { buffer = view, nowait = true })
  vim.keymap.set("n", "[", function() switch(-1) end, { buffer = view, nowait = true })
  vim.keymap.set("n", "q", M.close, { buffer = view })
  vim.keymap.set("n", "<Esc>", M.close, { buffer = view })
  vim.keymap.set("n", "<CR>", function()
    local line = vim.api.nvim_win_get_cursor(win)[1]
    local node = selected()
    if not node or node.kind == "section" then return end
    if current.preview and current.preview.node == node and current.preview.line == line then
      if navigate(node, true, true) then clear_preview() end
    elseif navigate(node, true, false) then
      clear_preview()
      current.preview = { node = node, line = line }
      vim.api.nvim_buf_set_extmark(view, selection_ns, line - 1, 0, {
        line_hl_group = "GlanceSelected",
      })
    end
  end, { buffer = view })
  vim.keymap.set("n", "d", function()
    if navigate(selected(), false, true) then clear_preview() end
  end, { buffer = view })
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = view,
    callback = function()
      if state == current and current.preview
          and vim.api.nvim_win_get_cursor(win)[1] ~= current.preview.line then
        clear_preview()
      end
    end,
  })
  vim.keymap.set("n", "v", preview, { buffer = view })
  vim.keymap.set("n", "S", function() choose_session(current) end, { buffer = view })
  vim.keymap.set("n", "s", function()
    if current.session_selecting then return notify("Choose a Glance session first") end
    local node = selected()
    if not node or node.kind == "section" then return end
    local symbol, err = symbol_for(node)
    if not symbol then return notify(err) end
    if node.summary_ok or node.summary_pending then return end
    node.summary_pending = true
    node.summary = "Generating summary…"
    render()
    local current = state
    ai.summarize(symbol, function(text, error_message)
      if state ~= current or not valid() then return end
      node.summary_pending = false
      node.summary_ok = text ~= nil
      node.summary = text or ("Summary unavailable: " .. (error_message or "unknown error"))
      render()
    end, config.model, current.conversation)
  end, { buffer = view })
  vim.keymap.set("n", "a", function()
    if current.session_selecting then return notify("Choose a Glance session first") end
    local node = selected()
    if not node or node.kind == "section" then return end
    if node.ask_pending then return notify("A question for this symbol is already in progress") end
    local symbol, err = symbol_for(node)
    if not symbol then return notify(err) end
    local current = state
    vim.ui.input({ prompt = "Ask about " .. node.name .. ": ", default = node.ask_error and node.ask_question or "" },
      function(input)
        if state ~= current or not valid() or not input then return end
        input = vim.trim(input)
        if input == "" or node.ask_pending then return end
        node.ask_question, node.ask_error, node.ask_pending = input, nil, true
        render()
        ai.ask(symbol, input, node.questions or {}, function(answer, error_message)
          if state ~= current or not valid() then return end
          node.ask_pending = false
          if answer and answer ~= "" then
            node.questions = node.questions or {}
            table.insert(node.questions, { question = input, answer = answer })
            node.ask_question, node.ask_error = nil, nil
          else
            node.ask_error = error_message or "Empty answer"
          end
          render()
        end, config.model, current.conversation)
      end)
  end, { buffer = view })
  vim.keymap.set("n", "t", function()
    if current.session_selecting then return notify("Choose a Glance session first") end
    local node = selected()
    if not node or node.kind == "section" then return end
    local symbol, err = symbol_for(node)
    if not symbol then return notify(err) end
    local current = state
    vim.ui.input({ prompt = "Trace from " .. node.name .. ": " }, function(question)
      if state ~= current or not valid() or not question or vim.trim(question) == "" then return end
      if current.conversation.busy then return notify("A Glance AI request is already running") end
      node.trace_pending = true
      node.trace_error = "Generating read-only trace…"
      render()
      ai.trace(symbol, vim.trim(question), current.conversation, function(text, trace_err)
        if state ~= current or not valid() then return end
        node.trace_pending = false
        if not text then
          node.trace_error = trace_err or "OpenCode returned no trace"
          return render()
        end
        local tree, parse_err = trace.parse(text, current.conversation.directory)
        if not tree then
          node.trace_error = parse_err
          return render()
        end
        node.trace_error = nil
        current.trees[#current.trees + 1] = { name = tree.name, root = tree }
        current.active, current.root = #current.trees, tree
        render()
        vim.api.nvim_win_set_cursor(current.win, { 2, 0 })
        trace.verify(tree, function()
          if state == current and valid() then render() end
        end)
      end)
    end)
  end, { buffer = view })
  render()
  vim.api.nvim_win_set_cursor(win, { 2, 0 })
  if root then
    populate(root, 0, { [vim.api.nvim_buf_get_name(root.buf) .. ":" .. (root.name_row + 1)] = true })
  end
  -- Session listing is asynchronous; opening the LSP tree does not depend on OpenCode.
  choose_session(current, true)
end

local function ask_repo(question, origin, directory)
  if not valid() or state.conversation.directory ~= directory then show(nil, origin, directory) end
  local current = state
  local tree
  for _, candidate in ipairs(current.trees) do
    if candidate.name == "Questions" then tree = candidate; break end
  end
  if not tree then
    tree = { name = "Questions",
      root = { kind = "section", name = "Project questions", children = {} } }
    current.trees[#current.trees + 1] = tree
  end
  for index, candidate in ipairs(current.trees) do
    if candidate == tree then current.active = index; break end
  end
  current.root = tree.root
  vim.api.nvim_set_current_win(current.win)
  if current.conversation.busy then
    render()
    return notify("A Glance AI request is already running")
  end
  if current.session_selecting then return notify("Choose a Glance session first") end
  tree.root.ask_question, tree.root.ask_pending, tree.root.ask_error = question, true, nil
  render()
  ai.ask_repo(current.conversation, question, function(text, err)
    if state ~= current or not valid() then return end
    tree.root.ask_pending = false
    local answer, files
    if text then answer, files = repo.parse(text, directory) end
    if not answer or answer == "" then
      tree.root.ask_error = err or "OpenCode returned no answer"
    else
      tree.root.ask_question, tree.root.ask_error = nil, nil
      local entry = {
        kind = "section", name = "? " .. question:gsub("\n", " "):sub(1, 100),
        summary = answer, children = {},
      }
      if #files > 0 then
        entry.children[1] = {
          kind = "section", name = "Relevant files", children = files,
        }
      end
      tree.root.children[#tree.root.children + 1] = entry
    end
    render()
  end)
end

function M.ask()
  if prompt_win and vim.api.nvim_win_is_valid(prompt_win) then
    vim.api.nvim_set_current_win(prompt_win)
    return
  end
  local origin = vim.api.nvim_get_current_win()
  if valid() and origin == state.win then origin = state.origin end
  if not vim.api.nvim_win_is_valid(origin) then return end
  vim.api.nvim_set_current_win(origin)
  local directory = project_directory(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(origin)))
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  local width = math.max(20, math.min(72, vim.o.columns - 4))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "cursor", row = 1, col = 0, width = width, height = 1,
    style = "minimal", border = "rounded", title = " Glance · Ask project ",
    title_pos = "center",
  })
  prompt_win = win
  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    if prompt_win == win then prompt_win = nil end
    if vim.api.nvim_win_is_valid(origin) then vim.api.nvim_set_current_win(origin) end
  end
  local function submit()
    local question = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), " "))
    close()
    if question ~= "" then ask_repo(question, origin, directory) end
  end
  vim.keymap.set("i", "<CR>", submit, { buffer = buf })
  vim.keymap.set("i", "<Esc>", close, { buffer = buf })
  vim.keymap.set("n", "<CR>", submit, { buffer = buf })
  vim.keymap.set("n", "q", close, { buffer = buf })
  vim.cmd.startinsert()
end

function M.open()
  opening = opening + 1
  local token = opening
  local origin = vim.api.nvim_get_current_win()
  if valid() and origin == state.win then origin = state.origin end
  if not vim.api.nvim_win_is_valid(origin) then return end
  local buf = vim.api.nvim_win_get_buf(origin)
  if trace.is_test(vim.api.nvim_buf_get_name(buf)) then
    return notify("Function trees exclude test files")
  end
  local cursor = vim.api.nvim_win_get_cursor(origin)
  local row, col = cursor[1] - 1, cursor[2]
  if symbols.is_reference(buf, row, col) then
    calls.definition_at(buf, row, col, function(root)
      if token ~= opening or not vim.api.nvim_win_is_valid(origin) then return end
      root = root or symbols.at_token(buf, row, col)
      if not root then return notify("No symbol at cursor") end
      if trace.is_test(vim.api.nvim_buf_get_name(root.buf)) then
        return notify("Function trees exclude test files")
      end
      root.site_path = vim.api.nvim_buf_get_name(buf)
      root.site_line, root.site_col = row + 1, col
      show(root, origin)
    end)
  else
    local root, err = symbols.at_cursor(buf, row, col)
    if not root then return notify(err) end
    show(root, origin)
  end
end

function M.setup(opts)
  config = vim.tbl_extend("force", { width = 52, max_depth = 3, max_results = 30 }, opts or {})
  vim.api.nvim_set_hl(0, "GlanceDefinition", { default = true, link = "Function" })
  vim.api.nvim_set_hl(0, "GlanceCall", { default = true, link = "Special" })
  vim.api.nvim_set_hl(0, "GlanceSection", { default = true, link = "Type" })
  vim.api.nvim_set_hl(0, "GlanceOutgoing", { default = true, fg = "#4FC3F7", bold = true })
  vim.api.nvim_set_hl(0, "GlanceIncoming", { default = true, fg = "#FFB86C", bold = true })
  vim.api.nvim_set_hl(0, "GlanceLocation", { default = true, link = "Comment" })
  vim.api.nvim_set_hl(0, "GlanceJumpLine", { default = true, link = "Visual" })
  vim.api.nvim_set_hl(0, "GlanceSelected", { default = true, link = "Visual" })
  vim.api.nvim_set_hl(0, "GlanceQuestion", { default = true, link = "Statement" })
  vim.api.nvim_set_hl(0, "GlanceAnswer", { default = true, link = "Normal" })
  vim.api.nvim_set_hl(0, "GlanceError", { default = true, link = "DiagnosticError" })
  vim.api.nvim_set_hl(0, "GlanceProposal", { default = true, fg = "#C792EA", italic = true })
  vim.api.nvim_set_hl(0, "GlanceVerified", { default = true, link = "DiagnosticOk" })
  vim.api.nvim_set_hl(0, "GlanceMarkdownHeading", { default = true, link = "Title" })
  vim.api.nvim_set_hl(0, "GlanceMarkdownCode", { default = true, link = "String" })
  vim.api.nvim_set_hl(0, "GlanceMarkdownFence", { default = true, link = "Comment" })
  vim.api.nvim_set_hl(0, "GlanceMarkdownList", { default = true, link = "Identifier" })
  vim.api.nvim_set_hl(0, "GlanceMarkdownQuote", { default = true, link = "Comment" })
  vim.api.nvim_set_hl(0, "GlanceMarkdownStrong", { default = true, bold = true })
  vim.api.nvim_set_hl(0, "GlanceMarkdownInlineCode", { default = true, link = "String" })
  local group = vim.api.nvim_create_augroup("Glance", { clear = true })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function() if valid() then render() end end,
  })
  vim.api.nvim_create_user_command("Glance", M.open, { desc = "Explore the symbol under the cursor" })
  vim.api.nvim_create_user_command("GlanceAsk", M.ask, { desc = "Ask OpenCode about the project" })
end

return M
