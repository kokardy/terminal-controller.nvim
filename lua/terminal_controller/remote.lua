local config = require("terminal_controller.config")
local terminal = require("terminal_controller.terminal")
local tmux = require("terminal_controller.tmux")

local AUGROUP_NAME = "TerminalControllerRemote"
local remote_state = nil

local M = {}

local function remote_win_layout(lines)
  local max_width = 0
  for _, line in ipairs(lines) do
    local w = vim.fn.strdisplaywidth(line)
    if w > max_width then
      max_width = w
    end
  end

  local width = math.min(max_width + 1, math.max(20, vim.o.columns - 4))
  local has_tabline = vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)
  local row = has_tabline and 1 or 0
  local col = math.max(0, vim.o.columns - 1)

  return {
    relative = "editor",
    anchor = "NE",
    row = row,
    col = col,
    width = width,
    height = #lines,
  }
end

local function build_guide_lines(target_buf, tabpage)
  local remote_cfg = config.get().remote
  local short_name = terminal.short_terminal_name(target_buf)
  local all = terminal.find_all_visible_terminals(tabpage)
  local index = nil
  for i, buf in ipairs(all) do
    if buf == target_buf then
      index = i
      break
    end
  end
  local context = { index = index, total = #all }
  local custom = remote_cfg.guide_lines
  if type(custom) == "function" then
    return custom(target_buf, short_name, context)
  elseif type(custom) == "table" then
    return vim.deepcopy(custom)
  end
  local backend_cfg = config.get().backend
  local is_tmux = type(backend_cfg) == "table"
      and backend_cfg.mode ~= "nvim"
      and tmux.resolve_target(target_buf) ~= nil
  local suffix = is_tmux and " [tmux]" or ""
  local header = (index and #all > 0)
      and string.format(" Target: [%d] %s (%d/%d)%s", target_buf, short_name, index, #all, suffix)
      or string.format(" Target: [%d] %s%s", target_buf, short_name, suffix)
  return {
    header,
    " Arrows/hl/JK:Move  Enter:Confirm  Space:Toggle  1-9:Num",
    " j/k,C-e/y:Line  C-u/d:Half  C-b/f:Page  G/gg:Bot/Top",
    " Tab/S-Tab:Cycle  e:Esc  C-c:Int  s:Switch  q/Esc:Quit",
  }
end

function M.close_remote(restore_focus)
  if not remote_state then
    return
  end
  local state = remote_state
  remote_state = nil

  pcall(vim.api.nvim_clear_autocmds, { group = AUGROUP_NAME })

  if state.win and vim.api.nvim_win_is_valid(state.win) then
    pcall(vim.api.nvim_win_close, state.win, true)
  end
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    pcall(vim.api.nvim_buf_delete, state.buf, { force = true })
  end
  if restore_focus and state.prev_win and vim.api.nvim_win_is_valid(state.prev_win) then
    pcall(vim.api.nvim_set_current_win, state.prev_win)
  end
end

local function send_remote_key(seq)
  if not remote_state then
    return
  end
  if not terminal.send_raw_to_buf(remote_state.target_buf, seq) then
    M.close_remote(true)
    vim.notify("Target terminal has exited", vim.log.levels.WARN)
  end
end

local function scroll_remote_target(lhs, rhs)
  if not remote_state then
    return
  end
  local target_buf = remote_state.target_buf
  if not vim.api.nvim_buf_is_valid(target_buf) then
    M.close_remote(true)
    vim.notify("Target terminal has exited", vim.log.levels.WARN)
    return
  end
  local tabpage = remote_state.tabpage
  local target_win = terminal.find_target_win(target_buf, tabpage)
  local backend_cfg = config.get().backend
  if type(backend_cfg) ~= "table" then
    backend_cfg = {}
  end
  local mode = backend_cfg.mode or "auto"
  local tmux_target = (mode ~= "nvim") and tmux.resolve_target(target_buf) or nil
  local action = type(rhs) == "string" and tmux.normalize_scroll_action(rhs) or nil
  local ctx = {
    buf = target_buf,
    win = target_win,
    tabpage = tabpage,
    key = lhs,
    cmd = type(rhs) == "string" and rhs or nil,
    action = action,
    tmux_target = tmux_target,
    backend = backend_cfg,
  }

  if type(rhs) == "function" then
    local ok, err = pcall(rhs, ctx)
    if not ok then
      vim.notify("scroll_actions callback failed: " .. tostring(err), vim.log.levels.WARN)
    end
    return
  end

  if type(rhs) ~= "string" then
    return
  end

  if type(backend_cfg.scroll_handler) == "function" then
    local ok, handled = pcall(backend_cfg.scroll_handler, ctx)
    if not ok then
      vim.notify("backend.scroll_handler failed: " .. tostring(handled), vim.log.levels.WARN)
    elseif handled == true then
      return
    end
  end

  if mode ~= "nvim" and tmux_target ~= nil and action ~= nil then
    if tmux.scroll(target_buf, action, { target_info = tmux_target }) then
      return
    end
  end

  if not target_win then
    vim.notify("Target terminal window is not visible", vim.log.levels.WARN)
    return
  end
  local keys = vim.api.nvim_replace_termcodes(rhs, true, false, true)
  pcall(vim.api.nvim_win_call, target_win, function()
    vim.cmd.normal({ args = { keys }, bang = true })
    if rhs == "<C-e>" and vim.fn.line("w$") >= vim.api.nvim_buf_line_count(0) then
      local view_after = vim.fn.winsaveview()
      vim.cmd.normal({ args = { "Gzb" }, bang = true })
      local bottom_view = vim.fn.winsaveview()
      local same_top = view_after.topline == bottom_view.topline
      local before_bottom = view_after.topline < bottom_view.topline
      if before_bottom or (same_top and (view_after.skipcol or 0) < (bottom_view.skipcol or 0)) then
        vim.fn.winrestview(view_after)
      end
    end
  end)
end

local function setup_remote_keymaps(guide_buf)
  local remote_cfg = config.get().remote
  local kopts = { buffer = guide_buf, nowait = true, silent = true }

  for _, mapping in ipairs(remote_cfg.key_sequences or {}) do
    local lhs, seq = mapping[1], mapping[2]
    vim.keymap.set("n", lhs, function()
      send_remote_key(seq)
    end, kopts)
  end

  for _, mapping in ipairs(remote_cfg.scroll_actions or {}) do
    local lhs, cmd = mapping[1], mapping[2]
    vim.keymap.set("n", lhs, function()
      scroll_remote_target(lhs, cmd)
    end, kopts)
  end

  for _, lhs in ipairs(remote_cfg.close_keys or {}) do
    vim.keymap.set("n", lhs, function()
      M.close_remote(true)
    end, kopts)
  end

  local switch_key = remote_cfg.switch_key
  if type(switch_key) == "string" and switch_key ~= "" then
    vim.keymap.set("n", switch_key, function()
      if not remote_state then
        return
      end
      local saved_tabpage = remote_state.tabpage
      local targets = terminal.find_all_visible_terminals(saved_tabpage)
      if #targets <= 1 then
        vim.notify("No other visible terminal buffers", vim.log.levels.INFO)
        return
      end

      local saved_prev_win = remote_state.prev_win
      local saved_target = remote_state.target_buf
      M.close_remote(true)

      vim.ui.select(targets, {
        prompt = "Select terminal to control:",
        format_item = function(buf)
          return terminal.format_terminal_item(buf, { tabpage = saved_tabpage })
        end,
      }, function(choice)
        if vim.api.nvim_get_current_tabpage() ~= saved_tabpage then
          vim.notify("Active tab changed before switching remote control", vim.log.levels.WARN)
          return
        end
        if choice then
          if not terminal.is_visible_alive_terminal(choice, saved_tabpage) then
            vim.notify("Selected terminal is no longer visible or active", vim.log.levels.WARN)
            return
          end
          local target_cfg = config.get().target
          local mode = (type(target_cfg) == "table" and target_cfg.mode) or "sticky"
          if mode ~= "prompt" and not terminal.set_target(choice, { tabpage = saved_tabpage, silent = false }) then
            return
          end
          M.open_remote(choice, saved_prev_win, saved_tabpage)
        elseif terminal.is_visible_alive_terminal(saved_target, saved_tabpage) then
          M.open_remote(saved_target, saved_prev_win, saved_tabpage)
        end
      end)
    end, kopts)
  end

  for _, lhs in ipairs(remote_cfg.nop_keys or {}) do
    vim.keymap.set("n", lhs, "<Nop>", kopts)
  end
end

function M.open_remote(target_buf, prev_win, tabpage)
  if remote_state then
    M.close_remote(false)
  end

  tabpage = (tabpage and vim.api.nvim_tabpage_is_valid(tabpage)) and tabpage or vim.api.nvim_get_current_tabpage()
  prev_win = (prev_win and vim.api.nvim_win_is_valid(prev_win)) and prev_win or vim.api.nvim_get_current_win()

  if not terminal.is_alive_terminal(target_buf) then
    vim.notify("Target terminal has exited", vim.log.levels.WARN)
    return
  end

  local backend_cfg = config.get().backend
  if type(backend_cfg) == "table" and backend_cfg.mode ~= "nvim" and tmux.resolve_target(target_buf) ~= nil then
    tmux.mark_check_needed(target_buf)
  end

  local remote_cfg = config.get().remote
  local lines = build_guide_lines(target_buf, tabpage)

  local guide_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[guide_buf].buftype = "nofile"
  vim.bo[guide_buf].bufhidden = "wipe"
  vim.bo[guide_buf].swapfile = false
  vim.bo[guide_buf].filetype = "terminal_controller_remote"
  vim.api.nvim_buf_set_lines(guide_buf, 0, -1, false, lines)
  vim.bo[guide_buf].modifiable = false
  vim.bo[guide_buf].readonly = true

  local win_opts = vim.tbl_extend("force", remote_win_layout(lines), {
    style = "minimal",
    border = remote_cfg.border,
    title = remote_cfg.title,
    title_pos = "center",
    zindex = remote_cfg.zindex,
  })
  local guide_win = vim.api.nvim_open_win(guide_buf, true, win_opts)
  vim.wo[guide_win].winblend = 0
  vim.wo[guide_win].cursorline = false
  vim.wo[guide_win].wrap = false

  remote_state = {
    win = guide_win,
    buf = guide_buf,
    target_buf = target_buf,
    prev_win = prev_win,
    tabpage = tabpage,
  }

  setup_remote_keymaps(guide_buf)

  local augroup = vim.api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
  vim.api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
    group = augroup,
    buffer = guide_buf,
    once = true,
    callback = function()
      M.close_remote(false)
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    callback = function()
      if remote_state and vim.api.nvim_win_is_valid(remote_state.win) and vim.api.nvim_buf_is_valid(remote_state.buf) then
        local cur_lines = vim.api.nvim_buf_get_lines(remote_state.buf, 0, -1, false)
        pcall(vim.api.nvim_win_set_config, remote_state.win, remote_win_layout(cur_lines))
      end
    end,
  })
end

function M.start_remote()
  if remote_state then
    M.close_remote(true)
    return
  end

  local prev_win = vim.api.nvim_get_current_win()
  local saved_tabpage = vim.api.nvim_get_current_tabpage()
  terminal.resolve_target({ prompt = "Select terminal to control:", tabpage = saved_tabpage }, function(choice)
    if vim.api.nvim_get_current_tabpage() ~= saved_tabpage then
      vim.notify("Active tab changed before opening remote control", vim.log.levels.WARN)
      return
    end
    M.open_remote(choice, prev_win, saved_tabpage)
  end)
end

return M
