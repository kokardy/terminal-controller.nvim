local config = require("terminal_controller.config")
local remote = require("terminal_controller.remote")
local terminal = require("terminal_controller.terminal")

local M = {}

function M.setup(opts)
  local cfg = config.setup(opts)

  if cfg.keymaps ~= false and type(cfg.keymaps) == "table" then
    if type(cfg.keymaps.send) == "string" and cfg.keymaps.send ~= "" then
      vim.keymap.set("x", cfg.keymaps.send, function()
        M.send_selection({ submit = false })
      end, { desc = "Send selection to terminal (paste only)" })
    end

    if type(cfg.keymaps.send_submit) == "string" and cfg.keymaps.send_submit ~= "" then
      vim.keymap.set("x", cfg.keymaps.send_submit, function()
        M.send_selection({ submit = true })
      end, { desc = "Send selection to terminal and submit" })
    end

    if type(cfg.keymaps.remote) == "string" and cfg.keymaps.remote ~= "" then
      vim.keymap.set("n", cfg.keymaps.remote, function()
        M.start_remote()
      end, { desc = "Terminal Remote Control" })
    end

    if type(cfg.keymaps.select) == "string" and cfg.keymaps.select ~= "" then
      vim.keymap.set("n", cfg.keymaps.select, function()
        M.select_target()
      end, { desc = "Select target terminal" })
    end
  end
end

M.send_selection = terminal.send_selection
M.send_range = terminal.send_range
M.send_text = terminal.send_text
M.select_target = terminal.select_target
M.set_target = terminal.set_target
M.get_target = terminal.get_target
M.get_target_info = terminal.get_target_info
M.clear_target = terminal.clear_target
M.statusline = terminal.statusline
M.start_remote = remote.start_remote
M.close_remote = remote.close_remote

return M
