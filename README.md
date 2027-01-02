# terminal-controller.nvim

Send visual selections and remotely control existing Neovim `:terminal` buffers without switching focus.

## Features

- **Works with existing visible terminals**: Targets active `:terminal` buffers visible in the current tab page (using `priority_patterns` such as `claude`, `agy`, `codex`, `opencode`, `aider`, `copilot` to prioritize candidates and initial selection without hiding other visible terminals).
- **Tab-local sticky target management**: Remembers the active target per tab page and shares it between Send and Remote control (`target.mode = "sticky"` by default), or switches to per-action selection (`target.mode = "prompt"`).
- **Rich target picker & statusline helper**: Displays active marker, buffer number, short name, window number, and terminal title / recent output preview in `vim.ui.select`, plus a zero-dependency `statusline()` helper for Neovim's built-in `'statusline'`.
- **Bracketed paste sending**: Auto-detects whether the target terminal is in bracketed paste mode and skips wrapping for canonical/password prompts (such as `sudo`, `ssh`, `read -s`, `getpass`) (`bracketed_paste = "auto"` by default), while safely wrapping multiline prompts and CLI Vim modes when bracketed paste is active.
  - Paste only (edit before submitting)
  - Paste and submit (delayed `<CR>`)
- **Terminal Remote Control mode**: Opens a compact floating key-guide window showing the target index/total (e.g., `Target: [12] claude (1/2)`) so you can send raw key sequences (arrows, `<CR>`, `<Space>`, `<Tab>`, `<S-Tab>`, `1`-`9`, `<Esc>`, `<C-c>`) and scroll the target terminal window (`j`/`k`, `<C-u>`/`<C-d>`, `<C-b>`/`<C-f>`, `gg`/`G`) while staying in your editing workflow.

## Demo

### Visual Send & Submit (`<Leader>s` / `<Leader>S`)

Select lines in Visual mode and paste them into the target terminal without leaving your editor (`<Leader>s` pastes only; `<Leader>S` pastes and submits).

![Visual Send and Submit demo](assets/demo-send.gif)

### Terminal Remote Control & Scroll (`<Leader>tr`)

Toggle the floating remote control window to navigate interactive prompts (`J`/`K`, `<Space>`, `<CR>`), scroll terminal output (`<C-u>`, `k`, `G`), and exit (`q`).

![Terminal Remote Control and Scroll demo](assets/demo-remote.gif)

### Multi-Terminal Target Switching & Statusline (`<Leader>ts` / `s`)

Share a tab-local sticky target between Send and Remote control, switch targets via `<Leader>ts` or `s` in Remote mode, and track the active target in `'statusline'`.

![Multi-Terminal Target Switching and Statusline demo](assets/demo-multi-terminal.gif)

> Demo GIFs are generated reproducibly with [VHS](https://github.com/charmbracelet/vhs) using `./demo/generate.sh` and an offline mock TUI (`demo/mock_ai_cli.py`).
> Prerequisites: `vhs`, `nvim` (>= 0.10.0), `python3`, `DejaVu Sans Mono` font, and optionally `ffmpeg` (for optimization when a GIF exceeds 1 MB).

## Requirements

- Neovim >= 0.10.0

## Installation

Using [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "kokardy/terminal-controller.nvim",
  opts = {},
}
```

## Configuration

Default options passed to `require("terminal_controller").setup(opts)`:

```lua
require("terminal_controller").setup({
  -- Lua patterns matched against terminal buffer names to prioritize targets
  priority_patterns = { "claude", "agy", "codex", "opencode", "aider", "copilot" },

  target = {
    -- "sticky" (tab-local active target shared by send/remote) or "prompt" (always ask when multiple)
    mode = "sticky",
    -- nil or fun(buf: number, info: table): string
    format_item = nil,
  },

  send = {
    -- "auto" (detect terminal/prompt mode), true (always wrap), or false (raw)
    bracketed_paste = "auto",
    -- Delay before sending <CR> when submitting (0 sends immediately)
    submit_delay_ms = 150,
  },

  backend = {
    -- "auto" / "tmux" (use tmux copy-mode when a tmux target resolves; falls back to Neovim scroll otherwise), or "nvim"
    mode = "auto",
    -- Optional hook: fun(ctx: table): boolean|nil (return true to mark scroll as handled)
    scroll_handler = nil,
    -- Optional hook called before sending raw keys or text: fun(ctx: table)
    before_send = nil,
    tmux = {
      -- Automatically exit tmux copy-mode before sending keys/text
      exit_copy_mode_on_send = true,
      -- Delay (ms) after exiting copy-mode before sending bytes
      exit_copy_mode_delay_ms = 20,
    },
  },

  remote = {
    title = " Terminal Remote ",
    border = "rounded",
    zindex = 200,
    -- string[] or fun(target_buf: number, short_name: string, context: { index: number|nil, total: number }): string[]
    guide_lines = nil,
    key_sequences = {
      { "K", "\27[A" },
      { "<Up>", "\27[A" },
      { "J", "\27[B" },
      { "<Down>", "\27[B" },
      { "l", "\27[C" },
      { "<Right>", "\27[C" },
      { "h", "\27[D" },
      { "<Left>", "\27[D" },
      { "<CR>", "\r" },
      { "<Space>", " " },
      { "<Tab>", "\t" },
      { "<S-Tab>", "\27[Z" },
      { "e", "\27" },
      { "<C-c>", "\3" },
      { "1", "1" },
      { "2", "2" },
      { "3", "3" },
      { "4", "4" },
      { "5", "5" },
      { "6", "6" },
      { "7", "7" },
      { "8", "8" },
      { "9", "9" },
    },
    scroll_actions = {
      -- RHS may be a normal-mode scroll string or fun(ctx: table)
      { "k", "<C-y>" },
      { "j", "<C-e>" },
      { "<C-u>", "<C-u>" },
      { "<C-d>", "<C-d>" },
      { "<C-b>", "<C-b>" },
      { "<PageUp>", "<C-b>" },
      { "<C-f>", "<C-f>" },
      { "<PageDown>", "<C-f>" },
      { "<C-y>", "<C-y>" },
      { "<C-e>", "<C-e>" },
      { "G", "Gzb" },
      { "gg", "gg" },
    },
    close_keys = { "q", "<Esc>" },
    switch_key = "s",
    nop_keys = {
      "i", "I", "a", "A", "o", "O",
      "c", "C", "d", "D", "x", "X",
      "p", "P", "u", "r", "R",
      "v", "V", "<C-v>", ":", "/",
    },
  },

  -- Set to false to disable all default keymaps, or set individual entries to false
  keymaps = {
    send = "<Leader>s",
    send_submit = "<Leader>S",
    remote = "<Leader>tr",
    select = "<Leader>ts",
  },
})
```

## Commands

| Command | Range | Description |
| --- | --- | --- |
| `:TerminalControllerSend` | Yes | Send lines to terminal (paste only) |
| `:TerminalControllerSendSubmit` | Yes | Send lines to terminal and submit |
| `:TerminalControllerRemote` | No | Toggle terminal remote control mode |
| `:TerminalControllerSelect` | No | Open target terminal picker (with `!`, set the current terminal immediately) |

## Lua API

- `require("terminal_controller").setup(opts)` — Configure options and register keymaps.
- `require("terminal_controller").send_selection(opts)` — Send the current visual selection (`opts.submit`, `opts.buf`, `opts.bracketed_paste`).
- `require("terminal_controller").send_range(line1, line2, opts)` — Send a line range from the current buffer (`opts.submit`, `opts.buf`, `opts.bracketed_paste`).
- `require("terminal_controller").send_text(text, opts)` — Send arbitrary text (`opts.submit`, `opts.buf`, `opts.bracketed_paste`).
- `require("terminal_controller").select_target(opts)` — Select and store the active target terminal for the current tab page.
- `require("terminal_controller").set_target(buf, opts)` — Set the active target terminal (`buf` defaults to the current buffer).
- `require("terminal_controller").get_target(tabpage)` — Return the active visible target buffer number, or `nil`.
- `require("terminal_controller").get_target_info(tabpage)` — Return `{ buf, short_name, win, winnr, index, total, is_priority }`, or `nil`.
- `require("terminal_controller").clear_target(tabpage, opts)` — Clear the stored active target for the tab page.
- `require("terminal_controller").statusline(tabpage)` — Return a formatted string (e.g., `[TC: 12 claude (1/2)]`) for Neovim's built-in `'statusline'`, or `""` when unset.
- `require("terminal_controller").start_remote()` — Toggle terminal remote control mode.
- `require("terminal_controller").close_remote(restore_focus)` — Close the remote control window.

## Statusline Integration

No external statusline plugin is required. Embed `statusline()` directly in Neovim's built-in `'statusline'`:

```lua
-- If you already have a custom statusline:
vim.o.statusline = vim.o.statusline .. " %{v:lua.require('terminal_controller').statusline()}"

-- If 'statusline' is empty (Neovim default), keep standard items explicitly:
vim.o.statusline = "%f %h%m%r%=%{v:lua.require('terminal_controller').statusline()} %-14.(%l,%c%V%) %P"
```

Whenever the active target is set, switched, or cleared, the plugin triggers `redrawstatus` and emits the `User` autocmd `TerminalControllerTargetChanged` with `ev.data = { tabpage, buf, prev_buf }`.

## tmux Backend & Scroll Hooks

When a target terminal buffer is attached to a tmux session (with `backend.mode` set to `"auto"` or `"tmux"`), remote control routes scroll actions to tmux copy-mode (`copy-mode -e` + `send-keys -X`) instead of Neovim's terminal scrollback, and displays `[tmux]` in the default remote guide header.

- **Target detection priority**:
  1. Buffer-local variables `vim.b.tmux_target` (required, non-empty string) and optional `vim.b.tmux_socket` (string).
  2. Fallback parsing of `:terminal` buffer names matching `tmux [-L <socket>] attach-session|attach|a -t <target>` (including `env -u TMUX tmux ...` wrappers).
- **Copy-mode lifecycle**:
  - Closing the remote window (`q` / `<Esc>`) preserves tmux copy-mode so your scroll position stays intact.
  - Sending text always checks `#{pane_in_mode}` and exits copy-mode before sending bytes when `backend.tmux.exit_copy_mode_on_send` is `true` (waiting `exit_copy_mode_delay_ms` milliseconds after cancelling).
  - Sending raw remote keys checks copy-mode only when flagged (e.g., after upward scrolling or reopening remote control) to avoid spawning `tmux` on every key press.
- **Scroll precedence**:
  1. Function RHS in `remote.scroll_actions` (`rhs(ctx)`).
  2. `backend.scroll_handler(ctx)` (falls through unless it returns `true`).
  3. Built-in tmux copy-mode backend (when `backend.mode ~= "nvim"` and a tmux target resolves).
  4. Neovim terminal normal-mode scroll fallback.
- **Exact session targets**: Exact session targets such as `=my-session` are automatically normalized to `=my-session:` when passed to tmux pane-targeting commands (`if-shell`, `copy-mode`, `send-keys`, `display-message`).

## Remote Control Default Keys

| Key | Action |
| --- | --- |
| `<Up>`, `<Down>`, `<Left>`, `<Right>`, `h`, `l`, `J`, `K` | Send arrow keys (`J`: Down, `K`: Up) |
| `<CR>` | Confirm (Enter) |
| `<Space>` | Toggle checkbox / select (Space) |
| `1`-`9` | Send digit keys |
| `<Tab>`, `<S-Tab>` | Cycle choices |
| `e` | Send `<Esc>` |
| `<C-c>` | Send interrupt (`Ctrl-C`) |
| `j` / `k`, `<C-e>` / `<C-y>` | Scroll target terminal 1 line down / up |
| `<C-u>` / `<C-d>` | Scroll half page up / down |
| `<C-b>` / `<C-f>`, `<PageUp>` / `<PageDown>` | Scroll full page up / down |
| `gg` / `G` | Jump to top / bottom |
| `s` | Switch target terminal |
| `q`, `<Esc>` | Close remote control window |

## License

MIT
