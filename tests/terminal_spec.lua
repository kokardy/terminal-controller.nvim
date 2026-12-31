local tc = require("terminal_controller")
local terminal = require("terminal_controller.terminal")
local config = require("terminal_controller.config")

local active_jobs = {}

local function cleanup_jobs()
  for _, job in ipairs(active_jobs) do
    pcall(vim.fn.jobstop, job)
  end
  if #active_jobs > 0 then
    pcall(vim.fn.jobwait, active_jobs, 1000)
  end
  active_jobs = {}
end

local function spawn_terminal(cmd)
  local prev_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  local job
  vim.api.nvim_buf_call(buf, function()
    ---@diagnostic disable-next-line: deprecated
    job = vim.fn.termopen(cmd)
  end)
  assert(job and job > 0, "failed to start terminal job")
  table.insert(active_jobs, job)
  vim.api.nvim_set_current_win(prev_win)
  return buf, job
end

local function wait_for_buf_pattern(buf, pattern, timeout_ms)
  timeout_ms = timeout_ms or 5000
  local ok = vim.wait(timeout_ms, function()
    if not vim.api.nvim_buf_is_valid(buf) then
      return false
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return table.concat(lines, "\n"):find(pattern, 1, false) ~= nil
  end, 20)
  if not ok then
    local lines = vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_lines(buf, 0, -1, false) or {}
    error("timed out waiting for pattern: " .. pattern .. "\nbuffer contents:\n" .. table.concat(lines, "\n"))
  end
end

local function read_file(path)
  local f = assert(io.open(path, "rb"))
  local data = f:read("*a")
  f:close()
  return data
end

local function wait_for_file_size(path, min_bytes, timeout_ms)
  timeout_ms = timeout_ms or 5000
  local ok = vim.wait(timeout_ms, function()
    local f = io.open(path, "rb")
    if not f then
      return false
    end
    local size = f:seek("end")
    f:close()
    return size >= min_bytes
  end, 20)
  if not ok then
    local f = io.open(path, "rb")
    local data = ""
    if f then
      data = f:read("*a")
      f:close()
    end
    error(string.format("timed out waiting for %s >= %d bytes (got %d: %q)", path, min_bytes, #data, data))
  end
  return read_file(path)
end

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", msg or "assertion failed", tostring(expected), tostring(actual)))
  end
end

local function new_tmpfile()
  local path = vim.fn.tempname()
  return path
end

local tests = {}

local function add_test(name, fn)
  table.insert(tests, { name = name, fn = fn })
end

-- 1. Interactive bash `read -s` password prompt with default "auto" mode
add_test("read -s password prompt receives exact text without bracketed paste", function()
  tc.setup({})
  assert_eq(config.get().send.bracketed_paste, "auto", "default bracketed_paste")
  local buf = spawn_terminal({
    "bash", "--norc", "--noprofile", "-i", "-c",
    [[printf "READY\n"; read -s PW; printf "GOT=[%s]\n" "$PW"; sleep 5]],
  })
  wait_for_buf_pattern(buf, "READY")
  terminal.send_text_to_buf(buf, "MyPass!123", true)
  wait_for_buf_pattern(buf, "GOT=%[MyPass!123%]")
end)

-- 2. Terminal emits \033[?2004h then enters canonical no-echo mode (stty icanon -echo)
add_test("canonical no-echo PTY ignores stale bracketed paste enable sequence", function()
  tc.setup({})
  local out = new_tmpfile()
  local text = "Secret#42"
  local buf = spawn_terminal({
    "python3", "-c",
    string.format([[
import os, sys, termios, time
sys.stdout.write("\x1b[?2004h")
sys.stdout.flush()
fd = sys.stdin.fileno()
attrs = termios.tcgetattr(fd)
attrs[3] |= termios.ICANON
attrs[3] &= ~termios.ECHO
termios.tcsetattr(fd, termios.TCSANOW, attrs)
sys.stdout.write("READY\n")
sys.stdout.flush()
data = os.read(fd, 4096)
with open(%q, "wb") as f:
    f.write(data)
time.sleep(5)
]], out),
  })
  wait_for_buf_pattern(buf, "READY")
  assert(terminal.is_canonical_pty(vim.bo[buf].channel), "expected PTY to be canonical")
  terminal.send_text_to_buf(buf, text, true)
  local got = wait_for_file_size(out, #text)
  os.remove(out)
  assert_eq(got, text .. "\n", "canonical PTY payload")
end)

-- 3. Non-canonical terminal WITHOUT \033[?2004h
add_test("non-canonical PTY without bracketed paste receives raw bytes", function()
  tc.setup({})
  local out = new_tmpfile()
  local text = "hello world"
  local buf = spawn_terminal({
    "python3", "-c",
    string.format([[
import os, sys, termios, time
fd = sys.stdin.fileno()
attrs = termios.tcgetattr(fd)
attrs[3] &= ~(termios.ICANON | termios.ECHO)
termios.tcsetattr(fd, termios.TCSANOW, attrs)
sys.stdout.write("READY\n")
sys.stdout.flush()
buf = b""
while len(buf) < %d:
    chunk = os.read(fd, 4096)
    if not chunk:
        break
    buf += chunk
with open(%q, "wb") as f:
    f.write(buf)
time.sleep(5)
]], #text, out),
  })
  wait_for_buf_pattern(buf, "READY")
  assert(not terminal.is_canonical_pty(vim.bo[buf].channel), "expected PTY to be non-canonical")
  terminal.send_text_to_buf(buf, text, false)
  local got = wait_for_file_size(out, #text)
  os.remove(out)
  assert_eq(got, text, "non-canonical raw payload")
end)

-- 4. Non-canonical terminal WITH \033[?2004h (including multiline)
add_test("non-canonical PTY with bracketed paste wraps multiline text", function()
  tc.setup({})
  local out = new_tmpfile()
  local text = "line1\n\tline2"
  local expected = "\27[200~" .. text .. "\27[201~"
  local orig_tpf = vim.o.termpastefilter
  vim.o.termpastefilter = "BS,HT,ESC,DEL"
  vim.fn.setreg('"', "keep-reg")

  local ok, err = pcall(function()
    local buf = spawn_terminal({
      "python3", "-c",
      string.format([[
import os, sys, termios, time
fd = sys.stdin.fileno()
attrs = termios.tcgetattr(fd)
attrs[3] &= ~(termios.ICANON | termios.ECHO)
termios.tcsetattr(fd, termios.TCSANOW, attrs)
sys.stdout.write("\x1b[?2004hREADY\n")
sys.stdout.flush()
buf = b""
while len(buf) < %d:
    chunk = os.read(fd, 4096)
    if not chunk:
        break
    buf += chunk
with open(%q, "wb") as f:
    f.write(buf)
time.sleep(5)
]], #expected, out),
    })
    wait_for_buf_pattern(buf, "READY")
    assert(not terminal.is_canonical_pty(vim.bo[buf].channel), "expected PTY to be non-canonical")
    assert(terminal.send_text_to_buf(buf, text, false), "send_text_to_buf should succeed")
    local got = wait_for_file_size(out, #expected)
    assert_eq(got, expected, "non-canonical wrapped payload")
    assert_eq(vim.fn.getreg('"'), "keep-reg", "unnamed register preserved")
    assert_eq(vim.o.termpastefilter, "BS,HT,ESC,DEL", "termpastefilter restored")
  end)

  os.remove(out)
  vim.o.termpastefilter = orig_tpf
  if not ok then
    error(err, 0)
  end
end)

-- 4b. Non-HT termpastefilter flags (e.g. ESC) remain active and non-terminal buffers are rejected
add_test("auto bracketed paste keeps ESC filter and rejects non-terminal buffers", function()
  tc.setup({})
  local orig_tpf = vim.o.termpastefilter
  local out = new_tmpfile()
  local text = "safe\27[201~tail"
  local expected = "\27[200~safe[201~tail\27[201~"

  local ok, err = pcall(function()
    local edit_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(edit_buf, 0, -1, false, { "untouched" })
    assert_eq(
      terminal.send_text_to_buf(edit_buf, "should-not-write", false),
      false,
      "send_text_to_buf must reject non-terminal buffer"
    )
    assert_eq(vim.api.nvim_buf_get_lines(edit_buf, 0, -1, false)[1], "untouched", "non-terminal buffer unchanged")
    vim.api.nvim_buf_delete(edit_buf, { force = true })

    vim.o.termpastefilter = "BS,HT,ESC,DEL"
    local buf = spawn_terminal({
      "python3", "-c",
      string.format([[
import os, sys, termios, time
fd = sys.stdin.fileno()
attrs = termios.tcgetattr(fd)
attrs[3] &= ~(termios.ICANON | termios.ECHO)
termios.tcsetattr(fd, termios.TCSANOW, attrs)
sys.stdout.write("\x1b[?2004hREADY\n")
sys.stdout.flush()
buf = b""
while len(buf) < %d:
    chunk = os.read(fd, 4096)
    if not chunk:
        break
    buf += chunk
with open(%q, "wb") as f:
    f.write(buf)
time.sleep(5)
]], #expected, out),
    })
    wait_for_buf_pattern(buf, "READY")
    assert(terminal.send_text_to_buf(buf, text, false), "send_text_to_buf should succeed")
    local got = wait_for_file_size(out, #expected)
    assert_eq(got, expected, "ESC stripped inside bracketed paste")
    assert_eq(vim.o.termpastefilter, "BS,HT,ESC,DEL", "termpastefilter restored")
  end)

  os.remove(out)
  vim.o.termpastefilter = orig_tpf
  if not ok then
    error(err, 0)
  end
end)

-- 5. Explicit bracketed_paste overrides
add_test("explicit bracketed_paste false/true overrides auto detection", function()
  tc.setup({})

  -- false overrides enabled \033[?2004h
  local out_raw = new_tmpfile()
  local text_raw = "raw-override"
  local buf_bp = spawn_terminal({
    "python3", "-c",
    string.format([[
import os, sys, termios, time
fd = sys.stdin.fileno()
attrs = termios.tcgetattr(fd)
attrs[3] &= ~(termios.ICANON | termios.ECHO)
termios.tcsetattr(fd, termios.TCSANOW, attrs)
sys.stdout.write("\x1b[?2004hREADY\n")
sys.stdout.flush()
buf = b""
while len(buf) < %d:
    chunk = os.read(fd, 4096)
    if not chunk:
        break
    buf += chunk
with open(%q, "wb") as f:
    f.write(buf)
time.sleep(5)
]], #text_raw, out_raw),
  })
  wait_for_buf_pattern(buf_bp, "READY")
  terminal.send_text_to_buf(buf_bp, text_raw, false, { bracketed_paste = false })
  local got_raw = wait_for_file_size(out_raw, #text_raw)
  os.remove(out_raw)
  assert_eq(got_raw, text_raw, "override bracketed_paste=false")

  -- true overrides disabled \033[?2004h
  local out_wrap = new_tmpfile()
  local text_wrap = "wrap-override"
  local expected_wrap = "\27[200~" .. text_wrap .. "\27[201~"
  local buf_no_bp = spawn_terminal({
    "python3", "-c",
    string.format([[
import os, sys, termios, time
fd = sys.stdin.fileno()
attrs = termios.tcgetattr(fd)
attrs[3] &= ~(termios.ICANON | termios.ECHO)
termios.tcsetattr(fd, termios.TCSANOW, attrs)
sys.stdout.write("READY\n")
sys.stdout.flush()
buf = b""
while len(buf) < %d:
    chunk = os.read(fd, 4096)
    if not chunk:
        break
    buf += chunk
with open(%q, "wb") as f:
    f.write(buf)
time.sleep(5)
]], #expected_wrap, out_wrap),
  })
  wait_for_buf_pattern(buf_no_bp, "READY")
  terminal.send_text_to_buf(buf_no_bp, text_wrap, false, { bracketed_paste = true })
  local got_wrap = wait_for_file_size(out_wrap, #expected_wrap)
  os.remove(out_wrap)
  assert_eq(got_wrap, expected_wrap, "override bracketed_paste=true")
end)

-- 6. Custom vim.paste and caller win/buf/cursor are preserved
add_test("custom vim.paste and caller window/buffer/cursor are preserved", function()
  tc.setup({})
  local edit_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(edit_buf, 0, -1, false, { "first line", "second line", "third line" })
  local edit_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(edit_win, edit_buf)
  vim.api.nvim_win_set_cursor(edit_win, { 2, 4 })

  local term_buf = spawn_terminal({
    "python3", "-c",
    [[
import os, sys, termios, time
fd = sys.stdin.fileno()
attrs = termios.tcgetattr(fd)
attrs[3] &= ~(termios.ICANON | termios.ECHO)
termios.tcsetattr(fd, termios.TCSANOW, attrs)
sys.stdout.write("\x1b[?2004hREADY\n")
sys.stdout.flush()
time.sleep(5)
]],
  })
  wait_for_buf_pattern(term_buf, "READY")

  local custom_paste = function()
    error("custom vim.paste should not be called")
  end
  local orig = vim.paste
  vim.paste = custom_paste

  local send_ok, send_err = pcall(terminal.send_text_to_buf, term_buf, "check", false)
  local restored_paste = vim.paste
  vim.paste = orig

  assert(send_ok, tostring(send_err))
  assert(restored_paste == custom_paste, "custom vim.paste was not restored identically")
  assert_eq(vim.api.nvim_get_current_win(), edit_win, "current window changed")
  assert_eq(vim.api.nvim_get_current_buf(), edit_buf, "current buffer changed")
  local cursor = vim.api.nvim_win_get_cursor(edit_win)
  assert_eq(cursor[1], 2, "cursor row changed")
  assert_eq(cursor[2], 4, "cursor col changed")
end)

local function spawn_visible_terminal(cmd, split_cmd)
  local prev_win = vim.api.nvim_get_current_win()
  vim.cmd(split_cmd or "vsplit")
  local win = vim.api.nvim_get_current_win()
  vim.cmd("enew")
  local buf = vim.api.nvim_get_current_buf()
  ---@diagnostic disable-next-line: deprecated
  local job = vim.fn.termopen(cmd)
  assert(job and job > 0, "failed to start visible terminal job")
  table.insert(active_jobs, job)
  vim.api.nvim_set_current_win(prev_win)
  return buf, win, job
end

local function wait_for_buf_plain(buf, needle, timeout_ms)
  timeout_ms = timeout_ms or 5000
  local ok = vim.wait(timeout_ms, function()
    if not vim.api.nvim_buf_is_valid(buf) then
      return false
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return table.concat(lines, "\n"):find(needle, 1, true) ~= nil
  end, 20)
  if not ok then
    local lines = vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_lines(buf, 0, -1, false) or {}
    error("timed out waiting for text: " .. needle .. "\nbuffer contents:\n" .. table.concat(lines, "\n"))
  end
end

local function spawn_labeled_terminal(label, split_cmd)
  local cmd = string.format("printf 'READY\\n'; printf '%%s\\n' %q; sleep 30 # %s", label, label)
  local buf, win, job = spawn_visible_terminal(cmd, split_cmd)
  wait_for_buf_plain(buf, label)
  return buf, win, job
end

local function spawn_capture_terminal(label, out_path, split_cmd)
  local script = string.format(
    [[stty -icanon -echo; printf "READY\n"; dd bs=1 count=4096 >> %q 2>/dev/null]],
    out_path
  )
  local cmd = { "sh", "-c", script, label }
  local buf, win, job = spawn_visible_terminal(cmd, split_cmd)
  wait_for_buf_pattern(buf, "READY")
  return buf, win, job
end

local function reset_layout()
  pcall(tc.close_remote, true)
  pcall(function()
    vim.cmd("tabonly!")
  end)
  pcall(function()
    vim.cmd("only!")
  end)
  pcall(function()
    vim.cmd("enew!")
  end)
  tc.clear_target(nil, { silent = true })
  tc.setup({})
end

local function with_mocks(fn)
  local orig_select = vim.ui.select
  local orig_notify = vim.notify
  local state = {
    select_calls = {},
    notifications = {},
    next_choice = nil,
  }
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.ui.select = function(items, opts, on_choice)
    local labels = {}
    for _, item in ipairs(items) do
      table.insert(labels, opts and opts.format_item and opts.format_item(item) or tostring(item))
    end
    table.insert(state.select_calls, { items = items, opts = opts, labels = labels })
    local choice = state.next_choice
    if type(choice) == "function" then
      choice = choice(items, opts)
    end
    on_choice(choice)
  end
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.notify = function(msg, level)
    table.insert(state.notifications, { msg = msg, level = level })
  end
  local ok, err = pcall(fn, state)
  vim.ui.select = orig_select
  vim.notify = orig_notify
  if not ok then
    error(err, 0)
  end
end

local function has_notification(notifications, pattern, level)
  for _, n in ipairs(notifications) do
    local level_ok = (level == nil) or (n.level == level)
    if level_ok and n.msg:find(pattern, 1, true) ~= nil then
      return true
    end
  end
  return false
end

-- 7. sticky mode initial resolution: 1 visible, 1 priority among multiple, 0 priority, 2 priority
add_test("sticky mode resolves initial target based on visibility and priority_patterns", function()
  reset_layout()
  with_mocks(function(m)
    -- Case A: 1 visible non-priority terminal -> auto-select & store
    local other1 = spawn_labeled_terminal("zsh-one")
    local chosen = nil
    terminal.resolve_target({}, function(b)
      chosen = b
    end)
    assert_eq(chosen, other1, "single visible terminal auto-selected")
    assert_eq(tc.get_target(), other1, "single visible terminal stored")
    assert_eq(#m.select_calls, 0, "no select prompt for single terminal")

    -- Case B: 2 visible (1 priority + 1 other) -> auto-select single priority & store
    tc.clear_target(nil, { silent = true })
    local prio1 = spawn_labeled_terminal("claude-one")
    chosen = nil
    terminal.resolve_target({}, function(b)
      chosen = b
    end)
    assert_eq(chosen, prio1, "unique priority terminal auto-selected")
    assert_eq(tc.get_target(), prio1, "unique priority terminal stored")
    assert_eq(#m.select_calls, 0, "no select prompt for unique priority terminal")

    -- Case C: 2 priority + 1 other -> prompt with all 3 (priority first)
    tc.clear_target(nil, { silent = true })
    local prio2 = spawn_labeled_terminal("agy-two")
    m.next_choice = other1
    chosen = nil
    terminal.resolve_target({}, function(b)
      chosen = b
    end)
    assert_eq(#m.select_calls, 1, "prompt opened for 2 priority terminals")
    assert_eq(#m.select_calls[1].items, 3, "all visible terminals included")
    assert(m.select_calls[1].items[1] == prio1 or m.select_calls[1].items[1] == prio2, "first item priority")
    assert(m.select_calls[1].items[2] == prio1 or m.select_calls[1].items[2] == prio2, "second item priority")
    assert_eq(m.select_calls[1].items[3], other1, "non-priority terminal placed after priority")
    assert_eq(chosen, other1, "user choice returned")
    assert_eq(tc.get_target(), other1, "user choice stored")
  end)

  -- Case D: 0 priority + 2 other -> prompt
  reset_layout()
  with_mocks(function(m)
    local o1 = spawn_labeled_terminal("shell-a")
    local o2 = spawn_labeled_terminal("shell-b")
    m.next_choice = o2
    local chosen = nil
    terminal.resolve_target({}, function(b)
      chosen = b
    end)
    assert_eq(#m.select_calls, 1, "prompt opened for 2 non-priority terminals")
    assert_eq(#m.select_calls[1].items, 2, "both non-priority terminals included")
    assert(chosen == o2 and tc.get_target() == o2, "selected non-priority terminal stored")
    assert(o1 ~= o2, "distinct buffers")
  end)
end)

-- 8. Subsequent send_text reuses sticky target without re-prompting
add_test("sticky mode reuses selected target on subsequent send_text without prompting", function()
  reset_layout()
  local out1 = new_tmpfile()
  local out2 = new_tmpfile()
  with_mocks(function(m)
    spawn_capture_terminal("shell-a", out1)
    local t2 = spawn_capture_terminal("shell-b", out2)
    m.next_choice = t2

    tc.send_text("first", { submit = false, bracketed_paste = false })
    assert_eq(#m.select_calls, 1, "first send prompts")
    wait_for_file_size(out1, 0)
    assert_eq(wait_for_file_size(out2, 5), "first", "first payload went to t2")

    tc.send_text("second", { submit = false, bracketed_paste = false })
    assert_eq(#m.select_calls, 1, "second send must not prompt")
    assert_eq(wait_for_file_size(out2, 11), "firstsecond", "second payload reused t2")
  end)
  os.remove(out1)
  os.remove(out2)
end)

-- 9. Stored target cleared + notified when exited or hidden in current tab
add_test("sticky target is cleared and notified when exited or hidden", function()
  -- Exited target
  reset_layout()
  with_mocks(function(m)
    local t1, _, job1 = spawn_labeled_terminal("shell-exit")
    local t2 = spawn_labeled_terminal("shell-keep")
    assert(tc.set_target(t1, { silent = true }), "set target t1")
    vim.fn.jobstop(job1)
    local exited = vim.wait(3000, function()
      return not terminal.is_alive_terminal(t1)
    end, 20)
    assert(exited, "t1 should exit")

    local chosen = nil
    terminal.resolve_target({}, function(b)
      chosen = b
    end)
    assert_eq(chosen, t2, "re-resolved to remaining alive terminal")
    assert_eq(tc.get_target(), t2, "new target stored")
    assert(has_notification(m.notifications, "exited", vim.log.levels.INFO), "exit notification expected")
  end)

  -- Hidden target
  reset_layout()
  with_mocks(function(m)
    local t1, win1 = spawn_labeled_terminal("shell-hide")
    local t2 = spawn_labeled_terminal("shell-stay")
    assert(tc.set_target(t1, { silent = true }), "set target t1")
    vim.api.nvim_win_close(win1, true)
    assert_eq(tc.get_target(), nil, "get_target returns nil while hidden")

    local chosen = nil
    terminal.resolve_target({}, function(b)
      chosen = b
    end)
    assert_eq(chosen, t2, "re-resolved to remaining visible terminal")
    assert_eq(tc.get_target(), t2, "new target stored after hidden")
    assert(has_notification(m.notifications, "no longer visible", vim.log.levels.INFO), "hidden notification expected")
  end)
end)

-- 10. No fallback to hidden terminal when 0 visible; explicit opts.buf still sends
add_test("send_text does not fall back to hidden terminals but honors explicit opts.buf", function()
  reset_layout()
  local out = new_tmpfile()
  local hidden_buf = spawn_terminal({
    "sh", "-c", string.format([[stty -icanon -echo; printf "READY\n"; dd bs=1 count=4096 >> %q 2>/dev/null]], out),
  })
  wait_for_buf_pattern(hidden_buf, "READY")

  with_mocks(function(m)
    tc.send_text("blocked", { submit = false, bracketed_paste = false })
    assert(
      has_notification(m.notifications, "No visible active terminal", vim.log.levels.WARN),
      "expected WARN notification when no visible terminal"
    )
    local f = io.open(out, "rb")
    local size = 0
    if f then
      size = f:seek("end")
      f:close()
    end
    assert_eq(size, 0, "hidden terminal must not receive fallback send")

    tc.send_text("direct", { buf = hidden_buf, submit = false, bracketed_paste = false })
    assert_eq(wait_for_file_size(out, 6), "direct", "explicit opts.buf sends to hidden terminal")
  end)
  os.remove(out)
end)

-- 11. Per-tab target isolation and TabClosed cleanup
add_test("targets are isolated per tabpage and cleaned up on TabClosed", function()
  reset_layout()
  local tab1 = vim.api.nvim_get_current_tabpage()
  local t1 = spawn_labeled_terminal("tab1-term")
  assert(tc.set_target(t1, { silent = true }), "set tab1 target")

  vim.cmd("tabnew")
  local tab2 = vim.api.nvim_get_current_tabpage()
  local t2 = spawn_labeled_terminal("tab2-term")
  assert_eq(tc.get_target(tab2), nil, "tab2 starts without target")
  assert(tc.set_target(t2, { silent = true }), "set tab2 target")

  assert_eq(tc.get_target(tab1), t1, "tab1 target unaffected")
  assert_eq(tc.get_target(tab2), t2, "tab2 target independent")

  vim.cmd("tabclose")
  assert_eq(vim.api.nvim_get_current_tabpage(), tab1, "returned to tab1")
  assert_eq(tc.get_target(tab1), t1, "tab1 target retained after closing tab2")
  assert_eq(tc.clear_target(tab2, { silent = true }), false, "closed tab2 target entry cleaned up")
end)

-- 12. prompt mode always opens vim.ui.select when multiple visible
add_test("prompt mode always prompts when multiple terminals are visible", function()
  reset_layout()
  tc.setup({ target = { mode = "prompt" } })
  with_mocks(function(m)
    local prio = spawn_labeled_terminal("claude-prompt")
    local other = spawn_labeled_terminal("zsh-prompt")
    m.next_choice = other

    local c1, c2 = nil, nil
    terminal.resolve_target({}, function(b)
      c1 = b
    end)
    m.next_choice = prio
    terminal.resolve_target({}, function(b)
      c2 = b
    end)

    assert_eq(#m.select_calls, 2, "prompt mode opens select every time")
    assert_eq(m.select_calls[1].items[1], prio, "priority terminal listed first")
    assert_eq(m.select_calls[1].items[2], other, "non-priority terminal included")
    assert_eq(c1, other, "first choice returned")
    assert_eq(c2, prio, "second choice returned")
    assert_eq(tc.get_target(), nil, "prompt mode does not persist target")
  end)
end)

-- 13. :TerminalControllerSelect and :TerminalControllerSelect!
add_test("TerminalControllerSelect and TerminalControllerSelect! behave as specified", function()
  vim.cmd("runtime plugin/terminal_controller.lua")
  reset_layout()
  with_mocks(function(m)
    -- 1 visible -> sets immediately
    local t1 = spawn_labeled_terminal("sel-one")
    vim.cmd("TerminalControllerSelect")
    assert_eq(tc.get_target(), t1, "single visible set without prompt")
    assert_eq(#m.select_calls, 0, "no prompt for single visible")

    -- 2 visible -> always opens picker
    local t2, win2 = spawn_labeled_terminal("sel-two")
    m.next_choice = t2
    vim.cmd("TerminalControllerSelect")
    assert_eq(#m.select_calls, 1, "multiple visible opens picker")
    assert_eq(tc.get_target(), t2, "picker selection sets target")

    -- ! on non-terminal window -> WARN
    vim.cmd("TerminalControllerSelect!")
    assert(
      has_notification(m.notifications, "active terminal", vim.log.levels.WARN),
      "bang on non-terminal warns"
    )
    assert_eq(tc.get_target(), t2, "existing target unchanged after WARN")

    -- ! on terminal window -> immediate set
    vim.api.nvim_set_current_win(win2)
    tc.clear_target(nil, { silent = true })
    vim.cmd("TerminalControllerSelect!")
    assert_eq(tc.get_target(), t2, "bang on terminal sets target immediately")
    assert_eq(#m.select_calls, 1, "bang does not open picker")

    -- set_target(0) resolves current buffer
    tc.clear_target(nil, { silent = true })
    assert(tc.set_target(0, { silent = true }), "set_target(0) succeeds on terminal window")
    assert_eq(tc.get_target(), t2, "set_target(0) stored current terminal")

    -- non-bang inside terminal window still opens picker
    m.next_choice = t1
    vim.cmd("TerminalControllerSelect")
    assert_eq(#m.select_calls, 2, "non-bang inside terminal still opens picker")
    assert_eq(tc.get_target(), t1, "picker updated target from terminal window")
  end)

  -- 0 visible -> WARN and clears stale stored entry
  reset_layout()
  with_mocks(function(m)
    vim.cmd("TerminalControllerSelect")
    assert(
      has_notification(m.notifications, "No visible active terminal", vim.log.levels.WARN),
      "select with 0 visible warns"
    )
    assert_eq(#m.select_calls, 0, "no picker when 0 visible")
  end)
end)

-- 14. Focus movement does not alter sticky target
add_test("focusing another terminal window does not change sticky target", function()
  reset_layout()
  local t1 = spawn_labeled_terminal("focus-one")
  local _, win2 = spawn_labeled_terminal("focus-two")
  assert(tc.set_target(t1, { silent = true }), "set t1 as target")
  vim.api.nvim_set_current_win(win2)
  assert_eq(tc.get_target(), t1, "target unchanged after moving focus to win2")
end)

-- 15. format_terminal_item default & custom formatter
add_test("format_terminal_item includes rich metadata and supports custom formatter", function()
  reset_layout()
  local t1 = spawn_labeled_terminal("claude-fmt")
  vim.b[t1].term_title = "My Custom Session"
  assert(tc.set_target(t1, { silent = true }), "set active target")

  local label = terminal.format_terminal_item(t1)
  assert(label:find("^%* ", 1, false) ~= nil, "active marker missing: " .. label)
  assert(label:find("%[" .. t1 .. "%]", 1, false) ~= nil, "bufnr missing: " .. label)
  assert(label:find("win#%d+", 1, false) ~= nil, "winnr missing: " .. label)
  assert(label:find("My Custom Session", 1, true) ~= nil, "title preview missing: " .. label)

  -- Fallback to last non-empty output line when term_title is default term://...
  local t2 = spawn_labeled_terminal("output-preview-line")
  local t2_full_name = vim.api.nvim_buf_get_name(t2)
  vim.b[t2].term_title = t2_full_name
  local info2 = terminal.get_terminal_item_info(t2)
  assert_eq(info2.title, nil, "default term:// title exposed as nil in info.title")
  local label2 = terminal.format_terminal_item(t2)
  assert(label2:find("^  ", 1, false) ~= nil, "inactive marker missing: " .. label2)
  assert(label2:find("output-preview-line", 1, true) ~= nil, "last_line preview missing: " .. label2)

  -- Whitespace normalization and >40-char truncation
  vim.b[t2].term_title = "  alpha   beta\tgamma   delta   epsilon   zeta   eta   theta  "
  local info_long = terminal.get_terminal_item_info(t2)
  assert(info_long.title ~= nil, "custom long title present")
  assert(vim.fn.strchars(info_long.title) == 40, "truncated to 40 chars: " .. info_long.title)
  assert(info_long.title:sub(-3) == "...", "truncated title ends with ...: " .. info_long.title)
  assert(info_long.title:find("alpha beta gamma", 1, true) ~= nil, "whitespace normalized: " .. info_long.title)

  -- Custom formatter
  tc.setup({
    target = {
      format_item = function(buf, info)
        return string.format("CUSTOM:%d:%s:%s", buf, tostring(info.is_active), tostring(info.is_priority))
      end,
    },
  })
  assert_eq(
    terminal.format_terminal_item(t1),
    string.format("CUSTOM:%d:true:true", t1),
    "custom format_item output"
  )
end)

-- 16. statusline(), get_target_info(), clear_target(), and User autocmd
add_test("statusline, get_target_info, clear_target, and TargetChanged autocmd work", function()
  reset_layout()
  local events = {}
  local group = vim.api.nvim_create_augroup("TestTargetChanged", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "TerminalControllerTargetChanged",
    callback = function(ev)
      table.insert(events, ev.data)
    end,
  })

  local ok, err = pcall(function()
    assert_eq(tc.statusline(), "", "statusline empty when unset")
    local t1, win1 = spawn_labeled_terminal("claude-st")

    -- Single visible terminal: statusline omits (1/1)
    assert(tc.set_target(t1, { silent = true }), "set t1")
    local sl_single = tc.statusline()
    assert(sl_single:find("%[TC: " .. t1 .. " ", 1, false) ~= nil, "single statusline format: " .. sl_single)
    assert(sl_single:find("%(1/1%)", 1, false) == nil, "single statusline omits (1/1): " .. sl_single)

    local t2, win2 = spawn_labeled_terminal("zsh-st")
    local info = tc.get_target_info()
    assert(info ~= nil, "target info present")
    assert_eq(info.buf, t1, "info.buf")
    assert_eq(info.win, win1, "info.win")
    assert_eq(info.winnr, vim.api.nvim_win_get_number(win1), "info.winnr")
    assert_eq(info.short_name, terminal.short_terminal_name(t1), "info.short_name")
    assert_eq(info.index, 1, "info.index")
    assert_eq(info.total, 2, "info.total")
    assert_eq(info.is_priority, true, "info.is_priority")
    local sl = tc.statusline()
    assert(sl:find("%[TC: " .. t1 .. " ", 1, false) ~= nil, "statusline format: " .. sl)
    assert(sl:find("%(1/2%)%]$", 1, false) ~= nil, "statusline index/total: " .. sl)

    assert(tc.set_target(t2, { silent = true }), "switch to t2")
    assert(tc.clear_target(nil, { silent = true }), "clear target")
    assert_eq(tc.statusline(), "", "statusline empty after clear")

    -- Hidden target: set_target reports prev_buf = nil (not stale buf)
    assert(tc.set_target(t1, { silent = true }), "set t1 again")
    vim.api.nvim_win_close(win1, true)
    assert(tc.set_target(t2, { silent = true }), "set t2 after t1 hidden")

    -- Auto-clear in resolve_target emits TargetChanged with buf = nil
    vim.api.nvim_win_close(win2, true)
    with_mocks(function()
      terminal.resolve_target({}, function() end)
    end)

    assert_eq(#events, 6, "six target changed events emitted")
    assert_eq(events[1].buf, t1, "first event buf")
    assert_eq(events[2].prev_buf, t1, "second event prev_buf")
    assert_eq(events[2].buf, t2, "second event buf")
    assert_eq(events[3].prev_buf, t2, "third event prev_buf")
    assert_eq(events[3].buf, nil, "third event buf cleared")
    assert_eq(events[4].buf, t1, "fourth event buf")
    assert_eq(events[5].prev_buf, nil, "fifth event prev_buf is nil when previous was hidden")
    assert_eq(events[5].buf, t2, "fifth event buf")
    assert_eq(events[6].prev_buf, t2, "sixth event prev_buf from auto-clear")
    assert_eq(events[6].buf, nil, "sixth event buf nil from auto-clear")
  end)

  pcall(vim.api.nvim_del_augroup_by_id, group)
  if not ok then
    error(err, 0)
  end
end)

-- 17. Default priority_patterns includes codex, opencode, aider, copilot
add_test("default priority_patterns includes codex, opencode, aider, and copilot", function()
  local expected_patterns = { "claude", "agy", "codex", "opencode", "aider", "copilot" }
  assert(
    vim.deep_equal(config.defaults.priority_patterns, expected_patterns),
    "defaults match expected priority_patterns"
  )

  local added_patterns = { "codex", "opencode", "aider", "copilot" }
  for i, pat in ipairs(added_patterns) do
    reset_layout()
    with_mocks(function(m)
      local other = spawn_labeled_terminal("zsh-plain")
      local prio_buf = spawn_labeled_terminal(pat .. "-session")
      vim.api.nvim_buf_set_name(other, string.format("term://test//%d01:zsh-plain", i))
      vim.api.nvim_buf_set_name(prio_buf, string.format("term://test//%d02:%s-session", i, pat))
      assert(not terminal.is_priority_terminal(other), "non-matching terminal is not priority")
      assert(terminal.is_priority_terminal(prio_buf), pat .. " terminal is priority")

      local chosen = nil
      terminal.resolve_target({}, function(b)
        chosen = b
      end)
      assert_eq(#m.select_calls, 0, "no select prompt for unique " .. pat .. " priority terminal")
      assert_eq(chosen, prio_buf, pat .. " terminal auto-selected")
      assert_eq(tc.get_target(), prio_buf, pat .. " terminal stored as sticky target")
    end)
    cleanup_jobs()
  end
end)

local passed = 0
local failed = 0
for _, t in ipairs(tests) do
  local ok, err = pcall(t.fn)
  cleanup_jobs()
  if ok then
    passed = passed + 1
    print("PASS: " .. t.name)
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. t.name .. "\n" .. tostring(err) .. "\n")
  end
end

print(string.format("Summary: %d passed, %d failed", passed, failed))
if failed > 0 then
  vim.cmd("cq 1")
else
  vim.cmd("qa!")
end
