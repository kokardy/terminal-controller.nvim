local M = {}

---@class TerminalControllerTmuxTarget
---@field socket string|nil
---@field target string

---@class TerminalControllerTmuxRunResult
---@field code integer
---@field stdout string
---@field stderr string

---@alias TerminalControllerTmuxRunner fun(args: string[], socket: string|nil): TerminalControllerTmuxRunResult

---@type table<integer, boolean>
local maybe_in_copy_mode = {}

---@type TerminalControllerTmuxRunner|nil
local custom_runner = nil

local SCROLL_ACTION_MAP = {
  ["<C-y>"] = "line_up",
  ["<C-e>"] = "line_down",
  ["<C-u>"] = "halfpage_up",
  ["<C-d>"] = "halfpage_down",
  ["<C-b>"] = "page_up",
  ["<PageUp>"] = "page_up",
  ["<C-f>"] = "page_down",
  ["<PageDown>"] = "page_down",
  ["gg"] = "top",
  ["Gzb"] = "bottom",
  ["G"] = "bottom",
}

local NORMALIZED_ACTIONS = {
  line_up = true,
  line_down = true,
  halfpage_up = true,
  halfpage_down = true,
  page_up = true,
  page_down = true,
  top = true,
  bottom = true,
}

local UPWARD_COMMANDS = {
  line_up = "scroll-up",
  halfpage_up = "halfpage-up",
  page_up = "page-up",
  top = "history-top",
}

local DOWNWARD_COMMANDS = {
  line_down = "scroll-down",
  halfpage_down = "halfpage-down",
  page_down = "page-down",
}

local SHELL_SEPARATORS = {
  [";"] = true,
  ["&&"] = true,
  ["||"] = true,
  ["|"] = true,
  ["&"] = true,
}

local TMUX_ATTACH_SUBCOMMANDS = {
  ["attach-session"] = true,
  attach = true,
  a = true,
}

local TMUX_GLOBAL_ARG_FLAGS = {
  ["-f"] = true,
}

local wipe_autocmd_registered = false

local function ensure_wipe_cleanup_autocmd()
  if wipe_autocmd_registered then
    return
  end
  wipe_autocmd_registered = true
  local group = vim.api.nvim_create_augroup("TerminalControllerTmux", { clear = true })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      maybe_in_copy_mode[ev.buf] = nil
    end,
  })
end

---@param str string
---@return string
local function tmux_quote(str)
  return "'" .. str:gsub("'", "'\\''") .. "'"
end

---@param target string
---@return string
local function to_pane_target(target)
  -- tmux attach-session accepts exact session target "=name", whereas pane-targeting
  -- commands (if-shell/copy-mode/send-keys/display-message) require "=name:".
  if target:sub(1, 1) == "=" and not target:find(":", 1, true) then
    return target .. ":"
  end
  return target
end

---@param cmdline string
---@return string[]
local function tokenize_command(cmdline)
  local tokens = {}
  local i = 1
  local len = #cmdline

  while i <= len do
    while i <= len and cmdline:sub(i, i):match("%s") do
      i = i + 1
    end
    if i > len then
      break
    end

    local ch = cmdline:sub(i, i)
    if ch == ";" then
      table.insert(tokens, ";")
      i = i + 1
    elseif ch == "&" and cmdline:sub(i + 1, i + 1) == "&" then
      table.insert(tokens, "&&")
      i = i + 2
    elseif ch == "&" then
      table.insert(tokens, "&")
      i = i + 1
    elseif ch == "|" and cmdline:sub(i + 1, i + 1) == "|" then
      table.insert(tokens, "||")
      i = i + 2
    elseif ch == "|" then
      table.insert(tokens, "|")
      i = i + 1
    else
      local buf = {}
      while i <= len do
        local c = cmdline:sub(i, i)
        if c:match("%s") or c == ";" or c == "|" or c == "&" then
          break
        elseif c == "'" then
          i = i + 1
          while i <= len and cmdline:sub(i, i) ~= "'" do
            table.insert(buf, cmdline:sub(i, i))
            i = i + 1
          end
          if i <= len then
            i = i + 1
          end
        elseif c == '"' then
          i = i + 1
          while i <= len and cmdline:sub(i, i) ~= '"' do
            local qc = cmdline:sub(i, i)
            if qc == "\\" and i < len then
              local next_c = cmdline:sub(i + 1, i + 1)
              if next_c == '"' or next_c == "\\" or next_c == "$" or next_c == "`" then
                table.insert(buf, next_c)
                i = i + 2
              else
                table.insert(buf, qc)
                i = i + 1
              end
            else
              table.insert(buf, qc)
              i = i + 1
            end
          end
          if i <= len then
            i = i + 1
          end
        elseif c == "\\" and i < len then
          table.insert(buf, cmdline:sub(i + 1, i + 1))
          i = i + 2
        else
          table.insert(buf, c)
          i = i + 1
        end
      end
      table.insert(tokens, table.concat(buf))
    end
  end

  return tokens
end

---@param name string
---@return TerminalControllerTmuxTarget|nil
local function parse_term_buf_name(name)
  local cmdline = name:match("^term://.-//%d+:(.*)$")
  if not cmdline or cmdline == "" then
    return nil
  end

  local tokens = tokenize_command(cmdline)
  local idx = 1

  while idx <= #tokens do
    local tok = tokens[idx]
    local base = tok:match("([^/]+)$") or tok
    if base == "env" then
      idx = idx + 1
      while idx <= #tokens do
        local etok = tokens[idx]
        if etok == "--" then
          idx = idx + 1
          break
        elseif etok == "-u" or etok == "-C" or etok == "-S" then
          idx = idx + 2
        elseif etok:match("^%-[a-zA-Z]") or etok:match("^%-%-") or etok:match("^[A-Za-z_][A-Za-z0-9_]*=") then
          idx = idx + 1
        else
          break
        end
      end
    elseif tok:match("^[A-Za-z_][A-Za-z0-9_]*=") then
      idx = idx + 1
    else
      break
    end
  end

  local cmd = tokens[idx]
  if not cmd then
    return nil
  end
  local cmd_base = cmd:match("([^/]+)$") or cmd
  if cmd_base ~= "tmux" then
    return nil
  end

  idx = idx + 1
  local socket = nil
  local target = nil
  local has_attach = false

  while idx <= #tokens do
    local tok = tokens[idx]
    if SHELL_SEPARATORS[tok] then
      break
    elseif not has_attach then
      if tok == "-L" then
        local val = tokens[idx + 1]
        if not val or SHELL_SEPARATORS[val] then
          return nil
        end
        socket = val
        idx = idx + 2
      elseif tok:sub(1, 2) == "-L" and #tok > 2 then
        socket = tok:sub(3)
        idx = idx + 1
      elseif tok == "-S" or (tok:sub(1, 2) == "-S" and #tok > 2) then
        -- Custom socket path (-S) is unsupported; avoid targeting default server.
        return nil
      elseif TMUX_GLOBAL_ARG_FLAGS[tok] then
        idx = idx + 2
      elseif TMUX_ATTACH_SUBCOMMANDS[tok] then
        has_attach = true
        idx = idx + 1
      elseif tok:sub(1, 1) == "-" then
        idx = idx + 1
      else
        -- Different tmux subcommand (not attach)
        return nil
      end
    else
      if tok == "-t" then
        local val = tokens[idx + 1]
        if not val or SHELL_SEPARATORS[val] then
          break
        end
        target = val
        idx = idx + 2
      elseif tok:sub(1, 2) == "-t" and #tok > 2 then
        target = tok:sub(3)
        idx = idx + 1
      elseif tok == "-c" then
        idx = idx + 2
      else
        idx = idx + 1
      end
    end
  end

  if not has_attach or type(target) ~= "string" or target == "" then
    return nil
  end

  if type(socket) ~= "string" or socket == "" then
    socket = nil
  end

  return {
    socket = socket,
    target = target,
  }
end

---@param args string[]
---@param socket string|nil
---@return TerminalControllerTmuxRunResult
local function run_tmux(args, socket)
  if custom_runner then
    return custom_runner(args, socket)
  end
  if vim.fn.executable("tmux") ~= 1 then
    return { code = 127, stdout = "", stderr = "tmux executable not found" }
  end

  local cmd = { "env", "-u", "TMUX", "tmux" }
  if socket and socket ~= "" then
    table.insert(cmd, "-L")
    table.insert(cmd, socket)
  end
  for _, arg in ipairs(args) do
    table.insert(cmd, arg)
  end

  local ok, res = pcall(function()
    return vim.system(cmd, { text = true }):wait(1000)
  end)
  if not ok or type(res) ~= "table" then
    return { code = 1, stdout = "", stderr = tostring(res) }
  end

  return {
    code = res.code or 1,
    stdout = res.stdout or "",
    stderr = res.stderr or "",
  }
end

---@param fn TerminalControllerTmuxRunner|nil
function M._set_runner(fn)
  custom_runner = fn
end

---@param buf integer|nil
---@return TerminalControllerTmuxTarget|nil
function M.resolve_target(buf)
  if buf == nil or not vim.api.nvim_buf_is_valid(buf) then
    if buf ~= nil then
      maybe_in_copy_mode[buf] = nil
    end
    return nil
  end

  local ok_target, b_target = pcall(vim.api.nvim_buf_get_var, buf, "tmux_target")
  if ok_target and type(b_target) == "string" and b_target ~= "" then
    local ok_socket, b_socket = pcall(vim.api.nvim_buf_get_var, buf, "tmux_socket")
    local socket = (ok_socket and type(b_socket) == "string" and b_socket ~= "") and b_socket or nil
    return {
      socket = socket,
      target = b_target,
    }
  end

  local name = vim.api.nvim_buf_get_name(buf)
  return parse_term_buf_name(name)
end

---@param cmd string|nil
---@return string|nil
function M.normalize_scroll_action(cmd)
  if type(cmd) ~= "string" then
    return nil
  end
  local mapped = SCROLL_ACTION_MAP[cmd]
  if mapped then
    return mapped
  end
  if NORMALIZED_ACTIONS[cmd] then
    return cmd
  end
  return nil
end

---@param buf integer
---@param action string
---@param opts? { target_info?: TerminalControllerTmuxTarget }
---@return boolean
function M.scroll(buf, action, opts)
  opts = opts or {}
  local normalized = M.normalize_scroll_action(action)
  if not normalized then
    return false
  end

  local target_info = opts.target_info or M.resolve_target(buf)
  if not target_info then
    return false
  end

  local pane_target = to_pane_target(target_info.target)
  local quoted_target = tmux_quote(pane_target)
  local args = nil

  local up_cmd = UPWARD_COMMANDS[normalized]
  if up_cmd then
    args = {
      "if-shell",
      "-t",
      pane_target,
      "-F",
      "#{pane_in_mode}",
      string.format("send-keys -t %s -X %s", quoted_target, up_cmd),
      string.format("copy-mode -e -t %s ; send-keys -t %s -X %s", quoted_target, quoted_target, up_cmd),
    }
  elseif DOWNWARD_COMMANDS[normalized] then
    local down_cmd = DOWNWARD_COMMANDS[normalized]
    args = {
      "if-shell",
      "-t",
      pane_target,
      "-F",
      "#{pane_in_mode}",
      string.format("send-keys -t %s -X %s", quoted_target, down_cmd),
    }
  elseif normalized == "bottom" then
    args = {
      "if-shell",
      "-t",
      pane_target,
      "-F",
      "#{pane_in_mode}",
      string.format("send-keys -t %s -X cancel", quoted_target),
    }
  else
    return false
  end

  local res = run_tmux(args, target_info.socket)
  if res.code ~= 0 then
    return false
  end

  if normalized == "bottom" then
    maybe_in_copy_mode[buf] = false
  elseif up_cmd then
    ensure_wipe_cleanup_autocmd()
    maybe_in_copy_mode[buf] = true
  end

  return true
end

---@param buf integer
---@param opts? { force?: boolean, target_info?: TerminalControllerTmuxTarget }
---@return boolean
function M.ensure_not_in_copy_mode(buf, opts)
  opts = opts or {}
  local target_info = opts.target_info or M.resolve_target(buf)
  if not target_info then
    return false
  end

  if not opts.force and not maybe_in_copy_mode[buf] then
    return false
  end

  local pane_target = to_pane_target(target_info.target)
  local res = run_tmux({ "display-message", "-p", "-t", pane_target, "#{pane_in_mode}" }, target_info.socket)

  if res.code ~= 0 then
    return false
  end

  if vim.trim(res.stdout) == "1" then
    local cancel_res = run_tmux({ "send-keys", "-t", pane_target, "-X", "cancel" }, target_info.socket)
    if cancel_res.code == 0 then
      maybe_in_copy_mode[buf] = false
      return true
    end
    return false
  end

  maybe_in_copy_mode[buf] = false
  return false
end

---@param buf integer
---@param opts? { target_info?: TerminalControllerTmuxTarget }
---@return boolean
function M.is_in_copy_mode(buf, opts)
  opts = opts or {}
  local target_info = opts.target_info or M.resolve_target(buf)
  if not target_info then
    return false
  end
  local pane_target = to_pane_target(target_info.target)
  local res = run_tmux({ "display-message", "-p", "-t", pane_target, "#{pane_in_mode}" }, target_info.socket)
  return res.code == 0 and vim.trim(res.stdout) == "1"
end

---@param buf integer
function M.mark_check_needed(buf)
  if buf ~= nil and vim.api.nvim_buf_is_valid(buf) then
    ensure_wipe_cleanup_autocmd()
    maybe_in_copy_mode[buf] = true
  end
end

---@param buf integer
function M.clear_buf(buf)
  if buf ~= nil then
    maybe_in_copy_mode[buf] = nil
  end
end

return M
