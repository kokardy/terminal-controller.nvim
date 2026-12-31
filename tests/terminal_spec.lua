local tc = require("terminal_controller")
local terminal = require("terminal_controller.terminal")
local config = require("terminal_controller.config")

local active_jobs = {}

local function cleanup_jobs()
  for _, job in ipairs(active_jobs) do
    pcall(vim.fn.jobstop, job)
  end
  active_jobs = {}
end

local function spawn_terminal(cmd)
  local prev_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  local job
  vim.api.nvim_buf_call(buf, function()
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
  local text = "line1\nline2"
  local expected = "\27[200~" .. text .. "\27[201~"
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
  terminal.send_text_to_buf(buf, text, false)
  local got = wait_for_file_size(out, #expected)
  os.remove(out)
  assert_eq(got, expected, "non-canonical wrapped payload")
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
