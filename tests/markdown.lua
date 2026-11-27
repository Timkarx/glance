vim.opt.runtimepath:append(vim.fn.getcwd())
local markdown = require("glance.markdown")
local source = "# Heading\n\n- **bold** and `code`\n```lua\n  local x = 1\n```\n> quoted"
local rendered = markdown.render(source, "  │ ", 28)
local text = {}
local kinds = {}
for _, line in ipairs(rendered) do
  text[#text + 1] = line.text
  kinds[line.kind] = true
  assert(vim.fn.strdisplaywidth(line.text) <= 28)
end
assert(kinds.heading and kinds.list and kinds.code and kinds.fence and kinds.quote and kinds.blank)
assert(table.concat(text, "\n"):find("│ • bold and code", 1, true))
assert(table.concat(text, "\n"):find("│   local x = 1", 1, true))
local marks
for _, line in ipairs(rendered) do
  if line.kind == "list" then marks = line.marks; break end
end
assert(#marks == 2 and marks[1].group == "GlanceMarkdownStrong"
  and marks[2].group == "GlanceMarkdownInlineCode", vim.inspect({ rendered = rendered, marks = marks }))
local bold = markdown.render("** something very long in bold **", "", 12)
assert(#bold > 1)
for _, line in ipairs(bold) do
  assert(vim.fn.strdisplaywidth(line.text) <= 12)
end
local bold_mark = false
for _, line in ipairs(bold) do
  for _, mark in ipairs(line.marks) do
    if mark.group == "GlanceMarkdownStrong" then bold_mark = true end
  end
end
assert(bold_mark)
print("glance markdown test passed")
