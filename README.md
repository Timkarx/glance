# glance.nvim

Explore the symbol under the cursor in a split: functions, methods, classes, variables, constants, keywords, cross-file references, calls, and on-demand AI summaries.

## Requirements

- Neovim 0.10+ with a Tree-sitter parser for the language
- An attached LSP server with **definition**, **references**, and/or **call hierarchy** support for semantic cross-file relationships
- OpenCode V2 with a configured text model, Node.js 20+, and the Glance OpenCode server plugin

## Install

```lua
-- lazy.nvim
{ dir = vim.fn.expand("~/projects/glance"), config = function()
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

Run `:GlanceAsk` from any project buffer to ask a repo-wide question without selecting a symbol or requiring an LSP. Type in the rounded, bordered prompt beside the cursor; `<CR>` submits and `<Esc>` cancels. Answers appear in a **Questions** tree in the Glance sidebar, with a **Relevant files** list when OpenCode supplies valid locations. Select a file and press `<CR>` to open it at the cited line. Files never open automatically. Repeat `:GlanceAsk` for follow-ups in the same view; `[` and `]` switch between questions and any symbol or trace trees.

| Key | Action |
| --- | --- |
| `<CR>` | Jump to the selected call/use site (or the symbol itself when no use site exists) |
| `d` | Jump to the selected definition |
| `s` | Summarize the selected construct with OpenCode; retry after errors |
| `a` | Ask a question about the selected construct; ask again for a follow-up |
| `v` | Preview the selected AI answer or summary in a full Markdown window (`q` to return) |
| `t` | Ask OpenCode to propose a read-only, repo-aware call trace as a new tree |
| `S` | Pick a saved Glance AI session or start a new one |
| `[` / `]` | Switch between the LSP, Questions, History and AI trace trees |
| `q` / `<Esc>` | Close the split |

Call and reference nodes show the definition's file and line, then `←` and the use site's file and line, followed by source context. Both navigation keys go to the exact reported line and highlight it. LSP call hierarchies and references depend on the language server and may omit dynamic uses; keywords without a semantic definition show their local source context. Customize colors by overriding `GlanceDefinition`, `GlanceCall`, `GlanceSection`, `GlanceOutgoing`, `GlanceIncoming`, `GlanceLocation`, and `GlanceJumpLine`.

Summaries and question/answer threads wrap to the split width and reflow when you resize it. Inline answers render headings, lists, quotes, bold and inline code, and preserve fenced code indentation. Select an answer or summary line and press `v` to open its unmodified Markdown in a larger preview window; Markdown plugins configured for Markdown buffers can style that preview too. Press `a` on a symbol or call node to type a question; follow-ups share one OpenCode session, so the agent can read relevant files in the repo. Answers appear beneath their selected nodes. Failed questions can be retried with `a`.

`t` asks the agent to return a JSON call graph. You can ask for a method elsewhere in the selected class (for example, `run` while on `__init__`); Glance asks for its dispatch path and relevant downstream calls rather than just callers of the selected symbol. Glance accepts only existing function declarations inside the repository, creates an independent AI trace tree, and labels proposed connections **unverified** unless LSP call hierarchy confirms them. Indirect/dynamic dispatch may remain unverified even when the proposed path is useful. Invalid or out-of-repo paths are rejected. Multiple trees remain available in the same view via `[` and `]`; generating one never replaces the LSP tree. Purple nodes are AI-proposed; verified nodes use `GlanceVerified`. Customize `GlanceProposal` and `GlanceVerified` highlight groups to change these colors.

## OpenCode access

Glance starts a persistent Node helper using `@opencode/client`. It discovers or starts the shared OpenCode service and authenticates using OpenCode's supported client library. Neovim communicates with the helper via private stdin/stdout JSON messages, **not an extra HTTP server**. The helper sends requests to the Glance server plugin's RPC methods at the repository location where Glance was opened. The plugin owns session management, prompt instructions, and file context; the Neovim plugin owns the UI and Tree-sitter/LSP verification.

On the first AI request, the plugin creates an OpenCode session scoped to the current repository with session-level permissions: **read and glob allowed; all other tool actions denied**, including edits, shell commands, subagents, and access outside the project. Reads of `.env` files are denied. The plugin attaches Glance-specific instructions; the helper confirms that the new session is archived before returning it. This is a tool-permission boundary, not an operating-system sandbox; trusted OpenCode plugins and project configuration still load normally.

The plugin stores a repository-scoped session index in OpenCode plugin storage. If there are saved sessions for this repository, Glance shows a picker on opening; press `S` to switch later. Select **Attach existing OpenCode session ID…** to migrate an older Glance session. Previous replies appear in a separate **History** tree. The previous Neovim JSON index at `stdpath("data")/glance/sessions.json` is read for migration but never deleted. Switching clears AI output in the current view, not conversation history. The plugin verifies location and exact read-only permissions before reuse.

For an unchanged saved file, Glance sends only the selected path, position and question; the plugin attaches the file URI and lets the agent read other repository files if needed. A modified buffer sends a bounded source snapshot instead, so unsaved changes are not silently ignored. Repo-wide citations and proposed call traces are validated again in Neovim before navigation or LSP verification. Requests may incur provider charges. No server URL, tokens, or credentials are stored by Glance.

Run `nvim --headless -u NONE -l tests/bridge.lua` from this checkout to check the installed server plugin and helper without making a model request.
