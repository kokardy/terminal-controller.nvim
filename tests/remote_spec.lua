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
