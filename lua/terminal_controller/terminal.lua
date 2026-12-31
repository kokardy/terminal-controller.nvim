local config = require("terminal_controller.config")

local M = {}

function M.is_alive_terminal(buf)
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return false
  end
  if vim.bo[buf].buftype ~= "terminal" then
    return false
  end
  local chan = vim.bo[buf].channel
  return chan ~= nil and chan > 0 and vim.fn.jobwait({ chan }, 0)[1] == -1
end

function M.is_priority_terminal(buf)
  local patterns = config.get().priority_patterns or {}
  local name = vim.api.nvim_buf_get_name(buf)
  for _, pat in ipairs(patterns) do
    if name:match(pat) ~= nil then
      return true
    end
  end
  return false
end

function M.collect_visible_terminals()
  local visible_priority, visible_other = {}, {}
  local seen = {}

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if not seen[buf] and M.is_alive_terminal(buf) then
      seen[buf] = true
      if M.is_priority_terminal(buf) then
        table.insert(visible_priority, buf)
      else
        table.insert(visible_other, buf)
      end
    end
  end

  return visible_priority, visible_other, seen
end

function M.find_target_terminals(opts)
  opts = opts or {}
  local visible_priority, visible_other, seen = M.collect_visible_terminals()

  if #visible_priority > 0 then
    return visible_priority
  end
  if #visible_other > 0 then
    return visible_other
  end
  if opts.visible_only then
    return {}
  end

  local hidden_priority, hidden_other = {}, {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if not seen[buf] and M.is_alive_terminal(buf) then
      if M.is_priority_terminal(buf) then
        table.insert(hidden_priority, buf)
      else
        table.insert(hidden_other, buf)
      end
    end
  end

  if #hidden_priority > 0 then
    return hidden_priority
  end
  return hidden_other
end

function M.find_all_visible_terminals()
  local visible_priority, visible_other = M.collect_visible_terminals()
  local all = {}
  for _, buf in ipairs(visible_priority) do
    table.insert(all, buf)
  end
  for _, buf in ipairs(visible_other) do
    table.insert(all, buf)
  end
  return all
end

function M.find_target_win(buf)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      return win
    end
  end
  return nil
end

function M.format_terminal_item(buf)
  return string.format("[%d] %s", buf, vim.api.nvim_buf_get_name(buf))
end

function M.short_terminal_name(buf)
  local full = vim.api.nvim_buf_get_name(buf)
  local name = full:match(":([^:]+)$") or full
  if name == "" then
    name = "terminal"
  end
  if #name > 40 then
    name = name:sub(1, 37) .. "..."
  end
  return name
end

function M.send_raw_to_buf(buf, seq)
  if not M.is_alive_terminal(buf) then
    return false
  end
  local ok = pcall(vim.api.nvim_chan_send, vim.bo[buf].channel, seq)
  return ok
end

function M.is_canonical_pty(chan)
  local ok, info = pcall(vim.api.nvim_get_chan_info, chan)
  if not ok or not info or not info.pty or info.pty == "" then
    return false
  end
  if vim.fn.executable("stty") ~= 1 then
    return false
  end
  local flag = (vim.fn.has("mac") == 1 or vim.fn.has("bsd") == 1) and "-f" or "-F"
  local sys_ok, res = pcall(function()
    return vim.system({ "stty", "-a", flag, info.pty }, { text = true }):wait(200)
  end)
  if not sys_ok or not res or res.code ~= 0 or type(res.stdout) ~= "string" then
    return false
  end
  return (" " .. res.stdout .. " "):find("%sicanon%s") ~= nil
end

local function send_auto_bracketed_paste(buf, chan, text)
  if M.is_canonical_pty(chan) then
    vim.api.nvim_chan_send(chan, text)
    return
  end

  local orig_paste = vim.paste
  local sent = false
  vim.paste = function()
    vim.api.nvim_chan_send(chan, text)
    sent = true
    return true
  end
  pcall(vim.api.nvim_buf_call, buf, function()
    vim.api.nvim_paste("", false, -1)
  end)
  vim.paste = orig_paste
  if not sent then
    vim.api.nvim_chan_send(chan, text)
  end
end

function M.send_text_to_buf(buf, text, submit, opts)
  opts = opts or {}
  local send_cfg = config.get().send
  local bp_mode = opts.bracketed_paste
  if bp_mode == nil then
    bp_mode = send_cfg.bracketed_paste
  end
  local chan = vim.bo[buf].channel
  if bp_mode == true then
    vim.api.nvim_chan_send(chan, "\27[200~" .. text .. "\27[201~")
  elseif bp_mode == false then
    vim.api.nvim_chan_send(chan, text)
  else
    send_auto_bracketed_paste(buf, chan, text)
  end
  if submit then
    local delay = send_cfg.submit_delay_ms or 0
    if delay > 0 then
      vim.defer_fn(function()
        if M.is_alive_terminal(buf) then
          vim.api.nvim_chan_send(chan, "\r")
        end
      end, delay)
    else
      if M.is_alive_terminal(buf) then
        vim.api.nvim_chan_send(chan, "\r")
      end
    end
  end
end

function M.send_text(text, opts)
  opts = opts or {}
  if text == nil or text == "" then
    return
  end

  if opts.buf ~= nil then
    if not M.is_alive_terminal(opts.buf) then
      vim.notify("Target terminal has exited", vim.log.levels.WARN)
      return
    end
    M.send_text_to_buf(opts.buf, text, opts.submit, opts)
    return
  end

  local targets = M.find_target_terminals()
  if #targets == 0 then
    vim.notify("No active terminal buffer found", vim.log.levels.WARN)
    return
  elseif #targets == 1 then
    M.send_text_to_buf(targets[1], text, opts.submit, opts)
  else
    vim.ui.select(targets, {
      prompt = "Select target terminal:",
      format_item = M.format_terminal_item,
    }, function(choice)
      if choice then
        M.send_text_to_buf(choice, text, opts.submit, opts)
      end
    end)
  end
end

function M.send_selection(opts)
  opts = opts or {}
  local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = vim.fn.mode() })
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "nx", false)
  M.send_text(table.concat(lines, "\n"), opts)
end

function M.send_range(line1, line2, opts)
  opts = opts or {}
  local lines = vim.api.nvim_buf_get_lines(0, line1 - 1, line2, false)
  M.send_text(table.concat(lines, "\n"), opts)
end

return M
