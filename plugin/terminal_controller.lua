if vim.g.loaded_terminal_controller then
  return
end
vim.g.loaded_terminal_controller = 1

vim.api.nvim_create_user_command("TerminalControllerSend", function(cmd)
  require("terminal_controller").send_range(cmd.line1, cmd.line2, { submit = false })
end, {
  range = true,
  desc = "Send lines to terminal (paste only)",
})

vim.api.nvim_create_user_command("TerminalControllerSendSubmit", function(cmd)
  require("terminal_controller").send_range(cmd.line1, cmd.line2, { submit = true })
end, {
  range = true,
  desc = "Send lines to terminal and submit",
})

vim.api.nvim_create_user_command("TerminalControllerRemote", function()
  require("terminal_controller").start_remote()
end, {
  desc = "Toggle terminal remote control mode",
})
