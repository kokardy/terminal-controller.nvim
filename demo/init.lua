local init_file = debug.getinfo(1, "S").source:sub(2)
local demo_dir = vim.fn.fnamemodify(init_file, ":p:h")
local repo_root = vim.fn.fnamemodify(demo_dir, ":h")

vim.opt.runtimepath:prepend(repo_root)

vim.g.mapleader = " "
vim.o.termguicolors = true
vim.o.number = true
vim.o.laststatus = 3
vim.o.swapfile = false
vim.o.showcmd = false
vim.o.shortmess = vim.o.shortmess .. "I"
vim.o.signcolumn = "no"
vim.o.splitright = true
vim.o.splitbelow = true
vim.o.cmdheight = 1
vim.o.statusline = " %t %h%m%r%=%{v:lua.require('terminal_controller').statusline()} %-8.(%l,%c%) "

pcall(vim.cmd.colorscheme, "habamax")

local tc = require("terminal_controller")
local keyoverlay = dofile(demo_dir .. "/keyoverlay.lua")
tc.setup({ keymaps = false })
keyoverlay.setup()

vim.keymap.set("x", "<Leader>s", function()
  keyoverlay.show("<Leader>s", "Paste only")
  tc.send_selection({ submit = false })
end, { desc = "Send selection to terminal (paste only)" })

vim.keymap.set("x", "<Leader>S", function()
  keyoverlay.show("<Leader>S", "Send & Submit")
  tc.send_selection({ submit = true })
end, { desc = "Send selection to terminal and submit" })

vim.keymap.set("n", "<Leader>tr", function()
  keyoverlay.show("<Leader>tr", "Toggle Remote")
  tc.start_remote()
end, { desc = "Terminal Remote Control" })

vim.keymap.set("n", "<Leader>ts", function()
  keyoverlay.show("<Leader>ts", "Select Target")
  tc.select_target()
end, { desc = "Select target terminal" })

local term_seq = 0

local function open_demo_term(bin_name, mode, label)
  term_seq = term_seq + 1
  vim.cmd("enew")
  local buf = vim.api.nvim_get_current_buf()
  ---@diagnostic disable-next-line: deprecated
  local job_id = vim.fn.termopen({ demo_dir .. "/bin/" .. bin_name, "--mode", mode })
  if job_id <= 0 then
    vim.notify(string.format("Failed to start demo terminal: %s (%s)", bin_name, mode), vim.log.levels.ERROR)
    return buf
  end
  pcall(vim.api.nvim_buf_set_name, buf, string.format("term://demo//%d:%s", term_seq, label))
  vim.wo.number = false
  vim.wo.relativenumber = false
  vim.wo.signcolumn = "no"
  return buf
end

vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = function()
    local scenario = vim.env.DEMO_SCENARIO or "send"
    vim.cmd("edit " .. vim.fn.fnameescape(demo_dir .. "/sample.lua"))
    local edit_win = vim.api.nvim_get_current_win()

    if scenario == "multi" then
      vim.cmd("vsplit")
      local buf1 = open_demo_term("claude", "multi", "claude")
      vim.cmd("split")
      open_demo_term("agy", "multi", "agy")
      vim.api.nvim_set_current_win(edit_win)
      vim.defer_fn(function()
        tc.set_target(buf1, { silent = true })
      end, 250)
    elseif scenario == "remote" then
      vim.cmd("vsplit")
      local term_win = vim.api.nvim_get_current_win()
      open_demo_term("claude", "remote", "claude")
      vim.api.nvim_set_current_win(edit_win)
      vim.defer_fn(function()
        if vim.api.nvim_win_is_valid(term_win) then
          pcall(vim.api.nvim_win_call, term_win, function()
            vim.cmd.normal({ args = { "Gzb" }, bang = true })
          end)
        end
      end, 400)
    else
      vim.cmd("vsplit")
      open_demo_term("claude", "send", "claude")
      vim.api.nvim_set_current_win(edit_win)
    end
  end,
})
