local tc = require("terminal_controller")
local config = require("terminal_controller.config")
local terminal = require("terminal_controller.terminal")
local tmux = require("terminal_controller.tmux")

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", msg or "assertion failed", tostring(expected), tostring(actual)), 2)
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or "expected truthy value", 2)
  end
end

local function reset_state()
  pcall(tc.close_remote, true)
  tmux._set_runner(nil)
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

local function spawn_probe_terminal(label, cmd)
  local prev_win = vim.api.nvim_get_current_win()
  vim.cmd("vsplit")
  local win = vim.api.nvim_get_current_win()
  vim.cmd("enew")
  local buf = vim.api.nvim_get_current_buf()
  ---@diagnostic disable-next-line: deprecated
  local job = vim.fn.termopen(cmd or {
    "sh",
    "-c",
    'printf "READY\\n"; sleep 10',
    label or "probe",
  })
  assert_true(job > 0, "failed to open probe terminal")
  local ready = vim.wait(3000, function()
    if not vim.api.nvim_buf_is_valid(buf) then
      return false
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return table.concat(lines, "\n"):find("READY", 1, true) ~= nil
  end, 20)
  assert_true(ready, "probe terminal did not become ready")
  vim.api.nvim_set_current_win(prev_win)
  return buf, win, job
end

local function cleanup_term(buf, job)
  pcall(tc.close_remote, true)
  if buf ~= nil then
    tmux.clear_buf(buf)
  end
  if job and job > 0 then
    pcall(vim.fn.jobstop, job)
    pcall(vim.fn.jobwait, { job }, 1000)
  end
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local data = f:read("*a")
  f:close()
  return data
end

local tests = {}

---@param name string
---@param fn fun()
local function add_test(name, fn)
  table.insert(tests, { name = name, fn = fn })
end

add_test("config.setup preserves backend defaults, hooks, and scroll_actions functions", function()
  reset_state()
  assert_eq(config.defaults.backend.mode, "auto", "default backend.mode")
  assert_eq(config.defaults.backend.tmux.exit_copy_mode_on_send, true, "default exit_copy_mode_on_send")
  assert_eq(config.defaults.backend.tmux.exit_copy_mode_delay_ms, 20, "default exit_copy_mode_delay_ms")

  local scroll_fn = function()
    return true
  end
  local before_fn = function() end
  local rhs_fn = function() end

  tc.setup({
    backend = {
      mode = "tmux",
      scroll_handler = scroll_fn,
      before_send = before_fn,
      tmux = {
        exit_copy_mode_delay_ms = 5,
      },
    },
    remote = {
      scroll_actions = {
        { "k", rhs_fn },
        { "j", "<C-e>" },
      },
    },
  })

  local cfg = config.get()
  assert_eq(cfg.backend.mode, "tmux", "configured backend.mode")
  assert_eq(cfg.backend.scroll_handler, scroll_fn, "scroll_handler preserved")
  assert_eq(cfg.backend.before_send, before_fn, "before_send preserved")
  assert_eq(cfg.backend.tmux.exit_copy_mode_on_send, true, "deep merge keeps exit_copy_mode_on_send")
  assert_eq(cfg.backend.tmux.exit_copy_mode_delay_ms, 5, "configured exit_copy_mode_delay_ms")
  assert_eq(cfg.remote.scroll_actions[1][2], rhs_fn, "scroll_actions function preserved")
  assert_eq(cfg.remote.scroll_actions[2][2], "<C-e>", "scroll_actions string preserved")
end)

add_test("resolve_target prioritizes vim.b vars and parses term buffer names safely", function()
  local buf = vim.api.nvim_create_buf(false, true)
  local ok, err = pcall(function()
    -- Buffer variable priority over buffer name
    vim.api.nvim_buf_set_name(buf, "term:///tmp//100:tmux attach -t from-name")
    vim.b[buf].tmux_target = "=explicit-target"
    vim.b[buf].tmux_socket = "explicit-sock"
    local r1 = tmux.resolve_target(buf)
    assert(r1 ~= nil, "expected target from vim.b")
    assert_eq(r1.target, "=explicit-target", "vim.b.tmux_target wins")
    assert_eq(r1.socket, "explicit-sock", "vim.b.tmux_socket wins")

    -- Clear socket var -> nil socket while keeping vim.b.tmux_target
    vim.b[buf].tmux_socket = ""
    local r2 = tmux.resolve_target(buf)
    assert(r2 ~= nil, "expected target without socket")
    assert_eq(r2.target, "=explicit-target", "vim.b.tmux_target kept")
    assert_eq(r2.socket, nil, "empty socket becomes nil")

    -- Clear target var -> fallback to buffer name parsing
    vim.b[buf].tmux_target = nil
    vim.b[buf].tmux_socket = nil

    vim.api.nvim_buf_set_name(
      buf,
      "term:///home/user//12345:env -u TMUX tmux -L agent-dock attach-session -t =ad-123"
    )
    local r3 = tmux.resolve_target(buf)
    assert(r3 ~= nil, "expected parsed agent-dock target")
    assert_eq(r3.socket, "agent-dock", "parsed -L socket")
    assert_eq(r3.target, "=ad-123", "parsed -t target")

    vim.api.nvim_buf_set_name(buf, "term:///tmp//12346:tmux attach -t mysess")
    local r4 = tmux.resolve_target(buf)
    assert(r4 ~= nil, "expected parsed attach target")
    assert_eq(r4.socket, nil, "no socket")
    assert_eq(r4.target, "mysess", "parsed mysess")

    vim.api.nvim_buf_set_name(buf, "term:///tmp//12347:/usr/bin/tmux -Lmy-sock a -t'my sess'")
    local r5 = tmux.resolve_target(buf)
    assert(r5 ~= nil, "expected parsed compact flags target")
    assert_eq(r5.socket, "my-sock", "compact -L socket")
    assert_eq(r5.target, "my sess", "quoted compact -t target")

    -- Non-tmux commands and unsupported/malformed invocations must not false-match
    local non_tmux = {
      "term:///tmp//200:vim tmux.lua",
      "term:///tmp//201:echo tmux attach -t foo",
      "term:///tmp//202:bash -c 'tmux attach -t foo'",
      "term:///tmp//203:tmux list-sessions",
      "term:///tmp//204:claude --resume tmux",
      "term:///tmp//205:tmux -S /tmp/custom.sock attach -t mysess",
      "term:///tmp//206:tmux -S/tmp/custom.sock attach -t mysess",
      "term:///tmp//207:tmux attach -t ; echo foo",
      "term:///tmp//208:tmux -L ; attach -t mysess",
      "/tmp/not-a-terminal.lua",
    }
    for _, name in ipairs(non_tmux) do
      vim.api.nvim_buf_set_name(buf, name)
      assert_eq(tmux.resolve_target(buf), nil, "must not match: " .. name)
    end

    -- Single '&' splits shell commands cleanly
    vim.api.nvim_buf_set_name(buf, "term:///tmp//209:tmux attach -t sess&echo foo")
    local r6 = tmux.resolve_target(buf)
    assert(r6 ~= nil, "expected target before single &")
    assert_eq(r6.target, "sess", "single & must terminate target token")
  end)
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then
    error(err, 0)
  end
end)

add_test("normalize_scroll_action maps all remote scroll commands", function()
  local cases = {
    { "<C-y>", "line_up" },
    { "<C-e>", "line_down" },
    { "<C-u>", "halfpage_up" },
    { "<C-d>", "halfpage_down" },
    { "<C-b>", "page_up" },
    { "<PageUp>", "page_up" },
    { "<C-f>", "page_down" },
    { "<PageDown>", "page_down" },
    { "gg", "top" },
    { "Gzb", "bottom" },
    { "G", "bottom" },
    { "line_up", "line_up" },
    { "bottom", "bottom" },
  }
  for _, case in ipairs(cases) do
    assert_eq(tmux.normalize_scroll_action(case[1]), case[2], "normalize " .. case[1])
  end
  assert_eq(tmux.normalize_scroll_action("unknown"), nil, "unknown returns nil")
  assert_eq(tmux.normalize_scroll_action(nil), nil, "nil returns nil")
end)

add_test("scroll generates expected tmux commands and tracks copy-mode state", function()
  local buf = vim.api.nvim_create_buf(false, true)
  local calls = {}
  local next_stdout = "0\n"
  tmux._set_runner(function(args, socket)
    table.insert(calls, { args = args, socket = socket })
    return { code = 0, stdout = next_stdout, stderr = "" }
  end)

  local ok, err = pcall(function()
    vim.b[buf].tmux_socket = "sock-a"
    vim.b[buf].tmux_target = "=ad-1"

    -- Not flagged yet -> ensure_not_in_copy_mode skips without spawning tmux
    assert_eq(tmux.ensure_not_in_copy_mode(buf), false, "skip when not flagged")
    assert_eq(#calls, 0, "no tmux call when not flagged")

    -- Upward scroll uses copy-mode -e fallback and normalizes "=ad-1" -> "=ad-1:"
    assert_eq(tmux.scroll(buf, "<C-u>"), true, "upward scroll handled")
    assert_eq(#calls, 1, "one tmux call for upward scroll")
    assert_eq(calls[1].socket, "sock-a", "socket passed to runner")
    assert_eq(calls[1].args[1], "if-shell", "if-shell command")
    assert_eq(calls[1].args[3], "=ad-1:", "exact session target normalized")
    assert_eq(calls[1].args[5], "#{pane_in_mode}", "pane_in_mode condition")
    assert_true(
      calls[1].args[6]:find("send%-keys %-t '=ad%-1:' %-X halfpage%-up") ~= nil,
      "true branch: " .. calls[1].args[6]
    )
    assert_true(
      calls[1].args[7]:find("copy%-mode %-e %-t '=ad%-1:' ; send%-keys %-t '=ad%-1:' %-X halfpage%-up") ~= nil,
      "false branch: " .. calls[1].args[7]
    )

    -- Downward scroll omits else branch
    assert_eq(tmux.scroll(buf, "line_down"), true, "downward scroll handled")
    assert_eq(#calls, 2, "second tmux call")
    assert_eq(calls[2].args[7], nil, "downward scroll has no else branch")
    assert_true(
      calls[2].args[6]:find("scroll-down", 1, true) ~= nil,
      "downward branch: " .. calls[2].args[6]
    )

    -- After upward scroll, flag is set -> ensure_not_in_copy_mode queries & cancels
    next_stdout = "1\n"
    assert_eq(tmux.ensure_not_in_copy_mode(buf), true, "exits copy-mode when active")
    assert_eq(#calls, 4, "query + cancel calls")
    assert_eq(calls[3].args[1], "display-message", "query command")
    assert_eq(calls[4].args[1], "send-keys", "cancel command")
    assert_eq(calls[4].args[5], "cancel", "cancel arg")

    -- Flag cleared after check -> next unforced call skips
    assert_eq(tmux.ensure_not_in_copy_mode(buf), false, "flag cleared skips")
    assert_eq(#calls, 4, "no extra call")

    -- Forced check queries even when unflagged
    next_stdout = "0\n"
    assert_eq(tmux.ensure_not_in_copy_mode(buf, { force = true }), false, "forced check not in copy-mode")
    assert_eq(#calls, 5, "forced check ran query")

    -- Upward then bottom clears flag
    assert_eq(tmux.scroll(buf, "gg"), true, "top scroll handled")
    assert_eq(tmux.scroll(buf, "Gzb"), true, "bottom scroll handled")
    assert_true(calls[7].args[6]:find("cancel", 1, true) ~= nil, "bottom cancels copy-mode")
    assert_eq(tmux.ensure_not_in_copy_mode(buf), false, "bottom cleared flag")
    assert_eq(#calls, 7, "no query after bottom")

    -- mark_check_needed triggers next unforced check
    tmux.mark_check_needed(buf)
    next_stdout = "0\n"
    assert_eq(tmux.ensure_not_in_copy_mode(buf), false, "mark_check_needed triggers query")
    assert_eq(#calls, 8, "query ran after mark_check_needed")

    -- Failed display-message or failed cancel keeps flag set so next send retries
    tmux.mark_check_needed(buf)
    tmux._set_runner(function(args, socket)
      table.insert(calls, { args = args, socket = socket })
      if args[1] == "display-message" then
        return { code = 1, stdout = "", stderr = "transient error" }
      end
      return { code = 0, stdout = "", stderr = "" }
    end)
    assert_eq(tmux.ensure_not_in_copy_mode(buf), false, "failed query returns false")
    local after_fail_query = #calls
    tmux._set_runner(function(args, socket)
      table.insert(calls, { args = args, socket = socket })
      if args[1] == "display-message" then
        return { code = 0, stdout = "1\n", stderr = "" }
      end
      return { code = 1, stdout = "", stderr = "cancel failed" }
    end)
    assert_eq(tmux.ensure_not_in_copy_mode(buf), false, "failed cancel returns false")
    assert_eq(#calls, after_fail_query + 2, "flag preserved after query failure so cancel was attempted")

    tmux._set_runner(function(args, socket)
      table.insert(calls, { args = args, socket = socket })
      return { code = 0, stdout = "0\n", stderr = "" }
    end)
    assert_eq(tmux.ensure_not_in_copy_mode(buf), false, "flag preserved after cancel failure")
    assert_eq(#calls, after_fail_query + 3, "retry succeeded and cleared flag")
  end)

  tmux.clear_buf(buf)
  tmux._set_runner(nil)
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then
    error(err, 0)
  end
end)

add_test("hook precedence, backend.mode=nvim, and before_send work as specified", function()
  reset_state()
  local events = {}
  local tmux_calls = {}
  tmux._set_runner(function(args, socket)
    table.insert(tmux_calls, { args = args, socket = socket })
    return { code = 0, stdout = "0\n", stderr = "" }
  end)

  local term_buf, _, job = spawn_probe_terminal("hook-probe")
  vim.b[term_buf].tmux_socket = "hook-sock"
  vim.b[term_buf].tmux_target = "=hook-1"

  local ok, err = pcall(function()
    assert_true(tc.set_target(term_buf, { silent = true }), "set target")

    -- 1. Function RHS in scroll_actions beats scroll_handler and tmux
    tc.setup({
      backend = {
        mode = "auto",
        scroll_handler = function(ctx)
          table.insert(events, "handler:" .. ctx.key)
          return ctx.key == "j"
        end,
        before_send = function(ctx)
          table.insert(events, "before:" .. ctx.kind .. ":" .. tostring(ctx.text))
        end,
      },
      remote = {
        scroll_actions = {
          {
            "k",
            function(ctx)
              table.insert(events, "rhs:" .. ctx.key)
            end,
          },
          { "j", "<C-e>" },
          { "<C-u>", "<C-u>" },
        },
      },
    })

    tc.start_remote()
    local opened = vim.wait(1000, function()
      return vim.bo.filetype == "terminal_controller_remote"
    end, 20)
    assert_true(opened, "remote guide opened")

    local header = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
    assert_true(header:find("[tmux]", 1, true) ~= nil, "default header should show [tmux]: " .. header)

    vim.api.nvim_feedkeys("k", "mx", false)
    assert_eq(events[1], "rhs:k", "function RHS ran")
    assert_eq(#tmux_calls, 0, "function RHS prevented tmux call")

    -- 2. backend.scroll_handler returning true handles scroll without tmux
    vim.api.nvim_feedkeys("j", "mx", false)
    assert_eq(events[2], "handler:j", "scroll_handler ran for j")
    assert_eq(#tmux_calls, 0, "scroll_handler returning true prevented tmux call")

    -- 3. backend.scroll_handler returning false falls through to tmux
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-u>", true, false, true), "mx", false)
    assert_eq(events[3], "handler:<C-u>", "scroll_handler ran for <C-u>")
    assert_eq(#tmux_calls, 1, "fallthrough called tmux.scroll")

    -- 4. before_send called on send_text (text) and send_raw_to_buf (raw)
    local count_before = #events
    tc.send_text("abc", { buf = term_buf, submit = false, bracketed_paste = false })
    assert_eq(events[count_before + 1], "before:text:abc", "before_send invoked on send_text")
    assert_eq(terminal.send_raw_to_buf(term_buf, "x"), true, "send_raw_to_buf returns true")
    assert_eq(events[count_before + 2], "before:raw:x", "before_send invoked on send_raw_to_buf")

    -- 4b. exit_copy_mode_on_send = false skips ensure_not_in_copy_mode
    tmux.mark_check_needed(term_buf)
    tc.setup({
      backend = {
        mode = "auto",
        tmux = {
          exit_copy_mode_on_send = false,
          exit_copy_mode_delay_ms = 0,
        },
      },
    })
    local calls_before_skip = #tmux_calls
    tc.send_text("xyz", { buf = term_buf, submit = false, bracketed_paste = false })
    assert_eq(#tmux_calls, calls_before_skip, "exit_copy_mode_on_send=false skips tmux query")

    -- 4c. Error in scroll_handler is caught gracefully and falls through to tmux
    tc.setup({
      backend = {
        mode = "auto",
        scroll_handler = function()
          error("boom")
        end,
      },
    })
    local orig_notify = vim.notify
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.notify = function() end
    local calls_before_err = #tmux_calls
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-u>", true, false, true), "mx", false)
    vim.notify = orig_notify
    assert_eq(#tmux_calls, calls_before_err + 1, "scroll_handler error falls through to tmux")
    tc.close_remote(true)

    -- 5. backend.mode = "nvim" disables tmux backend & [tmux] header
    local calls_before_nvim_mode = #tmux_calls
    tc.setup({
      backend = {
        mode = "nvim",
      },
    })
    tc.start_remote()
    opened = vim.wait(1000, function()
      return vim.bo.filetype == "terminal_controller_remote"
    end, 20)
    assert_true(opened, "remote guide opened in nvim mode")
    local nvim_header = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
    assert_true(nvim_header:find("[tmux]", 1, true) == nil, "nvim mode omits [tmux]: " .. nvim_header)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-u>", true, false, true), "mx", false)
    assert_eq(#tmux_calls, calls_before_nvim_mode, "nvim mode must not call tmux")
  end)

  cleanup_term(term_buf, job)
  reset_state()
  if not ok then
    error(err, 0)
  end
end)

add_test("live tmux copy-mode scroll, preserve on close, and auto-exit on send", function()
  if vim.fn.executable("tmux") ~= 1 then
    print("SKIP: live tmux integration test (tmux not executable)")
    return
  end

  reset_state()
  local socket = string.format("tc-test-%d-%d", vim.fn.getpid(), math.random(1000, 9999))
  local session = "tc-sess"
  local target = "=" .. session
  local out_file = vim.fn.tempname()
  local script_file = vim.fn.tempname()

  local script_f = assert(io.open(script_file, "wb"))
  script_f:write(string.format([[#!/bin/sh
stty -icanon -echo
i=1
while [ "$i" -le 100 ]; do
  printf "LINE_%%03d\n" "$i"
  i=$((i + 1))
done
printf "READY_TMUX\n"
dd bs=1 count=18 >> %q 2>/dev/null
sleep 10
]], out_file))
  script_f:close()
  vim.fn.setfperm(script_file, "rwxr-xr-x")

  local term_buf = nil
  local term_job = nil

  local ok, err = pcall(function()
    local new_res = vim.system({
      "env", "-u", "TMUX", "tmux", "-L", socket,
      "new-session", "-d", "-s", session, "-x", "80", "-y", "12",
      script_file,
    }, { text = true }):wait(3000)
    assert_eq(new_res.code, 0, "failed to create tmux session: " .. (new_res.stderr or ""))

    term_buf, _, term_job = spawn_probe_terminal("tmux-live", {
      "env", "-u", "TMUX", "tmux", "-L", socket, "attach-session", "-t", target,
    })

    -- Wait until tmux pane finishes outputting READY_TMUX
    local pane_ready = vim.wait(5000, function()
      local cap = vim.system({
        "env", "-u", "TMUX", "tmux", "-L", socket, "capture-pane", "-p", "-t", target .. ":",
      }, { text = true }):wait(1000)
      return cap.code == 0 and (cap.stdout or ""):find("READY_TMUX", 1, true) ~= nil
    end, 50)
    assert_true(pane_ready, "tmux pane did not output READY_TMUX")

    vim.b[term_buf].tmux_socket = socket
    vim.b[term_buf].tmux_target = target
    assert_true(tc.set_target(term_buf, { silent = true }), "set live tmux target")

    tc.start_remote()
    local opened = vim.wait(1000, function()
      return vim.bo.filetype == "terminal_controller_remote"
    end, 20)
    assert_true(opened, "remote guide opened for live tmux")
    local header = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
    assert_true(header:find("[tmux]", 1, true) ~= nil, "live header shows [tmux]: " .. header)

    -- Scroll to top via gg -> pane enters copy-mode
    vim.api.nvim_feedkeys("gg", "mx", false)
    local in_mode = vim.wait(2000, function()
      return tmux.is_in_copy_mode(term_buf)
    end, 50)
    assert_true(in_mode, "pane should enter copy-mode after gg")

    -- Close remote with q -> copy-mode MUST stay active
    vim.api.nvim_feedkeys("q", "mx", false)
    local closed = vim.wait(1000, function()
      return vim.bo.filetype ~= "terminal_controller_remote"
    end, 20)
    assert_true(closed, "remote guide should close on q")
    assert_true(tmux.is_in_copy_mode(term_buf), "copy-mode must be preserved after closing remote")

    -- send_text auto-exits copy-mode and delivers payload to the live process
    local payload = "hello_after_scroll"
    tc.send_text(payload, { submit = false, bracketed_paste = false, buf = term_buf })

    local exited = vim.wait(2000, function()
      return not tmux.is_in_copy_mode(term_buf)
    end, 50)
    assert_true(exited, "copy-mode should exit after send_text")

    local received = vim.wait(3000, function()
      return read_file(out_file) == payload
    end, 50)
    assert_true(received, "expected payload in out_file, got: " .. tostring(read_file(out_file)))
  end)

  cleanup_term(term_buf, term_job)
  pcall(function()
    vim.system({ "env", "-u", "TMUX", "tmux", "-L", socket, "kill-server" }, { text = true }):wait(2000)
  end)
  os.remove(out_file)
  os.remove(script_file)
  reset_state()

  if not ok then
    error(err, 0)
  end
end)

local passed = 0
local failed = 0
for _, t in ipairs(tests) do
  local ok, err = pcall(t.fn)
  tmux._set_runner(nil)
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
