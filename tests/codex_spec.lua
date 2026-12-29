local agents = require("yoonhee.agent_status")
local codex = require("yoonhee.codex")
local status = require("yoonhee.codex_status")
codex.setup()

describe(":Codex", function()
  local original, calls, dir, cwd, windows
  before_each(function()
    cwd = vim.fn.getcwd()
    dir = vim.fn.tempname() .. " project"
    vim.fn.mkdir(dir .. "/sub", "p")
    dir = vim.uv.fs_realpath(dir)
    vim.cmd.cd(vim.fn.fnameescape(dir))
    calls, windows = {}, {}
    original = { sessions = agents.codex_sessions, executable = vim.fn.executable, termopen = vim.fn.termopen }
    original.mark_seen = status.mark_seen
    status.mark_seen = function(name) original.seen = name end
    agents.codex_sessions = function() return {} end
    vim.fn.executable = function() return 1 end
    vim.fn.termopen = function(cmd, opts)
      table.insert(calls, { cmd = cmd, opts = opts })
      table.insert(windows, vim.api.nvim_get_current_win())
      return 1
    end
  end)

  after_each(function()
    agents.codex_sessions = original.sessions
    vim.fn.executable, vim.fn.termopen = original.executable, original.termopen
    for _, win in ipairs(windows) do
      if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    end
    status.mark_seen = original.mark_seen
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    vim.fn.delete(dir, "rf")
  end)

  it("toggles the float and reconnects without passing arguments through a shell", function()
    vim.cmd([[Codex --model test]])
    local cmd = calls[1].cmd
    assert.equals("editor", vim.api.nvim_win_get_config(windows[1]).relative)
    assert.equals("nvim-codex", cmd[3])
    assert.equals(1, vim.fn.filereadable(cmd[5]))
    assert.equals("new-session", cmd[6])
    assert.equals("-A", cmd[7])
    assert.equals(dir, cmd[11])
    assert.equals("--model", cmd[13])
    assert.equals("test", cmd[14])
    vim.cmd("Codex")
    assert.is_false(vim.api.nvim_win_is_valid(windows[1]))
    assert.equals(cmd[9], original.seen)
    vim.cmd("Codex")
    assert.equals(cmd[9], calls[2].cmd[9])
    calls[1].opts.on_exit(1, 0)
    vim.wait(20)
    assert.is_true(vim.api.nvim_win_is_valid(windows[2]))
  end)

  it("reconnects to a spinoff session started in the same directory", function()
    local legacy = "codex" .. dir:gsub("[^%w]", "-")
    agents.codex_sessions = function() return { { name = legacy, path = dir } } end
    vim.cmd("Codex")
    assert.equals(legacy, calls[1].cmd[9])
  end)

  it("uses a separate session in another directory", function()
    vim.cmd("Codex")
    vim.cmd("Codex")
    vim.cmd("cd sub")
    vim.cmd("Codex")
    assert.are_not.equal(calls[1].cmd[9], calls[2].cmd[9])
    assert.equals(dir .. "/sub", calls[2].cmd[11])
  end)
end)
