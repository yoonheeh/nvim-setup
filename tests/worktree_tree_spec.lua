-- Regression tests for the <leader>gw tree layout (lua/yoonhee/worktree_tree.lua).
-- Run with tests/run.sh. Uses plain folders with task.md files; only the
-- .git file's mtime is read from a worktree, so no git repo is needed.
local T = require("yoonhee.worktree_tree")

local function write(file, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
  vim.fn.writefile(lines, file)
end

local function task(fields, body)
  local lines = { "---" }
  for _, kv in ipairs(fields) do table.insert(lines, kv) end
  table.insert(lines, "---")
  return vim.list_extend(lines, body or {})
end

-- Rows as "prefix .. name" strings, the way the picker draws them.
local function layout(rows)
  return vim.tbl_map(function(r) return r.prefix .. r.name end, rows)
end

describe("worktree_tree", function()
  local dir, wts

  local function add(name, lines)
    local path = dir .. "/worktrees/" .. name
    vim.fn.mkdir(path, "p")
    vim.fn.writefile({ "gitdir: x" }, path .. "/.git")
    if lines then write(path .. "/task.md", lines) end
    table.insert(wts, { path = path, name = "yoonhee/" .. name })
  end

  before_each(function()
    dir = vim.fn.resolve(vim.fn.tempname())
    wts = { { path = dir .. "/repo", name = "devel" } }
  end)
  after_each(function() vim.fn.delete(dir, "rf") end)

  it("reads front matter and body, skipping lines it can't read", function()
    write(dir .. "/t.md", task({ "ticket: ABC-1", "not a field", "title:  Two words ", "url: https://x/ABC-1", "parent:" }, { "", "Handoff", "more" }))
    local t = T.read_task(dir .. "/t.md")
    assert.equals("ABC-1", t.ticket)
    assert.equals("Two words", t.title)
    assert.equals("https://x/ABC-1", t.url)
    assert.is_nil(t.parent)
    assert.same({ "Handoff", "more" }, t.body)
    assert.is_nil(T.read_task(dir .. "/missing.md"))
  end)

  it("nests children under parents, oldest first, main checkout on top", function()
    add("abc-1-root", task({ "created: 2026-11-01" }))
    add("abc-3-late", task({ "parent: abc-1-root", "created: 2026-12-03" }))
    add("abc-2-early", task({ "parent: abc-1-root", "created: 2026-12-02" }))
    add("abc-4-grandkid", task({ "parent: abc-2-early", "created: 2026-12-04" }))
    add("xyz-9-alone", task({ "created: 2026-10-01" }))
    write(dir .. "/worktrees/.archive/def-0-gone.md", task({ "created: 2026-09-01" }))
    add("abc-10-under-gone", task({ "parent: def-0-gone", "created: 2026-09-02" }))
    assert.same({
      "repo",
      "def-0-gone",
      "└─ abc-10-under-gone",
      "xyz-9-alone",
      "abc-1-root",
      "├─ abc-2-early",
      "│  └─ abc-4-grandkid",
      "└─ abc-3-late",
    }, layout(T.build(wts)))
  end)

  it("falls back to the folder name when there is no task.md", function()
    add("abc-1709-slim-os-image")
    add("serviq-lidar-isolation")
    add("wt-44322")
    local rows = T.build(wts)
    assert.equals("ABC-1709", rows[2].ticket)
    assert.equals("slim os image", rows[2].title)
    assert.equals(os.date("%Y-%m-%d"), rows[2].created) -- from the .git file
    assert.is_nil(rows[3].ticket)
    assert.equals("serviq lidar isolation", rows[3].title)
    assert.equals("wt-44322", rows[4].title)
  end)

  it("shows an archived parent only while a live worktree hangs below it", function()
    write(dir .. "/worktrees/.archive/def-1-gone.md", task({ "ticket: DEF-1", "title: Gone", "created: 2026-12-01" }))
    write(dir .. "/worktrees/.archive/def-2-gone-alone.md", task({ "created: 2026-12-01" }))
    add("abc-5-kid", task({ "parent: def-1-gone", "created: 2026-12-02" }))
    local rows = T.build(wts)
    assert.same({ "repo", "def-1-gone", "└─ abc-5-kid" }, layout(rows))
    assert.truthy(rows[2].archived)
    assert.equals("Gone", rows[2].title)
    assert.is_nil(rows[2].wt)
  end)

  it("treats an unknown parent or a parent loop as a tree of its own", function()
    add("abc-6-a", task({ "parent: abc-7-b", "created: 2026-12-01" }))
    add("abc-7-b", task({ "parent: abc-6-a", "created: 2026-12-02" }))
    add("abc-8-c", task({ "parent: nowhere", "created: 2026-12-03" }))
    local names = layout(T.build(wts))
    assert.equals(4, #names)
    for _, n in ipairs({ "abc-6-a", "abc-7-b", "abc-8-c" }) do
      assert.truthy(vim.tbl_contains(names, n) or vim.tbl_contains(names, "└─ " .. n), n)
    end
  end)
end)
