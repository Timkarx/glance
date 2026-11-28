vim.opt.runtimepath:append(vim.fn.getcwd())
vim.o.lines, vim.o.columns = 52, 90
local editor = vim.api.nvim_get_current_win()
vim.wo[editor].statusline = "%f %l,%c"
vim.cmd("botright 32vnew")
local tree = vim.api.nvim_get_current_win()
local ui = require("glance.chat")
local chat = ui.open(tree)
vim.api.nvim_win_set_height(chat.win, 14)
ui.resize(chat)
assert(chat.prompt_win and vim.api.nvim_win_get_config(chat.prompt_win).relative == "")
for _, win in ipairs({ tree, chat.win, chat.prompt_win }) do assert(vim.wo[win].statusline == " ") end
assert(vim.wo[editor].statusline == "%f %l,%c")
assert(vim.api.nvim_get_current_win() == tree)

local question
chat.on_prompt = function(text) question = text; return true end
-- Window-enter settings must not turn the composer into a horizontal scrolling line.
vim.api.nvim_create_autocmd("WinEnter", { buffer = chat.input, callback = function()
  vim.wo.wrap, vim.wo.linebreak = false, false
end })
ui.prompt(chat)
vim.api.nvim_feedkeys(vim.keycode("iFirst line<C-j>second line<CR>"), "xt", false)
assert(question == "First line\nsecond line", vim.inspect(question))
assert(vim.api.nvim_get_current_win() == chat.win)
assert(vim.api.nvim_buf_get_lines(chat.input, 0, -1, false)[1] == "")
vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, { string.rep("wrapped text ", 18) })
assert(vim.wait(500, function() return vim.api.nvim_win_get_height(chat.prompt_win) > 2 end))
vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, { "" })
assert(vim.wait(500, function() return vim.api.nvim_win_get_height(chat.prompt_win) == 2 end))

local function check_word_wrap()
  ui.prompt(chat)
  local win = chat.prompt_win
  local width = vim.api.nvim_win_get_width(win)
  local prefix = string.rep("x", width - 4) .. " "
  vim.api.nvim_feedkeys(vim.keycode("i" .. prefix .. "example<Esc>"), "xt", false)
  local header = vim.fn.getwininfo(win)[1].winbar
  assert(vim.wait(500, function() return vim.api.nvim_win_get_height(win) == 2 + header end))
  vim.cmd.redraw()
  local first = vim.fn.screenpos(win, 1, 1)
  local word = vim.fn.screenpos(win, 1, #prefix + 1)
  local last = vim.fn.screenpos(win, 1, #prefix + 7)
  assert(word.row == first.row + 1 and word.col == first.col and last.row == word.row)
  assert(vim.api.nvim_win_get_width(win) == width and vim.api.nvim_buf_line_count(chat.input) == 1)
  vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, { "" })
end
check_word_wrap()
vim.api.nvim_set_current_win(chat.win)

local turn = { question = question, answer = "Treat an eHub `nil` crash.\n\n", pending = true }
local function render() ui.render(chat, { turn }, false, "◐", "My session") end
turn.answer = turn.answer .. string.rep("A wrapped paragraph [source](plan.md#L187). ", 90)
render()
local function at_end()
  return vim.api.nvim_win_get_cursor(chat.win)[1] == vim.api.nvim_buf_line_count(chat.buf)
end
assert(at_end(), "new output should be followed")
vim.api.nvim_win_call(chat.win, function() vim.cmd("normal! ggzt") end)
local view = vim.api.nvim_win_call(chat.win, vim.fn.winsaveview)
turn.answer = turn.answer .. "\n\n```lua\n  return 42\n```"
render()
assert(vim.deep_equal(view, vim.api.nvim_win_call(chat.win, vim.fn.winsaveview)))
assert(table.concat(vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false), "\n"):find(turn.answer, 1, true))
vim.api.nvim_win_call(chat.win, function() vim.cmd("normal! Gzb") end)
turn.answer = turn.answer .. "\n\nLast paragraph."
render()
assert(at_end(), "following should resume at the bottom")

vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, { "draft" })
vim.api.nvim_win_set_height(chat.win, 4)
ui.resize(chat)
assert(not chat.prompt_win)
ui.prompt(chat)
assert(vim.api.nvim_win_get_config(chat.prompt_win).relative == "win")
assert(vim.api.nvim_get_current_line() == "draft")
vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, { "" })
check_word_wrap()
vim.api.nvim_buf_set_lines(chat.input, 0, -1, false, { "draft" })
chat.on_prompt = function() return false end
vim.api.nvim_feedkeys(vim.keycode("<C-s>"), "xt", false)
assert(vim.api.nvim_buf_get_lines(chat.input, 0, -1, false)[1] == "draft")
vim.api.nvim_win_set_height(chat.win, 14)
ui.resize(chat)
assert(chat.prompt_win and vim.api.nvim_win_get_config(chat.prompt_win).relative == "")
ui.close(chat)
assert(not vim.api.nvim_buf_is_valid(chat.input) and not vim.api.nvim_buf_is_valid(chat.buf))
print("glance chat test passed")
