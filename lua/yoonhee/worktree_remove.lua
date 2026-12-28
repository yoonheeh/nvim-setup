-- Removes a worktree in the background, for <M-d> in the <leader>gw picker
-- (lua/plugins/git-worktree.lua): Bazel cache, then the worktree folder,
-- then its branch. Nothing blocks the editor and nothing asks again after
-- the one confirmation in the picker. Progress and failures show in the
-- statusline (see M.status, used in lua/plugins/lualine.lua).

local M = {}

local FAIL_MS = 10000 -- how long a failure stays in the statusline

-- { [path] = text } for every removal in progress or recently failed.
local messages = {}

local function refresh()
  vim.schedule(function()
    if package.loaded["lualine"] then require("lualine").refresh() end
  end)
end

local function set_message(path, text, clear_after_ms)
  messages[path] = text
  refresh()
  if clear_after_ms then
    vim.defer_fn(function()
      if messages[path] == text then
        messages[path] = nil
        refresh()
      end
    end, clear_after_ms)
  end
end

-- Statusline text: every removal in progress or recently failed.
function M.status()
  local parts = {}
  for _, text in pairs(messages) do table.insert(parts, text) end
  table.sort(parts)
  return table.concat(parts, "  ")
end

local function strip_slash(path)
  return (path:gsub("/$", ""))
end

-- Bazel keeps each workspace's build output in its own folder under
-- the platform-specific Bazel cache, and removing the worktree leaves it behind.
-- Each of those folders has a DO_NOT_BUILD_HERE file holding the workspace
-- path, so this finds the Bazel workspaces built inside `path`.
local function bazel_workspaces_in(path)
  if vim.fn.executable("bazel") == 0 then return {} end
  local user = vim.uv.os_get_passwd().username
  local found = {}
  local cache = vim.fn.has("mac") == 1 and "/private/var/tmp" or vim.fn.expand("~/.cache/bazel")
  local pattern = cache .. "/_bazel_" .. user .. "/*/DO_NOT_BUILD_HERE"
  for _, marker in ipairs(vim.fn.glob(pattern, false, true)) do
    local ok, lines = pcall(vim.fn.readfile, marker, "", 1)
    local ws = ok and lines[1] and strip_slash(lines[1])
    if ws and (ws == path or vim.startswith(ws, path .. "/")) and vim.fn.isdirectory(ws) == 1 then
      table.insert(found, ws)
    end
  end
  return found
end

local function first_line(s)
  return vim.trim(s or ""):match("[^\n]*") or ""
end

-- Run each step in order, in the background; stop at the first failure.
-- A step is { cmd, cwd, label, optional } where label names it in the
-- failure message; a failed optional step is reported but does not stop.
local function run_steps(steps, on_fail, on_done)
  local i = 0
  local warnings = {}
  local function next_step()
    i = i + 1
    local step = steps[i]
    if not step then return on_done(warnings) end
    vim.system(step.cmd, { cwd = step.cwd, text = true }, function(res)
      if res.code == 0 then return next_step() end
      local why = step.label .. ": " .. first_line(res.stderr ~= "" and res.stderr or res.stdout)
      if step.optional then
        table.insert(warnings, why)
        return next_step()
      end
      on_fail(why)
    end)
  end
  next_step()
end

-- wt: a worktree entry from list_worktrees() in lua/plugins/git-worktree.lua
-- ({ path, name, branch? }). Returns right away; the work runs in the
-- background. Uncommitted changes make `git worktree remove` fail, and then
-- the folder and branch are both kept (no automatic --force). A failed bazel
-- clean or branch delete is reported but the rest still runs.
-- on_done(err) (optional) is called when it finishes: err is nil once the
-- folder is gone, else why it was kept. It runs in a libuv callback (wrap it
-- with vim.schedule_wrap to touch the editor).
function M.start(wt, on_done)
  on_done = on_done or function() end
  local path, name = wt.path, wt.name
  -- Name it now: it is built from the real path, which is gone after removal.
  local claude_tmux = require("yoonhee.claude_tmux")
  local claude_session = claude_tmux.session_name(path)
  -- The repo's shared .git folder outlives the worktree, so both git steps
  -- run against it, whichever folder Neovim is in.
  local common = vim.fn.systemlist({ "git", "-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir" })[1]
  if vim.v.shell_error ~= 0 or not common then
    set_message(path, "❌ " .. name .. " not removed — not a git worktree", FAIL_MS)
    return on_done("not a git worktree")
  end

  local steps = {}
  for _, ws in ipairs(bazel_workspaces_in(path)) do
    table.insert(steps, { cmd = { "bazel", "clean", "--expunge" }, cwd = ws, label = "bazel clean", optional = true })
  end
  table.insert(steps, { cmd = { "git", "--git-dir=" .. common, "worktree", "remove", path }, label = "git worktree remove" })
  if wt.branch then -- detached HEAD: no branch to delete
    table.insert(steps, { cmd = { "git", "--git-dir=" .. common, "branch", "-D", wt.branch }, label = "git branch -D", optional = true })
  end

  -- Keep task.md (lua/yoonhee/worktree_tree.lua) so the picker can still show
  -- this worktree above its children. Copied now, dropped again on failure.
  local tree = require("yoonhee.worktree_tree")
  local task = strip_slash(path) .. "/" .. tree.TASK_FILE
  local archived
  if vim.uv.fs_stat(task) then
    local dir = tree.archive_dir(strip_slash(path))
    vim.fn.mkdir(dir, "p")
    archived = dir .. "/" .. vim.fn.fnamemodify(strip_slash(path), ":t") .. ".md"
    if not vim.uv.fs_copyfile(task, archived) then archived = nil end
  end

  set_message(path, "🧹 removing " .. name)
  run_steps(steps, function(why)
    if archived then os.remove(archived) end
    -- git's message repeats the full path; too long for the statusline.
    why = why:gsub("^git worktree remove: fatal: .- contains modified or untracked files.*", "uncommitted changes")
    set_message(path, "❌ " .. name .. " not removed — " .. why, FAIL_MS)
    on_done(why)
  end, function(warnings)
    vim.schedule(function() claude_tmux.kill(claude_session) end) -- stop a Claude left running in the deleted folder
    if #warnings > 0 then
      set_message(path, "❗ removed " .. name .. " — " .. table.concat(warnings, "; "), FAIL_MS)
    else
      messages[path] = nil
      refresh()
      vim.schedule(function() vim.notify("Removed worktree " .. name) end)
    end
    on_done()
  end)
end

M.FAIL_MS = FAIL_MS
M._test = { messages = messages, bazel_workspaces_in = bazel_workspaces_in }

return M
