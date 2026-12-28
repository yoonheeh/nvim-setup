local status = require("yoonhee.claude_status")
local tmux = require("yoonhee.claude_tmux")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h")
local processes, panes, original_dir = status.processes, tmux.pane_pids, status.STATUS_DIR

describe("Claude status for <leader>gw", function()
  local dir, wt, child
  local function record(pid, state, cwd)
    local file = status.STATUS_DIR .. "/" .. pid .. ".json"
    vim.fn.writefile({ vim.json.encode({ pid = pid, state = state, cwd = cwd or wt }) }, file)
    return file
  end

  before_each(function()
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    dir = vim.uv.fs_realpath(dir)
    wt = dir .. "/work tree"
    vim.fn.mkdir(wt)
    status.STATUS_DIR = dir .. "/nvim-claude-status"
    vim.fn.mkdir(status.STATUS_DIR)
    tmux.pane_pids = function() return {} end
  end)

  after_each(function()
    if child then child:kill(9); child:wait(); child = nil end
    status.processes, tmux.pane_pids, status.STATUS_DIR = processes, panes, original_dir
    vim.fn.delete(dir, "rf")
  end)

  it("finds a native process, records its PID through a shell, and maps it to a parent pane", function()
    -- A real executable gives ps, pgrep and /proc the same name as the CLI.
    local src = dir .. "/fixture.c"
    vim.fn.writefile({
      "#include <stdlib.h>", "#include <unistd.h>",
      "int main(void) {",
      [[  if (system("sh -c '\"$HOOK\"; exit $?'") != 0) return 1;]],
      "  sleep(30); return 0; }",
    }, src)
    local exe = dir .. "/claude"
    local build = vim.system({ "cc", src, "-o", exe }):wait()
    assert.equals(0, build.code, build.stderr)
    child = vim.system({ exe }, {
      cwd = wt, env = { XDG_STATE_HOME = dir, HOOK = root .. "/scripts/claude-status-hook.sh" },
      stdin = vim.json.encode({ session_id = "fixture", hook_event_name = "PermissionRequest", cwd = wt }),
    })
    local file = status.STATUS_DIR .. "/fixture.json"
    assert.is_true(vim.wait(5000, function() return vim.fn.filereadable(file) == 1 end))
    assert.equals(child.pid, vim.json.decode(vim.fn.readfile(file)[1]).pid)
    local live = processes()
    assert.equals(wt, live and live[child.pid])
    -- Restrict the picker to the test process even if the user has Claude running.
    status.processes = function() return { [child.pid] = wt } end
    tmux.pane_pids = function() return { [vim.fn.getpid()] = tmux.session_name(dir) } end
    assert.equals("permission", status.by_worktree({ dir, wt })[dir].state)
  end)

  it("prioritizes permission prompts and matches the most specific worktree", function()
    status.processes = function() return { [1111111] = wt, [2222222] = wt } end
    record(1111111, "tool")
    record(2222222, "permission", wt .. "/subdir")
    local found = status.by_worktree({ dir, wt })
    assert.is_nil(found[dir])
    assert.equals("permission", found[wt].state)
  end)

  it("keeps a live session without a known PID by matching its directory", function()
    status.processes = function() return { [1111111] = wt } end
    record(0, "working")
    assert.equals("working", status.by_worktree({ wt })[wt].state)
  end)

  it("removes stale status after a successful empty process scan", function()
    status.processes = function() return {} end
    local file = record(123, "working")
    assert.same({}, status.by_worktree({ wt }))
    assert.equals(0, vim.fn.filereadable(file))
  end)

  it("preserves status on lookup failure and recovers on the next refresh", function()
    status.processes = function() return nil end
    local file = record(1111111, "tool")
    assert.same({}, status.by_worktree({ wt }))
    assert.equals(1, vim.fn.filereadable(file))
    status.processes = function() return { [1111111] = wt } end
    assert.equals("tool", status.by_worktree({ wt })[wt].state)
  end)
end)

-- Exercise both discovery paths on every host in addition to the native test.
describe("process lookup failures", function()
  local dir, path, has, glob, stat
  before_each(function()
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    path, has, glob, stat = vim.env.PATH, vim.fn.has, vim.fn.glob, vim.uv.fs_stat
  end)

  after_each(function()
    vim.env.PATH, vim.fn.has, vim.fn.glob, vim.uv.fs_stat = path, has, glob, stat
    vim.fn.delete(dir, "rf")
  end)

  it("distinguishes incomplete macOS lsof results from no matching processes", function()
    vim.fn.has = function(feature) return feature == "mac" and 1 or has(feature) end
    local function command(name, body)
      local file = dir .. "/" .. name
      vim.fn.writefile({ "#!/bin/sh", body }, file)
      assert(vim.uv.fs_chmod(file, 448))
    end
    vim.env.PATH = dir
    assert.is_nil(processes())
    command("pgrep", "echo 101; echo 102")
    command("lsof", "echo p101; echo fcwd; echo 'n/work tree'")
    assert.is_nil(processes())
    command("pgrep", "exit 1")
    assert.same({}, processes())
  end)

  it("retries an unreadable Linux cwd and ignores unrelated processes", function()
    vim.fn.has = function(feature) return feature == "mac" and 0 or has(feature) end
    local pid = dir .. "/101"
    vim.fn.mkdir(pid)
    vim.fn.writefile({ "claude" }, pid .. "/comm")
    vim.uv.fs_stat = function(file, ...)
      if file == "/proc/self" then return stat(dir) end
      return stat(file, ...)
    end
    vim.fn.glob = function(pattern, ...)
      if pattern == "/proc/[0-9]*" then return { pid } end
      return glob(pattern, ...)
    end
    assert.is_nil(processes())
    assert(vim.uv.fs_symlink(dir, pid .. "/cwd"))
    assert.same({ [101] = dir }, processes())
    vim.fn.writefile({ "unrelated" }, pid .. "/comm")
    assert.same({}, processes())
  end)
end)
