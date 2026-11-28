local symbols = require("glance.symbols")
local calls = require("glance.calls")
local ai = require("glance.ai")
local chat = require("glance.chat")
local repo = require("glance.repo")
local sessions = require("glance.sessions")

local M = {}
local view_names = {
  call_tree = "Tree",
  locations = "Locations",
  walkthrough = "Walkthrough",
  diagram = "Diagram",
  type_layout = "Type Layout",
}
local state
local opening = 0
local ns = vim.api.nvim_create_namespace("glance")
local jump_ns = vim.api.nvim_create_namespace("glance_jump")
local selection_ns = vim.api.nvim_create_namespace("glance_selection")
local highlighted
local config = { width = 52, max_depth = 3, max_results = 30 }
local frames = { "◐", "◓", "◑", "◒" }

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

local function fit(text, width)
  local result = ""
  for index = 0, vim.fn.strchars(text) - 1 do
    local char = vim.fn.strcharpart(text, index, 1)
    if vim.fn.strdisplaywidth(result .. char) > width then
      return vim.fn.strcharpart(result, 0, math.max(0, vim.fn.strchars(result) - 1)) .. "…"
    end
    result = result .. char
  end
  return result
end

local function render()
  if not valid() then return end
  local cursor = vim.api.nvim_win_get_cursor(state.win)
  local previous = state.entries and state.entries[cursor[1]]
  local lines, entries = {}, {}
  local last = state.turns[#state.turns]
  local pending = last and last.pending
  if pending and not state.spinner then
    local current = state
    state.spinner = vim.uv.new_timer()
    state.spinner:start(120, 120, vim.schedule_wrap(function()
      if state ~= current or not valid() then return end
      current.frame = (current.frame % #frames) + 1
      render()
    end))
  elseif not pending and state.spinner then
    state.spinner:stop()
    state.spinner:close()
    state.spinner = nil
  end
  local function add(text, node, primary, relation, role, detail, label_start)
    lines[#lines + 1] = text
    entries[#lines] = { node = node, primary = primary, relation = relation, role = role,
      detail = detail, label_start = label_start }
  end
  local info = vim.fn.getwininfo(state.win)[1]
  local width = math.max(1, vim.api.nvim_win_get_width(state.win) - (info and info.textoff or 0) - 1)
  local heading = "Glance"
  local view = state.trees[state.active]
  if view then
    local label = view.name .. " " .. state.active .. "/" .. #state.trees
    heading = "Glance • " .. label
    if vim.fn.strdisplaywidth(heading) > width then heading = label end
  end
  add(fit(heading, width), nil)
  local function visit(node, depth, inherited_relation)
    local relation = node.relation or inherited_relation
    local label = node.name
    local indent = string.rep(" ", math.min(depth * 2, math.max(0, width - 8)))
    if node.kind == "file" and node.excerpt then
      local location = indent .. "↳ " .. node.line
      local remaining = width - vim.fn.strdisplaywidth(location)
      local excerpt = remaining > 4 and fit("  " .. node.excerpt, remaining) or ""
      add(location .. excerpt, node, true, relation, "file-link",
        { location_end = #location }, #indent)
      return
    end
    if node.kind == "call" or node.kind == "reference" then
      if node.context ~= "" then label = label .. "  " .. node.context end
      if node.external then label = label .. "  (dependency; not expanded)" end
    end
    local kind
    if node.kind == "reference" then kind = "use"
    elseif node.kind == "file" then kind = "file"
    elseif node.kind == "call" then kind = node.type_label or "call"
    elseif node.kind ~= "section" then kind = node.type_label or "symbol" end
    local prefix = indent .. (kind and kind .. "  " or "")
    local full_label = prefix .. label
    local wrapped
    if vim.fn.strdisplaywidth(full_label) <= width then
      wrapped = { full_label }
    else
      wrapped = {}
      for _, part in ipairs(wrap((kind and kind .. "  " or "") .. label, width - #indent)) do
        wrapped[#wrapped + 1] = indent .. part
      end
    end
    for index, line in ipairs(wrapped) do
      add(line, node, index == 1, relation, node.detail and "operation" or node.file_group and "file-path" or nil,
        nil, #prefix)
    end
    if node.description then
      local padding = string.rep(" ", math.min(#indent + 2, width - 1))
      for _, part in ipairs(wrap(node.description, width - #padding)) do
        add(padding .. part, node, false, relation, "operation-description")
      end
    end
    if node.detail then
      for _, part in ipairs(wrap(node.detail, width - #indent)) do
        add(indent .. part, node, false, relation, "operation-detail")
      end
    end
    for index, child in ipairs(node.children or {}) do
      if index > 1 and (child.description or child.file_group) then add("", nil) end
      visit(child, depth + 1, relation)
    end
  end
  if state.root then visit(state.root, 0) end
  if not vim.deep_equal(state.lines, lines) then
    local old = state.lines or {}
    local first = 1
    while first <= #old and first <= #lines and old[first] == lines[first] do first = first + 1 end
    local old_end, new_end = #old, #lines
    while old_end >= first and new_end >= first and old[old_end] == lines[new_end] do
      old_end, new_end = old_end - 1, new_end - 1
    end
    local view = vim.api.nvim_win_call(state.win, vim.fn.winsaveview)
    vim.bo[state.buf].modifiable = true
    vim.api.nvim_buf_set_lines(state.buf, first - 1, old_end, false,
      vim.list_slice(lines, first, new_end))
    vim.bo[state.buf].modifiable = false
    vim.api.nvim_win_call(state.win, function() pcall(vim.fn.winrestview, view) end)
    state.lines = lines
  end
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  vim.api.nvim_buf_add_highlight(state.buf, ns, "Title", 0, 0, -1)
  for line, entry in ipairs(entries) do
    local node = entry.node
    if node and entry.role then
      if entry.role == "file-link" then
        vim.api.nvim_buf_add_highlight(state.buf, ns, "GlanceFileLine",
          line - 1, 0, entry.detail.location_end)
        vim.api.nvim_buf_add_highlight(state.buf, ns, "GlanceLocation",
          line - 1, entry.detail.location_end, -1)
      else
        local group = entry.role == "file-path" and "GlanceFilePath"
          or entry.role == "operation" and "GlanceDefinition"
          or entry.role == "operation-description" and "GlanceWalkthroughDescription"
          or entry.role == "operation-detail" and "GlanceLocation"
          or entry.role == "error" and "GlanceError" or "GlanceProgress"
        vim.api.nvim_buf_add_highlight(state.buf, ns, group, line - 1, 0, -1)
      end
    elseif node and entry.primary then
      local start = (lines[line]:find(node.name, (entry.label_start or 0) + 1, true) or 1) - 1
      local group = node.kind == "section" and not node.relation and "GlanceSection"
        or entry.relation == "outgoing" and "GlanceOutgoing"
        or entry.relation == "incoming" and "GlanceIncoming"
        or (node.kind == "call" or node.kind == "reference") and "GlanceCall" or "GlanceDefinition"
      if lines[line]:find(node.name, (entry.label_start or 0) + 1, true) then
        vim.api.nvim_buf_add_highlight(state.buf, ns, group, line - 1, start, start + #node.name)
      end
      if node.kind == "call" or node.kind == "reference" then
        vim.api.nvim_buf_add_highlight(state.buf, ns, "GlanceLocation", line - 1, start + #node.name, -1)
      end
    end
  end
  state.entries = entries
  local at_cursor = entries[cursor[1]]
  if previous and previous.node and (not at_cursor or at_cursor.node ~= previous.node
      or at_cursor.primary ~= previous.primary or at_cursor.role ~= previous.role) then
    for line, entry in ipairs(entries) do
      if entry.node == previous.node and entry.primary == previous.primary
          and entry.role == previous.role then
        vim.api.nvim_win_set_cursor(state.win, { line, 0 })
        break
      end
    end
  else
    pcall(vim.api.nvim_win_set_cursor, state.win, { math.min(cursor[1], #lines), cursor[2] })
  end
  vim.api.nvim_buf_clear_namespace(state.buf, selection_ns, 0, -1)
  if state.preview then
    local entry = entries[vim.api.nvim_win_get_cursor(state.win)[1]]
    if entry and entry.node == state.preview then
      for line, part in ipairs(entries) do
        if part.node == state.preview then
          vim.api.nvim_buf_set_extmark(state.buf, selection_ns, line - 1, 0, { line_hl_group = "GlanceSelected" })
        end
      end
    else
      state.preview = nil
    end
  end
  chat.render(state.chat, state.turns, state.show_reasoning, frames[state.frame],
    state.conversation.title or (state.conversation.id and "Session " .. state.conversation.id:sub(-8))
      or "New session")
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
  if node.end_line and node.end_line > vim.api.nvim_buf_line_count(buf) then
    return notify("Source range is no longer available")
  end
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
    end_row = node.end_line, hl_group = node.end_line and "GlanceJumpLine" or nil,
    hl_eol = node.end_line ~= nil,
  })
  highlighted = buf
  if focus then vim.api.nvim_set_current_win(target) end
  return true
end

local function project_directory(path)
  local start = path ~= "" and path or vim.fn.getcwd()
  local directory = vim.fs.root(start, { ".git" })
    or vim.fs.root(start, { "pyproject.toml", "package.json", "go.mod",
      "Cargo.toml", "opencode.json", "opencode.jsonc" })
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
      return not repo.is_test(vim.api.nvim_buf_get_name(child.buf))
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
        if not seen[key] and not repo.is_test(child.path)
            and not repo.is_test(child.site_path) then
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
          return not repo.is_test(child.path) and not repo.is_test(child.site_path)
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
  if state and state.spinner then
    state.spinner:stop()
    state.spinner:close()
    state.spinner = nil
  end
  if state and state.session_picker then state.session_picker.close() end
  if state then chat.close(state.chat) end
  if valid() then vim.api.nvim_win_close(state.win, true) end
  state = nil
end

local function progress_for(current, turn)
  return function(progress)
    if state ~= current or not valid() or not turn.pending then return end
    turn.status, turn.reasoning, turn.steps = progress.status, progress.reasoning, progress.steps
    if progress.text and progress.text ~= "" then turn.answer = progress.text end
    render()
  end
end

local function refresh_title(current)
  local id = current.conversation.id
  if not id then return end
  ai.list(current.conversation.directory, function(records)
    if state ~= current or not valid() or current.conversation.id ~= id or not records then return end
    for _, record in ipairs(records) do
      if record.id == id and record.title and record.title ~= "" then
        current.conversation.title = record.title
        render()
        break
      end
    end
  end)
end

local function add_views(current, views)
  local conversation = current.conversation
  local function refresh()
    if state ~= current or not valid() or current.conversation ~= conversation then return false end
    render()
    return true
  end
  for _, view in ipairs(views or {}) do
    local root = require("glance.views").build(view, conversation.directory, config, refresh)
    table.insert(current.trees, { name = view_names[view.kind], root = root, tool_view = true })
    current.active, current.root = #current.trees, root
  end
end

local function choose_session(current, auto)
  if current.session_picker and vim.api.nvim_win_is_valid(current.session_picker.win) then
    vim.api.nvim_set_current_win(current.session_picker.win)
    return
  end
  if current.session_selecting then return end
  if current.conversation.busy then return notify("A Glance AI request is already running") end
  current.session_selecting = true
  ai.list(current.conversation.directory, function(records, err)
    local function activate(conversation)
      if state ~= current or not valid() then return end
      if current.conversation.id == conversation.id and current.conversation.id then return end
      for index = #current.trees, 1, -1 do
        if current.trees[index].tool_view then table.remove(current.trees, index) end
      end
      current.active = #current.trees
      current.root = current.trees[current.active] and current.trees[current.active].root
      current.conversation = conversation
      chat.reset_input(current.chat)
      current.turns = {}
      current.chat.status = nil
      render()
    end
    local function restore(conversation)
      current.chat.status = "Restoring session history…"
      render()
      ai.history(conversation, function(messages, history_err)
        if state ~= current or not valid() or current.conversation ~= conversation then return end
        current.session_selecting = false
        if not messages then
          current.chat.status = "History unavailable: " .. (history_err or "OpenCode request failed")
          render()
          return notify(history_err or "Could not restore session history")
        end
        for i = #current.trees, 1, -1 do
          if current.trees[i].tool_view then table.remove(current.trees, i) end
        end
        current.active = #current.trees
        current.root = current.trees[current.active] and current.trees[current.active].root
        local restored, turn = {}, nil
        for _, message in ipairs(messages) do
          add_views(current, message.views)
          if message.role == "user" then
            local text = message.text or ""
            local question = message.question
              or text:match("^Question: (.*)\nAnswer with repository file/line evidence%.")
              or text:match("^Question: (.*)\nExplain definitions, calls and evidence")
              or text:match("^(Propose a call trace for: .-)\nSelected ")
              or text:match("^(Summarize .-)%s+Give its purpose and behavior")
              or text:match("^Question: (.*)") or text
            turn = { question = question, scope = message.scope }
            restored[#restored + 1] = turn
          elseif message.role == "assistant" and message.text and message.text ~= "" then
            if not turn then
              turn = {}
              restored[#restored + 1] = turn
            end
            turn.answer = turn.answer and (turn.answer .. "\n\n" .. message.text) or message.text
          end
        end
        if #restored > 0 or #current.turns == 0 then current.turns = restored end
        current.chat.status = #current.turns == 0 and "No saved messages in this session." or nil
        render()
      end)
    end
    local function attach(id, title)
      if state ~= current or not valid() then return end
      current.session_selecting = true
      if current.conversation.id == id then
        return restore(current.conversation)
      end
      local conversation = ai.conversation(current.conversation.directory, config.model)
      ai.attach(conversation, id, function(ok, attach_err)
        if state ~= current or not valid() then return end
        if not ok then
          current.session_selecting = false
          return notify(attach_err or "Could not attach session")
        end
        conversation.title = title or conversation.title
        activate(conversation)
        restore(conversation)
      end)
    end
    if state ~= current or not valid() then return end
    if not records then
      current.session_selecting = false
      if not auto then notify(err or "Could not load sessions") end
      return
    end
    local known = {}
    for _, record in ipairs(records) do known[record.id] = true end
    for _, record in ipairs(sessions.list(current.conversation.directory) or {}) do
      if not known[record.id] then records[#records + 1] = record end
    end
    if auto and #records == 0 then current.session_selecting = false; return end
    local function timestamp(record)
      local value = record.updated or 0
      return value > 100000000000 and value / 1000 or value
    end
    table.sort(records, function(a, b) return timestamp(a) > timestamp(b) end)
    current.session_picker = require("glance.session_picker").open({
      records = records,
      current_id = function() return current.conversation.id end,
      on_close = function() current.session_picker = nil; current.session_selecting = false end,
      on_new = function()
        activate(ai.conversation(current.conversation.directory, config.model))
      end,
      on_attach = function(record) attach(record.id, record.title) end,
      on_import = function(id) attach(id) end,
      on_delete = function(record, done)
        if current.conversation.busy then
          notify("A Glance AI request is already running")
          return done(false)
        end
        ai.delete(current.conversation.directory, record.id, function(ok, delete_err)
          if state ~= current or not valid() then return end
          if not ok then notify(delete_err or "Could not delete session"); return done(false) end
          local removed, remove_err = sessions.forget(current.conversation.directory, record.id)
          if not removed then notify(remove_err) end
          if current.conversation.id == record.id then
            activate(ai.conversation(current.conversation.directory, config.model))
          end
          for index, item in ipairs(records) do
            if item.id == record.id then table.remove(records, index); break end
          end
          done(true)
        end)
      end,
    })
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
  local tree = root and { name = view_names.call_tree, root = root }
  state = {
    win = win, buf = view, origin = origin, root = root, entries = {}, lines = { "" },
    trees = { tree }, active = root and 1 or 0, turns = {}, frame = 1, show_reasoning = true,
    conversation = ai.conversation(directory, config.model),
  }
  local current = state
  current.chat = chat.open(win, "Ask project · " .. vim.fs.basename(directory))
  local function selected_scope()
    local node = selected()
    if not node or node.kind == "section" then return end
    local symbol, err
    if node.kind == "location" or (node.kind ~= "symbol" and node.site_path) then
      local path = node.site_path or node.path
      local buf = vim.fn.bufadd(path)
      vim.fn.bufload(buf)
      local row = (node.site_line or node.line) - 1
      local text = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      if not text then notify("Source location is no longer available"); return end
      local col = node.site_col or node.col
      local encoding = node.entry and node.entry.client.offset_encoding or node.encoding
      if encoding then col = vim.str_byteindex(text, encoding, col, false) end
      symbol = { buf = buf, name = node.symbol_name or node.name, row = row, col = col, name_row = row,
        name_col = col, end_row = node.end_line and node.end_line - 1 or row }
    else
      symbol, err = symbol_for(node)
      if not symbol then notify(err); return end
    end
    local path = vim.api.nvim_buf_get_name(symbol.buf)
    local line = symbol.name_row + 1
    local relative = vim.fs.relpath(directory, path) or path
    return { symbol = symbol, label = "Ask about " .. symbol.name:gsub("%s+", " ") .. " · " .. relative .. ":" .. line,
      key = path .. ":" .. line .. ":" .. symbol.name_col }
  end
  local function submit(question, scope, summarize)
    if state ~= current or not valid() then return false end
    if current.session_selecting then notify("Choose a Glance session first"); return false end
    if current.conversation.busy then notify("A Glance AI request is already running"); return false end
    local turn = { question = question, scope = scope.label, pending = true, status = "Generating…" }
    current.turns[#current.turns + 1] = turn
    current.chat.status = nil
    render()
    local function finish(answer, err, views)
      if state ~= current or not valid() then return end
      turn.pending, turn.status, turn.answer, turn.error = false, nil, answer, err
      add_views(current, views)
      render()
      if answer then refresh_title(current) end
    end
    if summarize then
      ai.summarize(scope.symbol, finish, config.model, current.conversation, progress_for(current, turn))
    elseif scope.symbol then
      ai.ask(scope.symbol, question, {}, finish, config.model, current.conversation, progress_for(current, turn))
    else
      ai.ask_repo(current.conversation, question, finish, progress_for(current, turn))
    end
    return true
  end
  current.chat.on_prompt = submit
  current.conversation.on_created = function()
    if state == current and valid() then render() end
  end
  local function switch(direction)
    if #current.trees == 0 then return end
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
  vim.keymap.set("n", "<Tab>", function()
    if vim.api.nvim_win_is_valid(current.chat.win) then
      vim.api.nvim_set_current_win(current.chat.win)
    end
  end, { buffer = view })
  local function select_entry()
    local node = selected()
    if not node or node.kind == "section" then return end
    if current.preview == node then
      if navigate(node, true, true) then clear_preview() end
    elseif navigate(node, true, false) then
      current.preview = node
      render()
    end
  end
  vim.keymap.set("n", "<CR>", select_entry, { buffer = view })
  -- Let the native mouse press focus the clicked window and position the cursor.
  vim.keymap.set("n", "<LeftRelease>", function()
    local mouse = vim.fn.getmousepos()
    if mouse.winid ~= win or mouse.line ~= vim.api.nvim_win_get_cursor(win)[1] then return end
    select_entry()
  end, { buffer = view })
  vim.keymap.set("n", "d", function()
    if navigate(selected(), false, true) then clear_preview() end
  end, { buffer = view })
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = view,
    callback = function()
      if state == current and current.preview and selected() ~= current.preview then
        clear_preview()
      end
    end,
  })
  vim.keymap.set("n", "v", function()
    if vim.api.nvim_win_is_valid(current.chat.win) then vim.api.nvim_set_current_win(current.chat.win) end
  end, { buffer = view })
  vim.keymap.set("n", "R", function()
    current.show_reasoning = not current.show_reasoning
    render()
  end, { buffer = view })
  vim.keymap.set("n", "S", function() choose_session(current) end, { buffer = view })
  vim.keymap.set("n", "s", function()
    local scope = selected_scope()
    if scope then submit("Summarize " .. scope.symbol.name, scope, true) end
  end, { buffer = view })
  vim.keymap.set("n", "a", function()
    local scope = selected_scope()
    if scope then chat.prompt(current.chat, scope) end
  end, { buffer = view })
  render()
  if root then
    vim.api.nvim_win_set_cursor(win, { 2, 0 })
    populate(root, 0, { [vim.api.nvim_buf_get_name(root.buf) .. ":" .. (root.name_row + 1)] = true })
  else
    vim.api.nvim_set_current_win(current.chat.win)
  end
  -- Session listing is asynchronous; opening the LSP tree does not depend on OpenCode.
  choose_session(current, true)
end

function M.open()
  opening = opening + 1
  local token = opening
  local origin = vim.api.nvim_get_current_win()
  if valid() and (origin == state.win or origin == state.chat.win or origin == state.chat.prompt_win) then
    origin = state.origin
  end
  if not vim.api.nvim_win_is_valid(origin) then return end
  local buf = vim.api.nvim_win_get_buf(origin)
  local path = vim.api.nvim_buf_get_name(buf)
  local directory = project_directory(path)
  local function display(root)
    if valid() and state.conversation.directory == directory then
      if not root then vim.api.nvim_set_current_win(state.chat.win); return end
      state.origin = origin
      table.insert(state.trees, { name = view_names.call_tree, root = root })
      state.active, state.root = #state.trees, root
      vim.api.nvim_set_current_win(state.win)
      render()
      vim.api.nvim_win_set_cursor(state.win, { 2, 0 })
      populate(root, 0, {})
    else
      show(root, origin, directory)
    end
  end
  local cursor = vim.api.nvim_win_get_cursor(origin)
  local row, col = cursor[1] - 1, cursor[2]
  local text = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  if repo.is_test(path) or not text:sub(col + 1, col + 1):match("%S") then return display(nil) end
  if symbols.is_reference(buf, row, col) then
    calls.definition_at(buf, row, col, function(root)
      if token ~= opening or not vim.api.nvim_win_is_valid(origin) then return end
      root = root or symbols.at_token(buf, row, col)
      if not root or repo.is_test(vim.api.nvim_buf_get_name(root.buf)) then return display(nil) end
      root.site_path = vim.api.nvim_buf_get_name(buf)
      root.site_line, root.site_col = row + 1, col
      display(root)
    end)
  else
    local root = symbols.at_cursor(buf, row, col)
    display(root)
  end
end

function M.setup(opts)
  config = vim.tbl_extend("force", { width = 52, max_depth = 3, max_results = 30 }, opts or {})
  vim.api.nvim_set_hl(0, "GlanceDefinition", { default = true, link = "Function" })
  vim.api.nvim_set_hl(0, "GlancePaneBorder", { default = true, link = "FloatBorder" })
  vim.api.nvim_set_hl(0, "GlanceWalkthroughDescription", { default = true, fg = "#FFFFFF", ctermfg = 15 })
  vim.api.nvim_set_hl(0, "GlanceCall", { default = true, link = "Special" })
  vim.api.nvim_set_hl(0, "GlanceSection", { default = true, link = "Type" })
  vim.api.nvim_set_hl(0, "GlanceOutgoing", { default = true, fg = "#4FC3F7", bold = true })
  vim.api.nvim_set_hl(0, "GlanceIncoming", { default = true, fg = "#FFB86C", bold = true })
  vim.api.nvim_set_hl(0, "GlanceLocation", { default = true, link = "Comment" })
  vim.api.nvim_set_hl(0, "GlanceFilePath", { default = true, link = "Directory" })
  vim.api.nvim_set_hl(0, "GlanceFileLine", { default = true, fg = "#FFB86C", bold = true })
  vim.api.nvim_set_hl(0, "GlanceJumpLine", { default = true, link = "Visual" })
  vim.api.nvim_set_hl(0, "GlanceSelected", { default = true, link = "Visual" })
  vim.api.nvim_set_hl(0, "GlanceQuestion", { default = true, link = "Statement" })
  vim.api.nvim_set_hl(0, "GlanceAnswer", { default = true, link = "Normal" })
  vim.api.nvim_set_hl(0, "GlanceError", { default = true, link = "DiagnosticError" })
  vim.api.nvim_set_hl(0, "GlanceProgress", { default = true, link = "Comment" })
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
    callback = function()
      if valid() then
        chat.resize(state.chat)
        render()
      end
    end,
  })
  vim.api.nvim_create_user_command("Glance", M.open, { desc = "Explore the symbol under the cursor" })
end

return M
