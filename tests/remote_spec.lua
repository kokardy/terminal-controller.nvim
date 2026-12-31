local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", msg, tostring(expected), tostring(actual)), 2)
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg, 2)
  end
end

local function find_mapping(mappings, lhs)
  for _, entry in ipairs(mappings or {}) do
    if entry[1] == lhs then
      return entry[2]
    end
  end
  return nil
end

local function open_probe_terminal()
  vim.cmd("enew")
  local term_buf = vim.api.nvim_get_current_buf()
  ---@diagnostic disable-next-line: deprecated
  local chan = vim.fn.termopen({
    "sh",
    "-c",
    'stty -icanon -echo; printf "READY\\n"; dd bs=1 count=7 2>/dev/null | od -An -tx1; printf "\\nDONE\\n"; sleep 5',
  })
  assert_true(chan > 0, "failed to open probe terminal")
  local ready = vim.wait(3000, function()
    local lines = vim.api.nvim_buf_get_lines(term_buf, 0, -1, false)
    return table.concat(lines, "\n"):find("READY", 1, true) ~= nil
  end, 20)
  assert_true(ready, "probe terminal did not become ready")
  return term_buf, chan
end

local function cleanup_terminal(term_buf, chan, tc)
  pcall(tc.close_remote, true)
  if chan and chan > 0 then
    pcall(vim.fn.jobstop, chan)
    pcall(vim.fn.jobwait, { chan }, 1000)
  end
  if term_buf and vim.api.nvim_buf_is_valid(term_buf) then
    pcall(vim.api.nvim_buf_delete, term_buf, { force = true })
  end
end

local tests = {
  {
    name = "defaults include J, K, and <Space>",
    fn = function()
      local config = require("terminal_controller.config")
      local seqs = config.defaults.remote.key_sequences
      assert_eq(find_mapping(seqs, "J"), "\27[B", "J should send Down arrow")
      assert_eq(find_mapping(seqs, "K"), "\27[A", "K should send Up arrow")
      assert_eq(find_mapping(seqs, "<Space>"), " ", "<Space> should send literal space")
    end,
  },
  {
    name = "remote mode sends J, K, and Space with mapleader=<Space>",
    fn = function()
      vim.g.mapleader = " "
      vim.keymap.set("n", "<Space>", "<Nop>", { silent = true })

      local tc = require("terminal_controller")
      tc.setup({})

      local term_buf, chan = open_probe_terminal()
      local ok, err = pcall(function()
        tc.start_remote()
        local opened = vim.wait(1000, function()
          return vim.bo.filetype == "terminal_controller_remote"
        end, 20)
        assert_true(opened, "remote guide window did not open")

        vim.api.nvim_feedkeys("JK ", "mx", false)

        local expected_hex = "1b 5b 42 1b 5b 41 20"
        local received = ""
        local done = vim.wait(3000, function()
          local lines = vim.api.nvim_buf_get_lines(term_buf, 0, -1, false)
          local text = table.concat(lines, " "):gsub("%s+", " ")
          received = text
          return text:find("DONE", 1, true) ~= nil
        end, 20)
        assert_true(done, "timed out waiting for probe terminal output: " .. received)
        assert_true(
          received:find(expected_hex, 1, true) ~= nil,
          string.format("expected hex %q in terminal output, got %q", expected_hex, received)
        )
      end)
      cleanup_terminal(term_buf, chan, tc)
      if not ok then
        error(err, 0)
      end
    end,
  },
  {
    name = "guide window mentions JK and Space:Toggle",
    fn = function()
      local tc = require("terminal_controller")
      tc.setup({})

      local term_buf, chan = open_probe_terminal()
      local ok, err = pcall(function()
        tc.start_remote()
        local opened = vim.wait(1000, function()
          return vim.bo.filetype == "terminal_controller_remote"
        end, 20)
        assert_true(opened, "remote guide window did not open")

        local guide_lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
        local guide_text = table.concat(guide_lines, "\n")
        assert_true(guide_text:find("JK", 1, true) ~= nil, "guide should mention JK: " .. guide_text)
        assert_true(
          guide_text:find("Space:Toggle", 1, true) ~= nil,
          "guide should mention Space:Toggle: " .. guide_text
        )
      end)
      cleanup_terminal(term_buf, chan, tc)
      if not ok then
        error(err, 0)
      end
    end,
  },
  {
    name = "remote shares sticky target with send and s switch updates target",
    fn = function()
      vim.cmd("tabonly!")
      vim.cmd("only!")
      vim.cmd("enew!")
      local tc = require("terminal_controller")
      tc.clear_target(nil, { silent = true })
      tc.setup({})

      local out1 = vim.fn.tempname()
      local out2 = vim.fn.tempname()
      local orig_win = vim.api.nvim_get_current_win()
      vim.cmd("vsplit")
      local win1 = vim.api.nvim_get_current_win()
      vim.cmd("enew")
      local term1 = vim.api.nvim_get_current_buf()
      ---@diagnostic disable-next-line: deprecated
      local chan1 = vim.fn.termopen(
        string.format("stty -icanon -echo; printf 'T1READY\\n'; dd bs=1 count=4096 >> %q 2>/dev/null # claude-r1", out1)
      )
      vim.cmd("vsplit")
      local win2 = vim.api.nvim_get_current_win()
      vim.cmd("enew")
      local term2 = vim.api.nvim_get_current_buf()
      ---@diagnostic disable-next-line: deprecated
      local chan2 = vim.fn.termopen(
        string.format("stty -icanon -echo; printf 'T2READY\\n'; dd bs=1 count=4096 >> %q 2>/dev/null # claude-r2", out2)
      )
      vim.api.nvim_set_current_win(orig_win)

      local function wait_file_eq(path, expected)
        local ok_wait = vim.wait(3000, function()
          local f = io.open(path, "rb")
          if not f then
            return false
          end
          local data = f:read("*a")
          f:close()
          return data == expected
        end, 20)
        local actual = ""
        local f = io.open(path, "rb")
        if f then
          actual = f:read("*a")
          f:close()
        end
        assert_true(ok_wait, string.format("file %s expected %q, got %q", path, expected, actual))
      end

      local orig_select = vim.ui.select
      local orig_notify = vim.notify
      local ok, err = pcall(function()
        vim.wait(3000, function()
          local l1 = table.concat(vim.api.nvim_buf_get_lines(term1, 0, -1, false), "\n")
          local l2 = table.concat(vim.api.nvim_buf_get_lines(term2, 0, -1, false), "\n")
          return l1:find("T1READY", 1, true) ~= nil and l2:find("T2READY", 1, true) ~= nil
        end, 20)

        assert_true(tc.set_target(term1, { silent = true }), "set term1 target")
        tc.send_text("one", { submit = false, bracketed_paste = false })
        wait_file_eq(out1, "one")

        local info1 = tc.get_target_info()
        assert(info1 ~= nil, "expected target info for term1")
        local select_calls = 0
        ---@type integer|(fun(): integer)|nil
        local next_choice = term2
        ---@diagnostic disable-next-line: duplicate-set-field
        vim.ui.select = function(items, _, on_choice)
          select_calls = select_calls + 1
          assert_eq(#items, 2, "switch picker lists both terminals")
          if type(next_choice) == "function" then
            on_choice(next_choice())
          else
            on_choice(next_choice)
          end
        end
        ---@diagnostic disable-next-line: duplicate-set-field
        vim.notify = function() end

        tc.start_remote()
        local opened = vim.wait(1000, function()
          return vim.bo.filetype == "terminal_controller_remote"
        end, 20)
        assert_true(opened, "remote guide window did not open")
        assert_eq(select_calls, 0, "start_remote should reuse sticky target without prompting")

        local expected1 = string.format("(%d/2)", info1.index)
        local first_line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
        assert_true(
          first_line:find(expected1, 1, true) ~= nil,
          string.format("expected %s in guide header: %s", expected1, first_line)
        )

        vim.api.nvim_feedkeys("s", "mx", false)
        vim.wait(500, function()
          return tc.get_target() == term2
        end, 20)
        assert_eq(select_calls, 1, "s key should open switch picker")
        assert_eq(tc.get_target(), term2, "s switch should update sticky target")

        -- send_text follows switched sticky target
        tc.send_text("two", { submit = false, bracketed_paste = false })
        wait_file_eq(out2, "two")

        local info2 = tc.get_target_info()
        assert(info2 ~= nil, "expected target info for term2")
        assert_true(info1.index ~= info2.index, "switched target should have a different index")
        local expected2 = string.format("(%d/2)", info2.index)
        local switched_line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
        assert_true(
          switched_line:find(expected2, 1, true) ~= nil,
          string.format("expected %s in guide header after switch: %s", expected2, switched_line)
        )

        -- Cancel switch keeps saved_target open
        next_choice = nil
        vim.api.nvim_feedkeys("s", "mx", false)
        vim.wait(500, function()
          return vim.bo.filetype == "terminal_controller_remote" and select_calls == 2
        end, 20)
        assert_eq(select_calls, 2, "cancel switch opened picker")
        assert_eq(tc.get_target(), term2, "cancel switch preserves sticky target")
        local after_cancel = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
        assert_true(
          after_cancel:find(expected2, 1, true) ~= nil,
          string.format("expected %s after cancel: %s", expected2, after_cancel)
        )

        -- prompt mode s switch does not overwrite sticky target
        tc.setup({ target = { mode = "prompt" } })
        next_choice = term1
        vim.api.nvim_feedkeys("s", "mx", false)
        vim.wait(500, function()
          return vim.bo.filetype == "terminal_controller_remote" and select_calls == 3
        end, 20)
        assert_eq(tc.get_target(), term2, "prompt mode s switch must not overwrite sticky target")

        -- If choice becomes hidden before callback fires, remote guide must not open
        tc.setup({})
        next_choice = function()
          vim.api.nvim_win_close(win2, true)
          return term2
        end
        vim.api.nvim_feedkeys("s", "mx", false)
        vim.wait(200, function()
          return select_calls == 4
        end, 20)
        assert_true(
          vim.bo.filetype ~= "terminal_controller_remote",
          "remote guide must not open for hidden target after select"
        )
        assert_true(win1 ~= nil, "win1 valid")
      end)

      os.remove(out1)
      os.remove(out2)
      vim.ui.select = orig_select
      vim.notify = orig_notify
      cleanup_terminal(term1, chan1, tc)
      cleanup_terminal(term2, chan2, tc)
      pcall(function()
        vim.cmd("only!")
      end)
      tc.clear_target(nil, { silent = true })
      tc.setup({})
      if not ok then
        error(err, 0)
      end
    end,
  },
  {
    name = "remote guide_lines preserves 2-arg callbacks and passes context as 3rd arg",
    fn = function()
      vim.cmd("tabonly!")
      vim.cmd("only!")
      vim.cmd("enew!")
      local tc = require("terminal_controller")
      tc.clear_target(nil, { silent = true })

      local term_buf, chan = open_probe_terminal()
      local ok, err = pcall(function()
        -- 2-arg callback compatibility
        tc.setup({
          remote = {
            guide_lines = function(buf, short_name)
              return { string.format("LEGACY:%d:%s", buf, short_name) }
            end,
          },
        })
        tc.start_remote()
        local opened = vim.wait(1000, function()
          return vim.bo.filetype == "terminal_controller_remote"
        end, 20)
        assert_true(opened, "remote guide window did not open (2-arg)")
        local l1 = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
        assert_true(l1:find("LEGACY:" .. term_buf .. ":", 1, true) ~= nil, "legacy guide_lines output: " .. l1)
        tc.close_remote(true)

        -- 3-arg callback with context
        ---@type { index: number|nil, total: number }|nil
        local got_ctx = nil
        tc.setup({
          remote = {
            guide_lines = function(buf, _, ctx)
              got_ctx = ctx
              return { string.format("CTX:%d:%d/%d", buf, ctx.index, ctx.total) }
            end,
          },
        })
        tc.start_remote()
        opened = vim.wait(1000, function()
          return vim.bo.filetype == "terminal_controller_remote"
        end, 20)
        assert_true(opened, "remote guide window did not open (3-arg)")
        assert(got_ctx ~= nil, "expected context 3rd arg")
        assert_eq(got_ctx.index, 1, "context.index")
        assert_eq(got_ctx.total, 1, "context.total")
        local l2 = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
        assert_eq(l2, string.format("CTX:%d:1/1", term_buf), "3-arg guide_lines output")
      end)

      cleanup_terminal(term_buf, chan, tc)
      tc.clear_target(nil, { silent = true })
      tc.setup({})
      if not ok then
        error(err, 0)
      end
    end,
  },
}

local passed = 0
local failed = 0

for _, t in ipairs(tests) do
  local ok, err = pcall(t.fn)
  if ok then
    passed = passed + 1
    print("PASS: " .. t.name)
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. t.name .. "\n" .. tostring(err) .. "\n")
  end
end

if failed > 0 then
  io.stderr:write(string.format("Summary: %d passed, %d failed\n", passed, failed))
  vim.cmd("cq 1")
else
  print(string.format("Summary: %d passed, %d failed", passed, failed))
  vim.cmd("qa!")
end
