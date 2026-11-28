# glance.nvim

Explore the symbol under the cursor in a split: functions, methods, classes, variables, constants, keywords, cross-file references, calls, and on-demand AI summaries.

## Requirements

- Neovim 0.10+ with a Tree-sitter parser for the language
- For rich conversation formatting: `render-markdown.nvim` and its `markdown` / `markdown_inline` Tree-sitter parsers (optional; plain Markdown still works without them)
- An attached LSP server with **definition**, **references**, and/or **call hierarchy** support for semantic cross-file relationships
- OpenCode V2 with a configured text model, Node.js 20+, and the Glance OpenCode server plugin

## Install

```lua
-- lazy.nvim
{ dir = vim.fn.expand("~/projects/glance"),
  dependencies = {
    "MunifTanjim/nui.nvim", -- optional layout helper; built-in splits work too
    {
      "MeanderingProgrammer/render-markdown.nvim",
      dependencies = { "nvim-treesitter/nvim-treesitter" },
      opts = {},
    },
  },
  config = function()
  require("glance").setup({
    width = 52, max_depth = 3, max_results = 30,
    -- Optional: select a configured model rather than OpenCode's default.
    -- model = "openai/gpt-6-sol",
  })
  vim.keymap.set("n", "<leader>gg", "<cmd>Glance<cr>")
end }
```

Install the OpenCode plugin's JavaScript dependencies from the checkout:

```sh
cd ~/projects/glance/opencode-plugin
bun install --frozen-lockfile
```

Add the plugin directory to `~/.config/opencode/opencode.jsonc` so it loads **in every repository** where Glance is used (merge the `plugins` entry with your existing configuration):

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "plugins": ["/absolute/path/to/glance/opencode-plugin"]
}
```

The checkout's `opencode.jsonc` loads the plugin when developing Glance itself; it does **not** install it globally. OpenCode loads configuration changes without a restart. This Neovim install uses the local checkout; no GitHub repository is needed.

## Use

Place the cursor on a symbol or keyword and run `:Glance`. Identifier uses resolve to their definitions through LSP where supported; other constructs use Tree-sitter. Rows use labels such as `function`, `method`, `variable`, `use`, and `file` instead of generic bullet symbols. Tree-sitter identifies local declarations; LSP supplies call-hierarchy symbol kinds when available, and unknown call kinds are labeled `call` rather than guessed. The tree opens relevant sections automatically: nested functions/types, unique `references (N)`, `calls (N)` (cyan), and `called by (N)` (orange). Local variable declarations are shown when selected directly, not expanded beneath every function. Branches follow only their own direction; dependencies can be visited but are not recursively expanded. Empty sections are omitted. There are no collapse controls. `max_depth` and `max_results` limit how far and how many entries the graph loads.

The sidebar has two partitions. The top shows the view type and position (for example, `Glance • Walkthrough 2/3`), with the specific title or symbol below. The bottom is a continuous Markdown chat. Ask normally: OpenCode can choose one or more Glance tools when a visual aid is useful. Views appear when the turn completes; `[` and `]` switch views without leaving the chat session. A prose-only answer keeps the selected view in place. Completed tool views are rebuilt against current sources when a saved session is attached.

| OpenCode tool | Top-pane view |
| --- | --- |
| `glance_show_call_tree` | Callers or callees from the attached language server, bounded by the requested depth and Glance limits. |
| `glance_show_locations` | Identifiers grouped by file, with indented descriptions underneath, followed by source ranges and excerpts. |
| `glance_show_walkthrough` | Numbered identifiers with indented descriptions underneath, followed by the execution environment (Browser, Server, Lambda, Other or Unknown) and linked source range. |

Click or press `<CR>` on any line of an entry to preview its inclusive source range. The whole entry stays selected even when it wraps. Select it again to focus the source at the start of the operation. Older saved links without a range still preview one line.
| `glance_show_diagram` | Components with labeled arrows to their destinations; linked nodes and destinations are navigable. |
| `glance_show_type_layout` | Fields from supported Tree-sitter declarations. In byte mode, an attached clangd supplies the size, alignment, offsets and padding it reports for the configured target. Without that metadata Glance shows source fields and marks the compiler layout unavailable. |

Run `:Glance` without a symbol to open project chat directly. The empty top pane reads `Glance` until there is a view. On a symbol, `:Glance` opens the editor-backed tree without making a model request. Opening another symbol in the same repository adds a view to the current session.

Use `a` on a symbol or linked row for **Ask about _symbol_ · _path:line_**, or `i` / `a` in chat for **Ask project · _repo_**. Both use the same composer and conversation. A scoped question sends the selected source context; a project question sends no selection. The transcript labels the scope of each new turn. Select a linked view row and press `<CR>` to preview its source. Files never open automatically.

| Key | Action |
| --- | --- |
| `<CR>` | Jump to the selected call/use site (or the symbol itself when no use site exists) |
| `d` | Jump to the selected definition |
| `s` | Summarize the selected construct with OpenCode; retry after errors |
| `a` | Ask a question about the selected construct; ask again for a follow-up |
| `v` / `<Tab>` | Focus the Markdown conversation pane (`<Tab>` there returns to the tree) |
| `i` / `a` (chat pane) | Focus the composer. `<CR>` sends; `<Shift-Enter>` or `<C-j>` inserts a newline in insert mode. The input grows as text wraps, up to the available space. Normal-mode `<Tab>` or `<Esc>` returns to the transcript with the draft intact. |
| `R` | Toggle model-provided reasoning in the conversation, when the model emits it |
| `S` | Open the session popup (`a` / `<CR>` attach, `d` delete, `n` new, `A` attach ID, `q` close) |
| `[` / `]` | Switch between editor-backed trees and tool-generated views |
| `q` / `<Esc>` | Close both Glance panes |

Call and reference nodes show the definition's file and line, then `←` and the use site's file and line, followed by source context. Both navigation keys go to the exact reported line and highlight it. LSP call hierarchies and references depend on the language server and may omit dynamic uses; keywords without a semantic definition show their local source context. Customize colors by overriding `GlanceDefinition`, `GlanceCall`, `GlanceSection`, `GlanceOutgoing`, `GlanceIncoming`, `GlanceFilePath`, `GlanceFileLine`, `GlanceLocation`, and `GlanceJumpLine`.

The bottom pane shows a continuous transcript with highlighted **You** and **Assistant** labels for live and restored turns. Answers wrap to the pane width and retain their original Markdown; `render-markdown.nvim` can style them when installed. The multiline composer sits below the transcript when there is room and opens as a compact floating prompt in short windows. Press `a` on a symbol or call node to ask about that construct; follow-ups share the same OpenCode session. Failed symbol questions can be retried with `a`.

Replies stream in place. Progress and the latest tool activity appear in the chat window header. Scroll up to read earlier turns without being pulled back; return to the bottom (`G`) to follow again. Press `R` in the tree to hide or show model-provided reasoning. Project answers stream as Markdown. If streaming is unavailable, the spinner remains until the final reply or an error.

## OpenCode access

Glance starts a persistent Node helper using `@opencode/client`. It discovers or starts the shared OpenCode service and authenticates using OpenCode's supported client library. Neovim communicates with the helper via private stdin/stdout JSON messages, **not an extra HTTP server**. The helper sends requests to the Glance server plugin's RPC methods at the repository location where Glance was opened. The plugin owns session management, prompt instructions, and file context; the Neovim plugin owns the UI and Tree-sitter/LSP verification.

On the first AI request, the plugin creates a repository-scoped OpenCode session allowing **read, glob, and the five Glance view tools**. The previous exact read-only policy is upgraded when an existing Glance session is attached. Edits, shell commands, subagents, reads of `.env` files and access outside the project remain denied. The plugin attaches Glance-specific instructions; the helper confirms that the new session is archived before returning it. This is a tool-permission boundary, not an operating-system sandbox; trusted OpenCode plugins and project configuration still load normally.

The plugin stores a repository-scoped session index in OpenCode plugin storage. If there are saved sessions for this repository, a floating session list opens with the current session highlighted; press `S` to reopen it. Move with `j`/`k` (or search with `/`), press `a` or `<CR>` to attach a session and restore its full saved message history (including turns before compaction) in the bottom chat. Attaching the current session again refreshes its history; loading and errors are shown in the chat. Press `n` for a new session or `A` to attach an older Glance session by ID. Press `d` on a saved session and type `DELETE` to **permanently delete the underlying OpenCode session and its chat history**, not just remove it from Glance's index. New sessions use OpenCode's automatic title generation after their first message instead of a fixed generic title; existing titles are left unchanged. The previous Neovim JSON index at `stdpath("data")/glance/sessions.json` is read for migration and cleaned when a session is deleted. Switching sessions replaces the visible chat with that session's history. The plugin verifies location and exact read-only permissions before attaching or deleting.

For an unchanged saved file, Glance sends only the selected path, position and question; the plugin attaches the file URI and lets the agent read other repository files if needed. A modified buffer sends a bounded source snapshot instead, so unsaved changes are not silently ignored. Source links from tools are checked against current repository files when Neovim builds a view. Requests may incur provider charges. No server URL, tokens, or credentials are stored by Glance.

Run `nvim --headless -u NONE -l tests/bridge.lua` from this checkout to check the installed server plugin and helper without making a model request.
