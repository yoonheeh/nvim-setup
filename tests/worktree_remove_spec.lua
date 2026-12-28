-- Regression tests for background worktree removal (lua/yoonhee/worktree_remove.lua,
-- <M-d> in the <leader>gw picker). Run with tests/run.sh. Builds a throwaway
-- repo with a second worktree on its own branch.
local WR = require("yoonhee.worktree_remove")

local function sh(dir, cmd)
  local res = vim.system({ "sh", "-c", cmd }, { cwd = dir, text = true }):wait()
  assert(res.code == 0, cmd .. ": " .. (res.stderr or ""))
  return res.stdout
end

local function branch_exists(repo, branch)
  return vim.system({ "git", "rev-parse", "--verify", "-q", "refs/heads/" .. branch }, { cwd = repo }):wait().code == 0
end

describe("worktree_remove.start", function()
  local dir, main, feat, killed, orig_kill

  before_each(function()
    local claude_tmux = require("yoonhee.claude_tmux")
    orig_kill = claude_tmux.kill
    killed = nil
    claude_tmux.kill = function(name) killed = name end
    dir = vim.fn.resolve(vim.fn.tempname())
    main, feat = dir .. "/main", dir .. "/feat"
    vim.fn.mkdir(main, "p")
    sh(main, "git init -q -b main && git config user.name t && git config user.email t@t"
      .. " && echo a > a.txt && git add . && git commit -qm init"
      .. " && git worktree add -q -b feat-branch " .. feat)
  end)

  after_each(function()
    require("yoonhee.claude_tmux").kill = orig_kill
    for k in pairs(WR._test.messages) do WR._test.messages[k] = nil end
    vim.fn.delete(dir, "rf")
  end)

  it("returns at once, then removes the folder and the branch", function()
    local done = false
    WR.start({ path = feat, name = "feat-branch", branch = "feat-branch" }, function() done = true end)
    assert.truthy(WR.status():find("removing feat%-branch"))
    assert.truthy(vim.wait(5000, function() return done end))
    assert.equals(0, vim.fn.isdirectory(feat))
    assert.equals("", WR.status())
    assert.falsy(branch_exists(main, "feat-branch"))
    vim.wait(100, function() return killed ~= nil end)
    assert.truthy(killed)
  end)

  it("moves task.md to .archive/ when the worktree is removed", function()
    sh(main, "echo task.md >> .git/info/exclude")
    vim.fn.writefile({ "---", "title: Feat", "---" }, feat .. "/task.md")
    local done = false
    WR.start({ path = feat, name = "feat-branch", branch = "feat-branch" }, function() done = true end)
    assert.truthy(vim.wait(5000, function() return done end))
    assert.equals(0, vim.fn.isdirectory(feat))
    assert.same({ "---", "title: Feat", "---" }, vim.fn.readfile(dir .. "/.archive/feat.md"))
  end)

  it("drops the archived task.md again when removal fails", function()
    vim.fn.writefile({ "dirty" }, feat .. "/a.txt")
    vim.fn.writefile({ "---", "title: Feat", "---" }, feat .. "/task.md")
    local done = false
    WR.start({ path = feat, name = "feat-branch", branch = "feat-branch" }, function() done = true end)
    assert.truthy(vim.wait(5000, function() return done end))
    assert.equals(1, vim.fn.filereadable(feat .. "/task.md"))
    assert.equals(0, vim.fn.filereadable(dir .. "/.archive/feat.md"))
  end)

  it("keeps folder and branch when the worktree has uncommitted changes", function()
    vim.fn.writefile({ "dirty" }, feat .. "/a.txt")
    local done = false
    WR.start({ path = feat, name = "feat-branch", branch = "feat-branch" }, function() done = true end)
    assert.truthy(vim.wait(5000, function() return done end))
    assert.truthy(WR.status():find("not removed"))
    assert.equals("❌ feat-branch not removed — uncommitted changes", WR.status())
    assert.equals(1, vim.fn.isdirectory(feat))
    assert.truthy(branch_exists(main, "feat-branch"))
    assert.falsy(killed)
  end)
end)

describe("Bazel discovery", function()
  local dir, glob, executable, pattern, calls
  before_each(function()
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir .. "/repo/pkg", "p")
    vim.fn.mkdir(dir .. "/repo-other", "p")
    glob, executable = vim.fn.glob, vim.fn.executable
    calls = 0
    vim.fn.glob = function(query, ...)
      if not query:find("DO_NOT_BUILD_HERE", 1, true) then return glob(query, ...) end
      calls = calls + 1
      pattern = query
      return { dir .. "/inside", dir .. "/outside" }
    end
    vim.fn.writefile({ dir .. "/repo/pkg" }, dir .. "/inside")
    vim.fn.writefile({ dir .. "/repo-other" }, dir .. "/outside")
  end)

  after_each(function()
    vim.fn.glob, vim.fn.executable = glob, executable
    vim.fn.delete(dir, "rf")
  end)

  it("checks the native cache and ignores neighboring worktrees", function()
    vim.fn.executable = function(cmd) return cmd == "bazel" and 1 or executable(cmd) end
    assert.same({ dir .. "/repo/pkg" }, WR._test.bazel_workspaces_in(dir .. "/repo"))
    local base = vim.uv.os_uname().sysname == "Darwin" and "/private/var/tmp" or vim.env.HOME .. "/.cache/bazel"
    assert.equals(base .. "/_bazel_" .. vim.uv.os_get_passwd().username .. "/*/DO_NOT_BUILD_HERE", pattern)
  end)

  it("skips cache discovery without bazel", function()
    vim.fn.executable = function(cmd) return cmd == "bazel" and 0 or executable(cmd) end
    assert.same({}, WR._test.bazel_workspaces_in(dir .. "/repo"))
    assert.equals(0, calls)
  end)
end)
