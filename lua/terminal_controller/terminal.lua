local config = require("terminal_controller.config")
local tmux = require("terminal_controller.tmux")

local AUGROUP_NAME = "TerminalControllerTarget"
local PREVIEW_MAX_CHARS = 40
local PREVIEW_SCAN_LINES = 200

local tab_targets = {}
local autocmd_registered = false

local M = {}

local function resolve_tabpage(tabpage)
  if tabpage == nil or tabpage == 0 then
    return vim.api.nvim_get_current_tabpage()
  end
  return tabpage
end

local function target_mode()
  local target_cfg = config.get().target
  if type(target_cfg) == "table" and target_cfg.mode == "prompt" then
    return "prompt"
  end
  return "sticky"
end

local function ensure_tab_cleanup_autocmd()
  if autocmd_registered then
    return
  end
  autocmd_registered = true
  local group = vim.api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      local active_tabs = {}
      for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
        active_tabs[tp] = true
      end
      for tp in pairs(tab_targets) do
        if not active_tabs[tp] then
          tab_targets[tp] = nil
        end
      end
    end,
  })
end

local function emit_target_changed(tabpage, buf, prev_buf)
  if buf == prev_buf then
    return
  end
  pcall(vim.cmd.redrawstatus)
  pcall(vim.api.nvim_exec_autocmds, "User", {
    pattern = "TerminalControllerTargetChanged",
    modeline = false,
    data = {
      tabpage = tabpage,
      buf = buf,
      prev_buf = prev_buf,
    },
  })
end

local function normalize_and_truncate(text, max_chars)
  if type(text) ~= "string" then
    return nil
  end
  local normalized = vim.trim((text:gsub("%s+", " ")))
  if normalized == "" then
    return nil
  end
  max_chars = max_chars or PREVIEW_MAX_CHARS
  if vim.fn.strchars(normalized) > max_chars then
    return vim.fn.strcharpart(normalized, 0, max_chars - 3) .. "..."
  end
  return normalized
end

local function last_non_empty_line(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  local start_line = math.max(0, line_count - PREVIEW_SCAN_LINES)
  local lines = vim.api.nvim_buf_get_lines(buf, start_line, line_count, false)
  for i = #lines, 1, -1 do
    local normalized = normalize_and_truncate(lines[i], PREVIEW_MAX_CHARS)
    if normalized then
      return normalized
    end
  end
  return nil
end

local function is_default_terminal_title(title_norm, full_name, short_name)
  return not title_norm
      or title_norm == ""
      or title_norm == full_name
      or title_norm == short_name
      or title_norm:match("^term://") ~= nil
end

local function terminal_title(buf, short_name)
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local ok, raw_title = pcall(vim.api.nvim_buf_get_var, buf, "term_title")
  if not ok or type(raw_title) ~= "string" then
    return nil
  end
  local title_norm = vim.trim((raw_title:gsub("%s+", " ")))
  local full_name = vim.api.nvim_buf_get_name(buf)
  if is_default_terminal_title(title_norm, full_name, short_name) then
    return nil
  end
  return normalize_and_truncate(title_norm, PREVIEW_MAX_CHARS)
end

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

function M.collect_visible_terminals(tabpage)
  tabpage = resolve_tabpage(tabpage)
  if not vim.api.nvim_tabpage_is_valid(tabpage) then
    return {}, {}, {}
  end

  local visible_priority, visible_other = {}, {}
  local seen = {}

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tabpage)) do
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

function M.find_all_visible_terminals(tabpage)
  local visible_priority, visible_other = M.collect_visible_terminals(tabpage)
  local all = {}
  for _, buf in ipairs(visible_priority) do
    table.insert(all, buf)
  end
  for _, buf in ipairs(visible_other) do
    table.insert(all, buf)
  end
  return all
end

function M.find_target_terminals(opts)
  opts = opts or {}
  return M.find_all_visible_terminals(opts.tabpage)
end

function M.find_target_win(buf, tabpage)
  tabpage = resolve_tabpage(tabpage)
  if not vim.api.nvim_tabpage_is_valid(tabpage) then
    return nil
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tabpage)) do
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      return win
    end
  end
  return nil
end

function M.is_visible_alive_terminal(buf, tabpage)
  if buf == nil then
    return false
  end
  return M.is_alive_terminal(buf) and M.find_target_win(buf, tabpage) ~= nil
end

function M.get_target(tabpage)
  tabpage = resolve_tabpage(tabpage)
  local buf = tab_targets[tabpage]
  if buf and M.is_visible_alive_terminal(buf, tabpage) then
    return buf
  end
  return nil
end

function M.get_target_info(tabpage)
  tabpage = resolve_tabpage(tabpage)
  local buf = M.get_target(tabpage)
  if not buf then
    return nil
  end

  local all = M.find_all_visible_terminals(tabpage)
  local index = nil
  for i, b in ipairs(all) do
    if b == buf then
      index = i
      break
    end
  end

  local win = M.find_target_win(buf, tabpage)
  return {
    buf = buf,
    short_name = M.short_terminal_name(buf),
    win = win,
    winnr = win and vim.api.nvim_win_get_number(win) or nil,
    index = index,
    total = #all,
    is_priority = M.is_priority_terminal(buf),
  }
end

function M.statusline(tabpage)
  local info = M.get_target_info(tabpage)
  if not info then
    return ""
  end
  if info.total > 1 and info.index then
    return string.format("[TC: %d %s (%d/%d)]", info.buf, info.short_name, info.index, info.total)
  end
  return string.format("[TC: %d %s]", info.buf, info.short_name)
end

function M.set_target(buf, opts)
  opts = opts or {}
  local tabpage = resolve_tabpage(opts.tabpage)
  if buf == nil or buf == 0 then
    buf = vim.api.nvim_get_current_buf()
  end

  if not M.is_alive_terminal(buf) then
    if not opts.silent then
      vim.notify("Target must be an active terminal buffer", vim.log.levels.WARN)
    end
    return false
  end

  if not M.find_target_win(buf, tabpage) then
    if not opts.silent then
      vim.notify("Target terminal window is not visible in current tab", vim.log.levels.WARN)
    end
    return false
  end

  ensure_tab_cleanup_autocmd()
  local raw_prev = tab_targets[tabpage]
  local prev = (raw_prev and M.is_visible_alive_terminal(raw_prev, tabpage)) and raw_prev or nil
  tab_targets[tabpage] = buf
  emit_target_changed(tabpage, buf, prev)

  if not opts.silent then
    vim.notify(
      string.format("Target terminal set to [%d] %s", buf, M.short_terminal_name(buf)),
      vim.log.levels.INFO
    )
  end
  return true
end

function M.clear_target(tabpage, opts)
  opts = opts or {}
  tabpage = resolve_tabpage(tabpage)
  local raw_prev = tab_targets[tabpage]
  if raw_prev == nil then
    return false
  end

  local prev = M.is_visible_alive_terminal(raw_prev, tabpage) and raw_prev or nil
  tab_targets[tabpage] = nil
  emit_target_changed(tabpage, nil, prev)

  if not opts.silent then
    vim.notify("Target terminal cleared", vim.log.levels.INFO)
  end
  return true
end

function M.get_terminal_item_info(buf, tabpage)
  tabpage = resolve_tabpage(tabpage)
  local win = M.find_target_win(buf, tabpage)
  local winnr = win and vim.api.nvim_win_get_number(win) or nil
  local win_pos = nil
  if win and vim.api.nvim_win_is_valid(win) then
    local ok, pos = pcall(vim.api.nvim_win_get_position, win)
    if ok then
      win_pos = pos
    end
  end
  local short_name = M.short_terminal_name(buf)

  return {
    buf = buf,
    is_active = tab_targets[tabpage] == buf and M.is_visible_alive_terminal(buf, tabpage),
    is_priority = M.is_priority_terminal(buf),
    short_name = short_name,
    win = win,
    winnr = winnr,
    win_pos = win_pos,
    title = terminal_title(buf, short_name),
    last_line = last_non_empty_line(buf),
  }
end

function M.format_terminal_item(buf, opts)
  local info = M.get_terminal_item_info(buf, opts and opts.tabpage)
  local target_cfg = config.get().target
  if type(target_cfg) == "table" and type(target_cfg.format_item) == "function" then
    return target_cfg.format_item(buf, info)
  end

  local marker = info.is_active and "* " or "  "
  local label = string.format("%s[%d] %s", marker, buf, info.short_name)
  if info.winnr then
    label = string.format("%s (win#%d)", label, info.winnr)
  end

  local preview = info.title or info.last_line
  if preview then
    label = label .. " - " .. preview
  end
  return label
end

function M.resolve_target(opts, callback)
  opts = opts or {}
  local tabpage = resolve_tabpage(opts.tabpage)
  local mode = target_mode()
  local cleared_prev = false

  if mode ~= "prompt" then
    local stored = tab_targets[tabpage]
    if stored ~= nil then
      if M.is_visible_alive_terminal(stored, tabpage) then
        callback(stored)
        return
      end
      local was_alive = M.is_alive_terminal(stored)
      tab_targets[tabpage] = nil
      emit_target_changed(tabpage, nil, stored)
      cleared_prev = true
      if was_alive then
        vim.notify(
          string.format("Previous target terminal [%d] is no longer visible; target cleared", stored),
          vim.log.levels.INFO
        )
      else
        vim.notify(
          string.format("Previous target terminal [%d] has exited; target cleared", stored),
          vim.log.levels.INFO
        )
      end
    end
  end

  local visible_priority, visible_other = M.collect_visible_terminals(tabpage)
  local all = {}
  for _, buf in ipairs(visible_priority) do
    table.insert(all, buf)
  end
  for _, buf in ipairs(visible_other) do
    table.insert(all, buf)
  end

  if #all == 0 then
    vim.notify("No visible active terminal buffer found", vim.log.levels.WARN)
    return
  end

  if #all == 1 then
    if mode ~= "prompt" then
      M.set_target(all[1], { tabpage = tabpage, silent = not cleared_prev })
    end
    callback(all[1])
    return
  end

  if mode ~= "prompt" and #visible_priority == 1 then
    M.set_target(visible_priority[1], { tabpage = tabpage, silent = false })
    callback(visible_priority[1])
    return
  end

  vim.ui.select(all, {
    prompt = opts.prompt or "Select target terminal:",
    format_item = function(buf)
      return M.format_terminal_item(buf, { tabpage = tabpage })
    end,
  }, function(choice)
    if not choice then
      return
    end
    if not M.is_visible_alive_terminal(choice, tabpage) then
      vim.notify("Selected terminal is no longer visible or active", vim.log.levels.WARN)
      return
    end
    if mode ~= "prompt" then
      M.set_target(choice, { tabpage = tabpage, silent = false })
    end
    callback(choice)
  end)
end

function M.select_target(opts)
  opts = opts or {}
  local tabpage = resolve_tabpage(opts.tabpage)
  local all = M.find_all_visible_terminals(tabpage)

  if #all == 0 then
    if tab_targets[tabpage] ~= nil then
      tab_targets[tabpage] = nil
    end
    vim.notify("No visible active terminal buffer found", vim.log.levels.WARN)
    return
  end

  if #all == 1 then
    if M.set_target(all[1], { tabpage = tabpage, silent = opts.silent }) and type(opts.on_select) == "function" then
      opts.on_select(all[1])
    end
    return
  end

  vim.ui.select(all, {
    prompt = opts.prompt or "Select target terminal:",
    format_item = function(buf)
      return M.format_terminal_item(buf, { tabpage = tabpage })
    end,
  }, function(choice)
    if not choice then
      return
    end
    if not M.is_visible_alive_terminal(choice, tabpage) then
      vim.notify("Selected terminal is no longer visible or active", vim.log.levels.WARN)
      return
    end
    if M.set_target(choice, { tabpage = tabpage, silent = opts.silent }) and type(opts.on_select) == "function" then
      opts.on_select(choice)
    end
  end)
end

function M.short_terminal_name(buf)
  local full = vim.api.nvim_buf_get_name(buf)
  local name = full:match(":([^:]+)$") or full
  if name == "" then
    name = "terminal"
  end
  if vim.fn.strchars(name) > 40 then
    name = vim.fn.strcharpart(name, 0, 37) .. "..."
  end
  return name
end

---@param buf integer
---@param kind "raw"|"text"
---@param payload string
local function prepare_before_send(buf, kind, payload)
  local backend_cfg = config.get().backend
  if type(backend_cfg) ~= "table" then
    return
  end
  local mode = backend_cfg.mode or "auto"
  local tmux_target = (mode ~= "nvim") and tmux.resolve_target(buf) or nil
  if type(backend_cfg.before_send) == "function" then
    pcall(backend_cfg.before_send, {
      buf = buf,
      kind = kind,
      text = payload,
      tmux_target = tmux_target,
    })
    -- Re-resolve in case before_send updated vim.b.tmux_target / tmux_socket.
    tmux_target = (mode ~= "nvim") and tmux.resolve_target(buf) or nil
  end
  local tmux_cfg = type(backend_cfg.tmux) == "table" and backend_cfg.tmux or {}
  if mode ~= "nvim" and tmux_target ~= nil and tmux_cfg.exit_copy_mode_on_send ~= false then
    local exited = tmux.ensure_not_in_copy_mode(buf, {
      force = (kind == "text"),
      target_info = tmux_target,
    })
    if exited then
      local delay_ms = tmux_cfg.exit_copy_mode_delay_ms
      if delay_ms == nil then
        delay_ms = 20
      end
      if type(delay_ms) == "number" and delay_ms > 0 then
        vim.wait(delay_ms, function()
          return false
        end, math.max(1, math.min(10, delay_ms)))
      end
    end
  end
end

function M.send_raw_to_buf(buf, seq)
  if not M.is_alive_terminal(buf) then
    return false
  end
  prepare_before_send(buf, "raw", seq)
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

local function strip_ht_filter(tpf)
  if type(tpf) ~= "string" or tpf == "" then
    return tpf, false
  end
  local kept = {}
  local removed = false
  for _, flag in ipairs(vim.split(tpf, ",", { plain = true, trimempty = true })) do
    local trimmed = vim.trim(flag)
    if trimmed:upper() == "HT" then
      removed = true
    elseif trimmed ~= "" then
      table.insert(kept, trimmed)
    end
  end
  return table.concat(kept, ","), removed
end

local function send_auto_bracketed_paste(buf, chan, text)
  if M.is_canonical_pty(chan) then
    return pcall(vim.api.nvim_chan_send, chan, text)
  end

  if not M.is_alive_terminal(buf) then
    return false
  end

  local has_tpf, orig_tpf = pcall(function()
    return vim.o.termpastefilter
  end)
  local filtered_tpf, removed = nil, false
  if has_tpf then
    filtered_tpf, removed = strip_ht_filter(orig_tpf)
    if removed then
      pcall(function()
        vim.o.termpastefilter = filtered_tpf
      end)
    end
  end

  local lines = vim.split(text, "\n", { plain = true })
  local ok = pcall(vim.api.nvim_buf_call, buf, function()
    vim.api.nvim_put(lines, "c", false, true)
  end)

  if has_tpf and removed then
    pcall(function()
      vim.o.termpastefilter = orig_tpf
    end)
  end

  if not ok then
    return pcall(vim.api.nvim_chan_send, chan, text)
  end
  return true
end

function M.send_text_to_buf(buf, text, submit, opts)
  opts = opts or {}
  if not M.is_alive_terminal(buf) then
    return false
  end
  prepare_before_send(buf, "text", text)
  if not M.is_alive_terminal(buf) then
    return false
  end
  local send_cfg = config.get().send
  local bp_mode = opts.bracketed_paste
  if bp_mode == nil then
    bp_mode = send_cfg.bracketed_paste
  end
  local chan = vim.bo[buf].channel
  local ok = false
  if bp_mode == true then
    ok = pcall(vim.api.nvim_chan_send, chan, "\27[200~" .. text .. "\27[201~")
  elseif bp_mode == false then
    ok = pcall(vim.api.nvim_chan_send, chan, text)
  else
    ok = send_auto_bracketed_paste(buf, chan, text)
  end
  if submit then
    local delay = send_cfg.submit_delay_ms or 0
    if delay > 0 then
      vim.defer_fn(function()
        if M.is_alive_terminal(buf) then
          pcall(vim.api.nvim_chan_send, chan, "\r")
        end
      end, delay)
    else
      if M.is_alive_terminal(buf) then
        pcall(vim.api.nvim_chan_send, chan, "\r")
      end
    end
  end
  return ok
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

  M.resolve_target({ prompt = "Select target terminal:" }, function(target_buf)
    M.send_text_to_buf(target_buf, text, opts.submit, opts)
  end)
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
