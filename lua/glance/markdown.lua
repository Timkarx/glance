local M = {}

local function wrap_words(text, width)
  local result, current = {}, ""
  local function flush()
    if current ~= "" then result[#result + 1] = current; current = "" end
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

local function wrap_code(text, width)
  local result, current = {}, ""
  for index = 0, vim.fn.strchars(text) - 1 do
    local char = vim.fn.strcharpart(text, index, 1)
    if current ~= "" and vim.fn.strdisplaywidth(current .. char) > width then
      result[#result + 1] = current
      current = ""
    end
    current = current .. char
  end
  result[#result + 1] = current
  return result
end

-- Return display text and byte-indexed highlights for simple inline Markdown.
function M.inline(text)
  local output, marks, position, index = {}, {}, 0, 1
  while index <= #text do
    local marker, group
    if text:sub(index, index + 1) == "**" or text:sub(index, index + 1) == "__" then
      marker, group = text:sub(index, index + 1), "GlanceMarkdownStrong"
    elseif text:sub(index, index) == "`" then
      marker, group = "`", "GlanceMarkdownInlineCode"
    end
    local close = marker and text:find(marker, index + #marker, true)
    if close and close > index + #marker then
      local inner = text:sub(index + #marker, close - 1)
      output[#output + 1] = inner
      marks[#marks + 1] = { start = position, finish = position + #inner, group = group }
      position = position + #inner
      index = close + #marker
    else
      local char = text:sub(index, index)
      output[#output + 1] = char
      position, index = position + #char, index + 1
    end
  end
  return table.concat(output), marks
end

function M.render(text, prefix, width)
  local result, fence = {}, nil
  local function add(content, kind, marker, code)
    marker = marker or ""
    local available = math.max(1, width - vim.fn.strdisplaywidth(prefix .. marker))
    local segments = code and wrap_code(content, available) or wrap_words(content, available)
    for index, segment in ipairs(segments) do
      local lead = index == 1 and marker or string.rep(" ", vim.fn.strdisplaywidth(marker))
      local display, marks
      if code then display, marks = segment, {}
      else display, marks = M.inline(segment) end
      result[#result + 1] = {
        text = prefix .. lead .. display,
        kind = kind,
        marks = marks or {},
        start = #prefix + #lead,
      }
    end
  end
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    local trimmed = vim.trim(line)
    local delimiter = trimmed:match("^(```+)") or trimmed:match("^(~~~+)")
    if delimiter and (not fence or delimiter:sub(1, 1) == fence:sub(1, 1)) then
      add(trimmed, "fence", nil, true)
      if fence then fence = nil else fence = delimiter end
    elseif fence then
      add(line, "code", nil, true)
    elseif trimmed == "" then
      result[#result + 1] = { text = prefix:sub(1, -2), kind = "blank" }
    else
      local title = line:match("^%s*#+%s+(.+)$")
      local lead, bullet = line:match("^(%s*)([-*+])%s+")
      local ordered, number = line:match("^(%s*)(%d+[.)])%s+")
      local quote = line:match("^%s*>%s*(.*)$")
      if title then
        add(title, "heading")
      elseif bullet then
        add(line:sub(#lead + #bullet + 2), "list", lead .. "• ")
      elseif number then
        add(line:sub(#ordered + #number + 2), "list", ordered .. number .. " ")
      elseif quote then
        add(quote, "quote", "│ ")
      else
        add(line, "prose")
      end
    end
  end
  return result
end

return M
