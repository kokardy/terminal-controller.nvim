local M = {}

local ns = vim.api.nvim_create_namespace("demo_key_overlay")
local win = nil
local buf = nil
local clear_timer = nil
local pending = ""
local pending_timer = nil

local REMOTE_LABELS = {
  J = { "J", "Move Down" },
  K = { "K", "Move Up" },
  h = { "h", "Move Left" },
  l = { "l", "Move Right" },
  [" "] = { "<Space>", "Toggle" },
  ["\r"] = { "<CR>", "Confirm" },
  ["\t"] = { "<Tab>", "Cycle" },
  e = { "e", "Send Esc" },
  ["\3"] = { "<C-c>", "Interrupt" },
  j = { "j", "Scroll Down" },
  k = { "k", "Scroll Up" },
  ["\21"] = { "<C-u>", "Scroll Half Up" },
  ["\4"] = { "<C-d>", "Scroll Half Down" },
  ["\2"] = { "<C-b>", "Scroll Page Up" },
  ["\6"] = { "<C-f>", "Scroll Page Down" },
  G = { "G", "Scroll Bottom" },
  gg = { "gg", "Scroll Top" },
  s = { "s", "Switch Target" },
  q = { "q", "Close Remote" },
  ["\27"] = { "<Esc>", "Close Remote" },
}

local LEADER_LABELS = {
  s = { "<Leader>s", "Paste only" },
  S = { "<Leader>S", "Send & Submit" },
  tr = { "<Leader>tr", "Toggle Remote" },
  ts = { "<Leader>ts", "Select Target" },
}

local NORMAL_LABELS = {
  V = { "V", "Visual Line" },
  v = { "v", "Visual" },
  j = { "j", "Cursor Down" },
  k = { "k", "Cursor Up" },
  G = { "G", "Bottom" },
  gg = { "gg", "Top" },
  ["\r"] = { "<CR>", "Confirm" },
}

local function close_win()
  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
  win = nil
end

local function ensure_buf()
  if buf and vim.api.nvim_buf_is_valid(buf) then
    return buf
  end
  buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  return buf
end

local function stop_timer(t)
  if t then
    pcall(function()
      t:stop()
      t:close()
    end)
  end
end

local function sanitize_single_line(s)
  return (tostring(s):gsub("[\r\n]", " "))
end

function M.show(key_label, desc)
  local safe_key = sanitize_single_line(key_label)
  local text = desc and string.format(" %s  %s ", safe_key, sanitize_single_line(desc))
      or string.format(" %s ", safe_key)
  local target_buf = ensure_buf()
  vim.bo[target_buf].modifiable = true
  vim.api.nvim_buf_set_lines(target_buf, 0, -1, false, { text })
  vim.bo[target_buf].modifiable = false

  local width = math.max(12, vim.fn.strdisplaywidth(text))
  local row = math.max(1, vim.o.lines - 2)
  local col = 2
  local opts = {
    relative = "editor",
    anchor = "SW",
    row = row,
    col = col,
    width = width,
    height = 1,
    style = "minimal",
    border = "rounded",
    focusable = false,
    noautocmd = true,
    zindex = 250,
  }

  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_set_config, win, opts)
  else
    win = vim.api.nvim_open_win(target_buf, false, opts)
    vim.wo[win].winblend = 0
    vim.wo[win].winhighlight = "Normal:DemoKeyOverlay,FloatBorder:DemoKeyOverlayBorder"
  end

  stop_timer(clear_timer)
  local timer = vim.uv.new_timer()
  clear_timer = timer
  if timer then
    timer:start(
      2200,
      0,
      vim.schedule_wrap(function()
        if clear_timer ~= timer then
          return
        end
        clear_timer = nil
        stop_timer(timer)
        close_win()
      end)
    )
  end
end

local show = M.show

local function reset_pending()
  pending = ""
  stop_timer(pending_timer)
  pending_timer = nil
end

local function schedule_pending_reset()
  stop_timer(pending_timer)
  local timer = vim.uv.new_timer()
  pending_timer = timer
  if timer then
    timer:start(
      1200,
      0,
      vim.schedule_wrap(function()
        if pending_timer ~= timer then
          return
        end
        reset_pending()
      end)
    )
  end
end

local function format_fallback_key(k)
  if k == " " then
    return "<Space>"
  elseif k == "\r" then
    return "<CR>"
  elseif k == "\27" then
    return "<Esc>"
  elseif k == "\t" then
    return "<Tab>"
  elseif #k == 1 and string.byte(k) < 32 then
    return string.format("<C-%s>", string.char(string.byte(k) + 96))
  end
  return vim.fn.keytrans(k)
end

local function handle_key(typed, is_remote)
  if typed == "" then
    return
  end

  if is_remote then
    if pending == "g" and typed == "g" then
      reset_pending()
      show("gg", "Scroll Top")
      return
    end
    if typed == "g" then
      pending = "g"
      schedule_pending_reset()
      show("g", "...")
      return
    end
    reset_pending()
    local entry = REMOTE_LABELS[typed]
    if entry then
      show(entry[1], entry[2])
    else
      show(format_fallback_key(typed), nil)
    end
    return
  end

  -- Handle multi-byte leader sequences when delivered together by Neovim
  if #typed >= 2 and typed:sub(1, 1) == " " then
    local rest = typed:sub(2)
    reset_pending()
    local lentry = LEADER_LABELS[rest]
    if lentry then
      show(lentry[1], lentry[2])
    else
      show("<Leader>" .. format_fallback_key(rest), nil)
    end
    return
  end

  -- Leader sequences (<Leader> is <Space>)
  if pending == " " then
    if typed == "t" then
      pending = " t"
      schedule_pending_reset()
      show("<Leader>t", "...")
      return
    end
    reset_pending()
    local lentry = LEADER_LABELS[typed]
    if lentry then
      show(lentry[1], lentry[2])
      return
    end
    show("<Leader>" .. format_fallback_key(typed), nil)
    return
  elseif pending == " t" then
    local combo = "t" .. typed
    reset_pending()
    local lentry = LEADER_LABELS[combo]
    if lentry then
      show(lentry[1], lentry[2])
      return
    end
    show("<Leader>" .. combo, nil)
    return
  elseif pending == "g" and typed == "g" then
    reset_pending()
    show("gg", "Top")
    return
  end

  if typed == " " then
    pending = " "
    schedule_pending_reset()
    show("<Leader>", "...")
    return
  elseif typed == "g" then
    pending = "g"
    schedule_pending_reset()
    show("g", "...")
    return
  end

  if pending ~= "" then
    reset_pending()
  end

  local entry = NORMAL_LABELS[typed]
  if entry then
    show(entry[1], entry[2])
  else
    show(format_fallback_key(typed), nil)
  end
end

function M.setup()
  vim.api.nvim_set_hl(0, "DemoKeyOverlay", { fg = "#cdd6f4", bg = "#313244", bold = true })
  vim.api.nvim_set_hl(0, "DemoKeyOverlayBorder", { fg = "#89b4fa", bg = "#313244" })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
      reset_pending()
      stop_timer(clear_timer)
      clear_timer = nil
      close_win()
    end,
  })
  vim.on_key(function(_, typed)
    if typed == "" then
      return
    end
    local is_remote = vim.bo.filetype == "terminal_controller_remote"
    vim.schedule(function()
      handle_key(typed, is_remote)
    end)
  end, ns)
end

return M
