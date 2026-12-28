-- :PrDiff — the branch's changes as one unified diff, like `gh pr diff`.
-- Opens a read-only buffer in its own tab: every changed file in one scroll,
-- compared with the point where the branch split off its base branch. Unlike
-- `gh pr diff` it also includes uncommitted and untracked files, so it shows
-- what the PR will be once everything is committed.
--
-- One diff tab per worktree: the repo is taken from the tab's cwd (worktree
-- tabs set it with :tcd, see git-worktree.lua), and running it again from
-- the same worktree switches to (and refreshes) that worktree's diff tab.

local M = {}

local function git(root, args)
  local res = vim.system(vim.list_extend({ "git", "-C", root }, args), { text = true }):wait()
  return res.code, res.stdout or "", res.stderr or ""
end

local function toplevel(dir)
  local code, out = git(dir, { "rev-parse", "--show-toplevel" })
  if code ~= 0 then return nil end
  return vim.trim(out)
end

local function ref_exists(root, ref)
  return git(root, { "rev-parse", "--verify", "--quiet", ref .. "^{commit}" }) == 0
end

-- Base branch to compare against: the open PR's base (via gh) if there is
-- one, else the remote's default branch, else origin/main or origin/master.
local function find_base(root)
  if vim.fn.executable("gh") == 1 then
    local res = vim.system({ "gh", "pr", "view", "--json", "baseRefName", "-q", ".baseRefName" },
      { cwd = root, text = true, timeout = 5000 }):wait()
    local name = res.code == 0 and vim.trim(res.stdout or "") or ""
    if name ~= "" and ref_exists(root, "origin/" .. name) then return "origin/" .. name end
  end
  local code, out = git(root, { "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD" })
  if code == 0 and vim.trim(out) ~= "" then return vim.trim(out) end
  for _, ref in ipairs({ "origin/main", "origin/master" }) do
    if ref_exists(root, ref) then return ref end
  end
end

-- Lines of the diff (with a one-line header), or nil and an error message.
local function build(root, base)
  local code, out, err = git(root, { "merge-base", base, "HEAD" })
  if code ~= 0 then return nil, "git merge-base " .. base .. " HEAD failed: " .. vim.trim(err) end
  local mb = vim.trim(out)

  -- Diff from the merge base to the working tree: committed + uncommitted.
  code, out, err = git(root, { "diff", "--no-color", "--no-ext-diff", mb })
  if code ~= 0 then return nil, "git diff failed: " .. vim.trim(err) end
  local text = out

  -- Untracked files: `git diff --no-index` exits 1 when the files differ.
  local _, untracked = git(root, { "ls-files", "--others", "--exclude-standard", "-z" })
  for _, file in ipairs(vim.split(untracked, "\0", { trimempty = true })) do
    local _, patch = git(root, { "diff", "--no-color", "--no-ext-diff", "--no-index", "--", "/dev/null", file })
    text = text .. patch
  end

  local _, branch = git(root, { "rev-parse", "--abbrev-ref", "HEAD" })
  local header = ("# %s vs %s (merge base %s), including uncommitted changes")
    :format(vim.trim(branch), base, mb:sub(1, 7))
  local lines = vim.split(text, "\n", { trimempty = true })
  if #lines == 0 then lines = { "# No changes." } end
  table.insert(lines, 1, header)
  return lines
end

-- The diff buffer carries the mark (b:pr_diff_root), not the tab, so a tab
-- stops counting as a diff tab once the diff buffer is gone from it.
-- Returns the window and buffer showing the diff in `tab`, if any.
local function diff_win(tab)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.b[buf].pr_diff_root then return win, buf end
  end
end

-- Tab, window and buffer showing the diff for `root`, if one is open.
local function find(root)
  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local win, buf = diff_win(tab)
    if win and vim.b[buf].pr_diff_root == root then return tab, win, buf end
  end
end

--- True when `tab` (default: current) shows a :PrDiff buffer.
function M.is_diff_tab(tab)
  if not tab or tab == 0 then tab = vim.api.nvim_get_current_tabpage() end
  return diff_win(tab) ~= nil
end

local function fill(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

-- File and new-side line number under the cursor, or nil (deleted file or
-- outside any file).
local function location_at_cursor(buf)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.api.nvim_buf_get_lines(buf, 0, row, false)
  local file, start, count
  for i = row, 1, -1 do
    local line = lines[i]
    if not start then
      local c = line:match("^@@ %-%d+,?%d* %+(%d+),?%d* @@")
      if c then
        start = tonumber(c)
        count = 0
        for j = i + 1, row - 1 do
          if lines[j]:sub(1, 1) ~= "-" then count = count + 1 end
        end
      end
    end
    local path = line:match("^%+%+%+ b/(.*)$") or line:match("^%+%+%+ (.*)$")
    if path then
      file = path ~= "/dev/null" and path or nil
      break
    end
    if line:match("^diff %-%-git ") then break end -- above the hunks: file header
  end
  if not file then
    -- On a header line (diff --git / index / ---): take the file from below.
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, row - 1, row + 4, false)) do
      local path = line:match("^%+%+%+ b/(.*)$") or line:match("^%+%+%+ (.*)$")
      if path then
        if path ~= "/dev/null" then return path, 1 end
        break
      end
    end
    return nil
  end
  return file, start and (start + count) or 1
end

-- Open the file under the cursor in the worktree's own tab.
local function jump(buf)
  local root = vim.b[buf].pr_diff_root
  local file, lnum = location_at_cursor(buf)
  if not file then
    vim.notify("No file to open here (deleted file?)", vim.log.levels.WARN)
    return
  end
  local target
  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local tab_cwd = vim.fn.getcwd(-1, vim.api.nvim_tabpage_get_number(tab))
    if tab_cwd == root and not M.is_diff_tab(tab) then target = tab break end
  end
  if target then
    vim.api.nvim_set_current_tabpage(target)
  else
    vim.cmd("tabnew")
    vim.cmd("tcd " .. vim.fn.fnameescape(root))
  end
  vim.cmd("edit " .. vim.fn.fnameescape(root .. "/" .. file))
  pcall(vim.api.nvim_win_set_cursor, 0, { lnum, 0 })
  vim.cmd("normal! zz")
end

local function goto_file(dir)
  local flags = dir > 0 and "W" or "bW"
  if vim.fn.search("^diff --git ", flags) == 0 then
    vim.notify(dir > 0 and "Last file" or "First file", vim.log.levels.INFO)
  end
end

local function refresh(buf, root, base)
  local lines, err = build(root, base)
  if not lines then
    vim.notify(err, vim.log.levels.ERROR)
    return
  end
  fill(buf, lines)
end

local function set_keymaps(buf, root, base)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, desc = desc, nowait = true })
  end
  map("q", function() M.close() end, "PR diff: close")
  map("<CR>", function() jump(buf) end, "PR diff: open file at this line")
  map("]f", function() goto_file(1) end, "PR diff: next file")
  map("[f", function() goto_file(-1) end, "PR diff: previous file")
  map("R", function() refresh(buf, root, base) end, "PR diff: refresh")
end

--- Close the current PR diff tab (just the diff buffer if it is the last tab).
function M.close()
  local _, buf = diff_win(vim.api.nvim_get_current_tabpage())
  if not buf then return end
  if #vim.api.nvim_list_tabpages() > 1 then vim.cmd("tabclose") end
  if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
end

--- Open (or switch to and refresh) the PR diff for the current tab's worktree.
---@param base string? branch to compare against; found automatically if nil
function M.open(base)
  local cwd = vim.fn.getcwd() -- respects tab-local :tcd (worktree tabs)
  local root = toplevel(cwd)
  if not root then
    vim.notify("Not in a git repository: " .. cwd, vim.log.levels.WARN)
    return
  end
  base = (base and base ~= "") and base or find_base(root)
  if not base then
    vim.notify("No base branch found (tried the PR's base, origin/HEAD, origin/main, origin/master); "
      .. "pass one: :PrDiff <branch>", vim.log.levels.WARN)
    return
  end
  local lines, err = build(root, base)
  if not lines then
    vim.notify(err, vim.log.levels.ERROR)
    return
  end

  local tab, win, buf = find(root)
  if tab then
    vim.api.nvim_set_current_tabpage(tab)
    vim.api.nvim_set_current_win(win)
    fill(buf, lines)
    set_keymaps(buf, root, base) -- base may have changed
    return
  end

  -- tab split keeps the worktree's cwd (it copies :tcd).
  vim.cmd("tab split")
  buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, buf)
  vim.b[buf].pr_diff_root = root
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "diff"
  pcall(vim.api.nvim_buf_set_name, buf, "prdiff://" .. root)
  fill(buf, lines)
  set_keymaps(buf, root, base)
end

--- From a PR diff tab: close it. Otherwise: open this worktree's PR diff.
function M.toggle()
  if M.is_diff_tab() then
    M.close()
  else
    M.open()
  end
end

function M.setup()
  vim.api.nvim_create_user_command("PrDiff", function(opts)
    M.open(opts.args)
  end, { nargs = "?", desc = "Branch changes as one unified diff, like gh pr diff (optional base branch)" })
  vim.keymap.set("n", "<leader>gv", M.toggle, { desc = "PR diff of this worktree (toggle)" })
end

-- Test seam for headless regression tests (see tests/pr_diff_spec.lua).
M._test = {
  location_at_cursor = location_at_cursor,
  find_base = find_base,
}

return M
