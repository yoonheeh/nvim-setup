-- Lays out the <leader>gw worktree picker (lua/plugins/git-worktree.lua) as
-- trees: each worktree sits under the one it was spun off from.
--
-- Each worktree may have a task.md at its top folder, written by the
-- /spinoff skill (~/.claude/skills/spinoff), starting with a front matter
-- block of plain `key: value` lines:
--
--   ---
--   ticket: ABC-124
--   title: Retry the login request once on timeout
--   url: https://example.atlassian.net/browse/ABC-124
--   parent: abc-123-fix-login    (the parent's folder name)
--   created: 2026-12-08
--   priority: true                (set with <M-p> in the picker)
--   ---
--   (free text: the spinoff handoff)
--
-- Removing a worktree with <M-d> moves its task.md to .archive/<name>.md
-- next to the worktrees (lua/yoonhee/worktree_remove.lua), so a removed
-- parent still shows, dimmed, above its live children.

local M = {}

M.TASK_FILE = "task.md"

-- Front matter fields and body of a task.md, or nil if there is no file.
-- Lines that aren't `key: value` are skipped, so a typo never breaks the picker.
function M.read_task(file)
  local ok, lines = pcall(vim.fn.readfile, file)
  if not ok or #lines == 0 then return nil end
  local fields, body = {}, {}
  local i = 1
  if lines[1] == "---" then
    i = 2
    while i <= #lines and lines[i] ~= "---" do
      local key, val = lines[i]:match("^(%w+):%s*(.-)%s*$")
      if key and val ~= "" then fields[key] = val end
      i = i + 1
    end
    i = i + 1
  end
  for j = i, #lines do table.insert(body, lines[j]) end
  while body[1] == "" do table.remove(body, 1) end
  fields.body = body
  return fields
end

function M.archive_dir(worktree_path)
  return vim.fn.fnamemodify(worktree_path, ":h") .. "/.archive"
end

-- For worktrees without a task.md: `abc-123-fix-login` gives ticket ABC-123
-- and title "fix login".
local function from_name(name)
  local key, rest = name:match("^(%a+%-%d+)%-?(.*)$")
  if key then return key:upper(), rest ~= "" and (rest:gsub("%-", " ")) or name end
  return nil, (name:gsub("%-", " "))
end

-- When the worktree was made: its .git file is written then and never again.
local function created_of(path)
  local st = vim.uv.fs_stat(path .. "/.git")
  return st and os.date("%Y-%m-%d", st.mtime.sec) or ""
end

local function node_for(name, task, extra)
  local key, title = from_name(name)
  task = task or {}
  local node = {
    name = name,
    ticket = task.ticket or key,
    title = task.title or title,
    url = task.url,
    parent = task.parent,
    created = task.created or "",
    priority = task.priority == "true",
    body = task.body or {},
    kids = {},
  }
  return vim.tbl_extend("force", node, extra or {})
end

-- worktrees: list_worktrees() entries ({ path, name, ... }), in git's order;
-- the first is the main checkout. Returns the rows to show, in order:
-- { name, ticket, title, url?, created, priority, parent_node?, body, parent, kids, prefix, wt?, main?, archived?, file? }
-- `wt` is the worktree entry for a live worktree; `archived` rows are removed
-- worktrees kept only because a live worktree hangs below them.
function M.build(worktrees)
  local nodes, order = {}, {}
  local archive_dirs = {}
  for i, wt in ipairs(worktrees) do
    local name = vim.fn.fnamemodify(wt.path, ":t")
    local task = M.read_task(wt.path .. "/" .. M.TASK_FILE)
    local node = node_for(name, task, { wt = wt, main = i == 1 })
    if i > 1 then
      if node.created == "" then node.created = created_of(wt.path) end
      archive_dirs[M.archive_dir(wt.path)] = true
    end
    nodes[name] = node
    table.insert(order, node)
  end
  for dir in pairs(archive_dirs) do
    for _, file in ipairs(vim.fn.glob(dir .. "/*.md", false, true)) do
      local name = vim.fn.fnamemodify(file, ":t:r")
      if not nodes[name] then
        nodes[name] = node_for(name, M.read_task(file), { archived = true, file = file })
        table.insert(order, nodes[name])
      end
    end
  end

  -- Link children to parents; an unknown parent, or one that would make a
  -- loop, leaves the node as a tree of its own.
  local roots = {}
  for _, node in ipairs(order) do
    local parent = node.parent and nodes[node.parent]
    local p, seen = parent, {}
    while p and not seen[p] do
      if p == node then parent = nil; break end
      seen[p] = true
      p = p.parent and nodes[p.parent]
    end
    if parent and not node.main then
      table.insert(parent.kids, node)
      node.parent_node = parent
    else
      table.insert(roots, node)
    end
  end

  -- An archived node is shown only if a live worktree hangs below it.
  local function has_live(node)
    if not node.archived then return true end
    for _, kid in ipairs(node.kids) do
      if has_live(kid) then return true end
    end
    return false
  end
  local function by_date(a, b)
    if (a.main == true) ~= (b.main == true) then return a.main == true end
    if a.created ~= b.created then return a.created < b.created end
    return a.name < b.name
  end

  local rows = {}
  local function walk(list, lead)
    list = vim.tbl_filter(has_live, list)
    table.sort(list, by_date)
    for i, node in ipairs(list) do
      local last = i == #list
      node.prefix = lead == nil and "" or (lead .. (last and "└─ " or "├─ "))
      table.insert(rows, node)
      walk(node.kids, lead == nil and "" or (lead .. (last and "   " or "│  ")))
    end
  end
  walk(roots, nil)
  return rows
end

-- Set `key: value` in the front matter of a task.md, or remove the key when
-- value is nil. Creates the file, or the front matter, if missing; the body
-- is kept as it is.
function M.set_field(file, key, value)
  local ok, lines = pcall(vim.fn.readfile, file)
  if not ok then lines = {} end
  if lines[1] ~= "---" then
    lines = vim.list_extend({ "---", "---" }, lines)
  end
  local close
  for i = 2, #lines do
    if lines[i] == "---" then close = i; break end
  end
  if not close then -- unterminated front matter: close it at the end
    table.insert(lines, "---")
    close = #lines
  end
  for i = close - 1, 2, -1 do
    if lines[i]:match("^" .. key .. ":") then table.remove(lines, i); close = close - 1 end
  end
  if value ~= nil then table.insert(lines, close, key .. ": " .. value) end
  vim.fn.writefile(lines, file)
end

-- ── Inbox ───────────────────────────────────────────────────────────────────
-- The picker lists what needs you first, flat, then every worktree as trees.

M.INBOX = {
  { id = "unread",    title = "📬 Unread" },
  { id = "priority",  title = "⭐ Priority" },
  { id = "attention", title = "❓ Needs your attention" },
}
M.ALL = { id = "all", title = "🌳 All worktrees" }

-- Tools that wait for an answer from you rather than run.
local ASKS_YOU = { AskUserQuestion = true, ExitPlanMode = true }

-- Inbox group of a worktree, or nil. st: { state, tool, ts, unread } of the
-- Claude session in it, or nil; unread: it answered after you last looked.
-- An unread answer comes first even for a priority worktree; once read, the
-- worktree goes back to Priority.
function M.inbox_of(row, st)
  local state = st and st.state
  if state == "done" and st.unread then return "unread" end
  if row.priority then return "priority" end
  if state == "permission" or (state == "tool" and ASKS_YOU[st.tool]) then return "attention" end
end

-- rows: from M.build; status: { [worktree path] = { state, tool, ts } }.
-- Returns the list to show: { header = group } entries and
-- { row = row, inbox = true|nil } entries. The inbox groups come first,
-- flat, leaving out empty ones; then every row from M.build in tree order,
-- so a worktree in the inbox is listed twice. Priority puts the latest
-- change first; "Unread" and "Needs your attention" whoever has waited
-- longest.
function M.listing(rows, status)
  local groups = {}
  for _, row in ipairs(rows) do
    local st = row.wt and status[row.wt.path]
    row.ts = st and st.ts
    local id = row.wt and M.inbox_of(row, st)
    if id then
      groups[id] = groups[id] or {}
      table.insert(groups[id], row)
    end
  end
  local out = {}
  for _, group in ipairs(M.INBOX) do
    local list = groups[group.id]
    if list then
      table.sort(list, function(a, b)
        if a.ts ~= b.ts then
          if not a.ts or not b.ts then return a.ts ~= nil end -- unknown time last
          if group.id ~= "priority" then return a.ts < b.ts end
          return a.ts > b.ts
        end
        return a.name < b.name
      end)
      table.insert(out, { header = group })
      for _, row in ipairs(list) do table.insert(out, { row = row, inbox = true }) end
    end
  end
  table.insert(out, { header = M.ALL })
  for _, row in ipairs(rows) do table.insert(out, { row = row }) end
  return out
end

-- "0m", "12m", "3h", "2d" since ts; "" if unknown.
function M.age(ts, now)
  if not ts then return "" end
  local mins = math.max(0, math.floor(((now or os.time()) - ts) / 60))
  if mins < 60 then return mins .. "m" end
  if mins < 24 * 60 then return math.floor(mins / 60) .. "h" end
  return math.floor(mins / (24 * 60)) .. "d"
end

return M
