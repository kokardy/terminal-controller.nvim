local M = {}

M.defaults = {
  priority_patterns = { "claude", "agy", "codex", "opencode", "aider", "copilot" },
  target = {
    mode = "sticky",
    format_item = nil,
  },
  send = {
    bracketed_paste = "auto",
    submit_delay_ms = 150,
  },
  backend = {
    mode = "auto", -- "auto" | "nvim" | "tmux"
    scroll_handler = nil,
    before_send = nil,
    tmux = {
      exit_copy_mode_on_send = true,
      exit_copy_mode_delay_ms = 20,
    },
  },
  remote = {
    title = " Terminal Remote ",
    border = "rounded",
    zindex = 200,
    guide_lines = nil,
    key_sequences = {
      { "K",       "\27[A" },
      { "<Up>",    "\27[A" },
      { "J",       "\27[B" },
      { "<Down>",  "\27[B" },
      { "l",       "\27[C" },
      { "<Right>", "\27[C" },
      { "h",       "\27[D" },
      { "<Left>",  "\27[D" },
      { "<CR>",    "\r" },
      { "<Space>", " " },
      { "<Tab>",   "\t" },
      { "<S-Tab>", "\27[Z" },
      { "e",       "\27" },
      { "<C-c>",   "\3" },
      { "1",       "1" },
      { "2",       "2" },
      { "3",       "3" },
      { "4",       "4" },
      { "5",       "5" },
      { "6",       "6" },
      { "7",       "7" },
      { "8",       "8" },
      { "9",       "9" },
    },
    scroll_actions = {
      { "k",          "<C-y>" },
      { "j",          "<C-e>" },
      { "<C-u>",      "<C-u>" },
      { "<C-d>",      "<C-d>" },
      { "<C-b>",      "<C-b>" },
      { "<PageUp>",   "<C-b>" },
      { "<C-f>",      "<C-f>" },
      { "<PageDown>", "<C-f>" },
      { "<C-y>",      "<C-y>" },
      { "<C-e>",      "<C-e>" },
      { "G",          "Gzb" },
      { "gg",         "gg" },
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
  keymaps = {
    send = "<Leader>s",
    send_submit = "<Leader>S",
    remote = "<Leader>tr",
    select = "<Leader>ts",
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  opts = opts or {}
  local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)

  if opts.priority_patterns ~= nil then
    merged.priority_patterns = vim.deepcopy(opts.priority_patterns)
  end

  if type(opts.target) == "table" and opts.target.format_item ~= nil then
    merged.target.format_item = opts.target.format_item
  end

  if type(opts.backend) == "table" then
    if opts.backend.scroll_handler ~= nil then
      merged.backend.scroll_handler = opts.backend.scroll_handler
    end
    if opts.backend.before_send ~= nil then
      merged.backend.before_send = opts.backend.before_send
    end
  end

  if type(opts.remote) == "table" then
    for _, field in ipairs({ "key_sequences", "scroll_actions", "close_keys", "nop_keys" }) do
      if opts.remote[field] ~= nil then
        merged.remote[field] = vim.deepcopy(opts.remote[field])
      end
    end
    if opts.remote.guide_lines ~= nil then
      if type(opts.remote.guide_lines) == "table" then
        merged.remote.guide_lines = vim.deepcopy(opts.remote.guide_lines)
      else
        merged.remote.guide_lines = opts.remote.guide_lines
      end
    end
  end

  if opts.keymaps == false then
    merged.keymaps = false
  end

  M.options = merged
  return M.options
end

function M.get()
  return M.options
end

return M
