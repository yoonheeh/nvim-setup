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

  describe("listing", function()
    -- Headings and row names, the way the picker lists them; inbox rows get "> ".
    local function listing(items)
      return vim.tbl_map(function(i)
        if i.header then return "# " .. i.header.id end
        return (i.inbox and "> " or i.row.prefix) .. i.row.name
      end, items)
    end

    it("puts priority and waiting worktrees first, then every worktree as trees", function()
      add("abc-1-asks", task({ "created: 2026-12-01" }))
      add("abc-2-asked-later", task({ "parent: abc-1-asks", "created: 2026-12-02" }))
      add("abc-3-tool", task({ "parent: abc-1-asks", "created: 2026-12-03" }))
      add("abc-4-question", task({ "created: 2026-12-04" }))
      add("abc-5-starred-old", task({ "priority: true", "created: 2026-12-05" }))
      add("abc-6-starred-new", task({ "priority: true", "parent: abc-5-starred-old", "created: 2026-12-06" }))
      local p = function(n) return dir .. "/worktrees/" .. n end
      local status = {
        [p("abc-1-asks")] = { state = "permission", ts = 100 },
        [p("abc-2-asked-later")] = { state = "permission", ts = 200 },
        [p("abc-3-tool")] = { state = "tool", tool = "Bash", ts = 300 },
        [p("abc-4-question")] = { state = "tool", tool = "AskUserQuestion", ts = 150 },
        [p("abc-5-starred-old")] = { state = "permission", ts = 100 }, -- priority wins
        [p("abc-6-starred-new")] = { state = "done", ts = 400 },
      }
      local items = T.listing(T.build(wts), status)
      assert.same({
        "# priority", "> abc-6-starred-new", "> abc-5-starred-old",
        "# attention", "> abc-1-asks", "> abc-4-question", "> abc-2-asked-later",
        "# all",
        "repo",
        "abc-1-asks", "├─ abc-2-asked-later", "└─ abc-3-tool",
        "abc-4-question",
        "abc-5-starred-old", "└─ abc-6-starred-new",
      }, listing(items))
      assert.equals(items[2].row, items[#items].row) -- the same worktree, listed twice
    end)

    it("lists unread answers first, longest unread first, even for priority worktrees", function()
      add("abc-1-read", task({ "priority: true", "created: 2026-12-01" }))
      add("abc-2-unread-new", task({ "created: 2026-12-02" }))
      add("abc-3-unread-old", task({ "created: 2026-12-03" }))
      add("abc-4-asks", task({ "created: 2026-12-04" }))
      add("abc-5-starred", task({ "priority: true", "created: 2026-12-05" }))
      local p = function(n) return dir .. "/worktrees/" .. n end
      local status = {
        [p("abc-1-read")] = { state = "done", ts = 100 },
        [p("abc-2-unread-new")] = { state = "done", ts = 300, unread = true },
        [p("abc-3-unread-old")] = { state = "done", ts = 200, unread = true },
        [p("abc-4-asks")] = { state = "permission", ts = 400 },
        [p("abc-5-starred")] = { state = "done", ts = 500, unread = true }, -- unread wins
      }
      local items = T.listing(T.build(wts), status)
      assert.same({
        "# unread", "> abc-3-unread-old", "> abc-2-unread-new", "> abc-5-starred",
        "# priority", "> abc-1-read",
        "# attention", "> abc-4-asks",
        "# all",
        "repo", "abc-1-read", "abc-2-unread-new", "abc-3-unread-old", "abc-4-asks", "abc-5-starred",
      }, listing(items))
    end)

    it("leaves out empty inbox groups and keeps removed parents in the tree", function()
      write(dir .. "/worktrees/.archive/def-1-gone.md", task({ "created: 2026-12-01" }))
      add("abc-1-kid", task({ "parent: def-1-gone", "created: 2026-12-02" }))
      local items = T.listing(T.build(wts), { [dir .. "/worktrees/abc-1-kid"] = { state = "done", ts = 1 } })
      assert.same({ "# all", "repo", "def-1-gone", "└─ abc-1-kid" }, listing(items))
      assert.equals("def-1-gone", items[4].row.parent_node.name)
    end)

    it("formats the age of Claude's state", function()
      assert.equals("", T.age(nil, 1000))
      assert.equals("0m", T.age(1000, 1030))
      assert.equals("12m", T.age(0, 12 * 60))
      assert.equals("3h", T.age(0, 3 * 3600 + 59))
      assert.equals("2d", T.age(0, 2 * 86400))
    end)
  end)

  describe("set_field", function()
    it("adds, replaces and removes a field, keeping the rest", function()
      local f = dir .. "/t.md"
      write(f, task({ "ticket: ABC-1" }, { "", "body" }))
      T.set_field(f, "priority", "true")
      assert.same(task({ "ticket: ABC-1", "priority: true" }, { "", "body" }), vim.fn.readfile(f))
      T.set_field(f, "priority", "later")
      assert.same(task({ "ticket: ABC-1", "priority: later" }, { "", "body" }), vim.fn.readfile(f))
      T.set_field(f, "priority", nil)
      assert.same(task({ "ticket: ABC-1" }, { "", "body" }), vim.fn.readfile(f))
    end)

    it("creates the file, or front matter above an existing body", function()
      vim.fn.mkdir(dir, "p") -- the worktree folder; always there in real use
      T.set_field(dir .. "/new.md", "priority", "true")
      assert.same(task({ "priority: true" }), vim.fn.readfile(dir .. "/new.md"))
      write(dir .. "/plain.md", { "just notes" })
      T.set_field(dir .. "/plain.md", "priority", "true")
      assert.same(task({ "priority: true" }, { "just notes" }), vim.fn.readfile(dir .. "/plain.md"))
      assert.truthy(T.read_task(dir .. "/plain.md").priority == "true")
    end)
  end)
end)
