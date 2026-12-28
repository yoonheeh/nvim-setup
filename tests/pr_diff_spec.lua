-- Regression tests for :PrDiff (lua/yoonhee/pr_diff.lua, plenary busted
-- style). Run with tests/run.sh. Builds a throwaway repo with a second
-- worktree; origin/main is a plain ref, so no remote or network is needed.
local PD = require("yoonhee.pr_diff")
local T = PD._test

local function sh(dir, cmd)
  local res = vim.system({ "sh", "-c", cmd }, { cwd = dir, text = true }):wait()
  assert(res.code == 0, cmd .. ": " .. (res.stderr or ""))
end

local function buf_text()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

-- Line number of the first buffer line matching `pat`.
local function find_line(pat)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if l:match(pat) then return i end
  end
end

describe(":PrDiff", function()
  local dir, main, feat, orig_executable

  before_each(function()
    orig_executable = vim.fn.executable
    -- No gh lookups: base comes from origin/HEAD or origin/main.
    vim.fn.executable = function(name)
      if name == "gh" then return 0 end
      return orig_executable(name)
    end
    dir = vim.fn.resolve(vim.fn.tempname())
    main, feat = dir .. "/main", dir .. "/feat"
    vim.fn.mkdir(main, "p")
    sh(main, table.concat({
      "git init -q -b main",
      "git config user.name t && git config user.email t@t",
      "printf 'one\\ntwo\\nthree\\nfour\\n' > a.txt && echo keep > gone.txt",
      "git add . && git commit -qm init",
      "git update-ref refs/remotes/origin/main HEAD",
      "git worktree add -q -b feat ../feat",
    }, " && "))
    -- feat: one commit, one uncommitted edit, one untracked file.
    sh(feat, table.concat({
      "printf 'one\\nTWO\\nthree\\nfour\\n' > a.txt && git rm -q gone.txt",
      "git commit -qam 'feat commit'",
      "printf 'one\\nTWO\\nthree\\nfour\\nfive\\n' > a.txt",
      "echo hello > new.txt",
    }, " && "))
    -- main: an uncommitted edit of its own, never part of feat's diff.
    sh(main, "echo main-only >> a.txt")
  end)

  after_each(function()
    vim.fn.executable = orig_executable
    vim.cmd("silent! tabonly!")
    vim.cmd("silent! %bwipeout!")
    vim.fn.delete(dir, "rf")
  end)

  it("shows commits, uncommitted and untracked changes since the merge base", function()
    vim.cmd("tcd " .. feat)
    PD.open()
    assert.is_true(PD.is_diff_tab())
    assert.equals("diff", vim.bo.filetype)
    local text = buf_text()
    assert.truthy(text:find("^# feat vs origin/main"))
    assert.truthy(text:find("\n%+TWO"))                    -- committed
    assert.truthy(text:find("\n%+five"))                   -- uncommitted
    assert.truthy(text:find("diff --git a/new.txt b/new.txt", 1, true)) -- untracked
    assert.truthy(text:find("deleted file mode", 1, true)) -- gone.txt
    assert.falsy(text:find("main-only", 1, true))
    assert.is_false(vim.bo.modifiable)
  end)

  it("keeps one diff tab per worktree", function()
    vim.cmd("tcd " .. main)
    local main_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd("tabnew | tcd " .. feat)
    vim.cmd("edit " .. main .. "/a.txt") -- a buffer from the other worktree
    local feat_tab = vim.api.nvim_get_current_tabpage()

    PD.toggle()
    local feat_diff = vim.api.nvim_get_current_tabpage()
    assert.truthy(buf_text():find("\n%+five"))

    vim.api.nvim_set_current_tabpage(main_tab)
    PD.toggle()
    local main_diff = vim.api.nvim_get_current_tabpage()
    assert.are_not.equal(feat_diff, main_diff)
    assert.truthy(buf_text():find("main-only", 1, true))
    assert.equals(4, #vim.api.nvim_list_tabpages())

    -- Again from feat's tab: back to the same diff tab, refreshed.
    sh(feat, "echo six >> a.txt")
    vim.api.nvim_set_current_tabpage(feat_tab)
    PD.toggle()
    assert.equals(feat_diff, vim.api.nvim_get_current_tabpage())
    assert.truthy(buf_text():find("\n%+six"))
    assert.equals(4, #vim.api.nvim_list_tabpages())

    -- From a diff tab, toggle closes it and leaves the other one alone.
    PD.toggle()
    assert.is_false(vim.api.nvim_tabpage_is_valid(feat_diff))
    assert.is_true(vim.api.nvim_tabpage_is_valid(main_diff))
  end)

  it("maps the cursor line to the file and new-side line number", function()
    vim.cmd("tcd " .. feat)
    PD.open()
    local buf = vim.api.nvim_get_current_buf()
    local function at(pat)
      vim.api.nvim_win_set_cursor(0, { find_line(pat), 0 })
      return T.location_at_cursor(buf)
    end
    assert.same({ "a.txt", 2 }, { at("^%+TWO$") })
    assert.same({ "a.txt", 5 }, { at("^%+five$") })
    assert.same({ "a.txt", 2 }, { at("^%-two$") })     -- removed line: where it was
    assert.same({ "a.txt", 1 }, { at("^diff %-%-git a/a.txt") })
    assert.same({ "new.txt", 1 }, { at("^%+hello$") })
    assert.is_nil(at("^%-keep$"))                      -- deleted file
  end)

  it("<CR> opens the file at that line in the worktree's own tab", function()
    vim.cmd("tcd " .. feat)
    local feat_tab = vim.api.nvim_get_current_tabpage()
    PD.open()
    vim.api.nvim_win_set_cursor(0, { find_line("^%+five$"), 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
    assert.equals(feat_tab, vim.api.nvim_get_current_tabpage())
    assert.equals(feat .. "/a.txt", vim.api.nvim_buf_get_name(0))
    assert.equals(5, vim.api.nvim_win_get_cursor(0)[1])
  end)

  it("uses an explicit base branch", function()
    sh(main, "git update-ref refs/remotes/origin/other HEAD~0")
    vim.cmd("tcd " .. feat)
    PD.open("origin/other")
    assert.truthy(buf_text():find("^# feat vs origin/other"))
  end)

  it("prefers origin/HEAD over origin/main", function()
    sh(main, "git update-ref refs/remotes/origin/devel HEAD && "
      .. "git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/devel")
    assert.equals("origin/devel", T.find_base(feat))
  end)
end)
