# terminal-controller.nvim

Send visual selections and remotely control existing Neovim `:terminal` buffers without switching focus.

## Features

- **Works with existing terminals**: Automatically discovers running `:terminal` buffers (prioritizing visible AI CLI terminals such as `claude` / `agy` by default) instead of managing its own terminal lifecycle.
- **Bracketed paste sending**: Auto-detects whether the target terminal is in bracketed paste mode and skips wrapping for canonical/password prompts (such as `sudo`, `ssh`, `read -s`, `getpass`) (`bracketed_paste = "auto"` by default), while safely wrapping multiline prompts and CLI Vim modes when bracketed paste is active.
  - Paste only (edit before submitting)
  - Paste and submit (delayed `<CR>`)
- **Terminal Remote Control mode**: Opens a compact floating key-guide window so you can send raw key sequences (arrows, `<CR>`, `<Space>`, `<Tab>`, `<S-Tab>`, `1`-`9`, `<Esc>`, `<C-c>`) and scroll the target terminal window (`j`/`k`, `<C-u>`/`<C-d>`, `<C-b>`/`<C-f>`, `gg`/`G`) while staying in your editing workflow.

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
  priority_patterns = { "claude", "agy" },

  send = {
    -- "auto" (detect terminal/prompt mode), true (always wrap), or false (raw)
    bracketed_paste = "auto",
    -- Delay before sending <CR> when submitting (0 sends immediately)
    submit_delay_ms = 150,
  },

  remote = {
    title = " Terminal Remote ",
    border = "rounded",
    zindex = 200,
    -- string[] or fun(target_buf: number, short_name: string): string[]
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
  },
})
```

## Commands

| Command | Range | Description |
| --- | --- | --- |
| `:TerminalControllerSend` | Yes | Send lines to terminal (paste only) |
| `:TerminalControllerSendSubmit` | Yes | Send lines to terminal and submit |
| `:TerminalControllerRemote` | No | Toggle terminal remote control mode |

## Lua API

- `require("terminal_controller").setup(opts)` — Configure options and register keymaps.
- `require("terminal_controller").send_selection(opts)` — Send the current visual selection (`opts.submit`, `opts.buf`, `opts.bracketed_paste`).
- `require("terminal_controller").send_range(line1, line2, opts)` — Send a line range from the current buffer (`opts.submit`, `opts.buf`, `opts.bracketed_paste`).
- `require("terminal_controller").send_text(text, opts)` — Send arbitrary text (`opts.submit`, `opts.buf`, `opts.bracketed_paste`).
- `require("terminal_controller").start_remote()` — Toggle terminal remote control mode.
- `require("terminal_controller").close_remote(restore_focus)` — Close the remote control window.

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
