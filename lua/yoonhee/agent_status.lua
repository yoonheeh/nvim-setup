local codex = require("yoonhee.codex_status")
local M = {}

function M.codex_name(dir)
  return "codex-" .. vim.fn.sha256(vim.uv.fs_realpath(dir) or dir)
end

local function spinoff_name(dir)
  return "codex" .. dir:gsub("[^%w]", "-")
end

function M.codex_sessions()
  local lines = codex.tmux({ "list-sessions", "-F", table.concat({
    "#{session_name}", "#{session_attached}", "#{pane_id}", "#{pane_height}",
    "#{window_activity}", "#{@nvim_codex_seen}", "#{session_path}",
  }, "\t") })
  local sessions = {}
  for _, line in ipairs(lines or {}) do
    local name, attached, pane, height, ts, seen, path =
      line:match("^(.-)\t(%d+)\t(%%%d+)\t(%d+)\t(%d*)\t(.-)\t(.*)$")
    if name then
      table.insert(sessions, { name = name, attached = tonumber(attached) > 0, path = path,
        pane = pane, height = tonumber(height), ts = tonumber(ts), seen = seen })
    end
  end
  return sessions
end

-- Prefer the hashed name. Older spinoff names can collide, so verify their cwd.
function M.codex_target(dir, sessions)
  local name = M.codex_name(dir)
  local legacy
  for _, s in ipairs(sessions) do
    if s.name == name then return name end
    if s.name == spinoff_name(dir) and s.path == dir then legacy = s.name end
  end
  return legacy or name
end

-- Index physical paths once per refresh. A directory can have nested worktrees.
local function worktree_index(paths)
  local directories, hashes = {}, {}
  for _, wt in ipairs(paths) do
    local dir = vim.uv.fs_realpath(wt) or wt
    directories[dir] = wt
    hashes[M.codex_name(dir)] = wt
  end
  return function(session, provider)
    if provider == "Codex" and hashes[session.name] then return hashes[session.name] end
    if not session.path or session.path:sub(1, 1) ~= "/" then return end
    local dir = vim.uv.fs_realpath(session.path) or session.path
    while dir do
      if directories[dir] then return directories[dir] end
      local parent = vim.fs.dirname(dir)
      if parent == dir then break end
      dir = parent
    end
  end
end

-- Show a pending question before unread replies, then active work.
local function rank(st)
  if require("yoonhee.worktree_tree").inbox_of({}, st) == "attention" then return 5 end
  if st.unread then return 4 end
  if st.state == "working" or st.state == "tool" then return 3 end
  if st.state == "done" then return 2 end
  return 1
end

local function apply(dst, src)
  if src.state and rank(src) > rank(dst) then
    dst.state, dst.tool, dst.unread, dst.ts = src.state, src.tool, src.unread, src.ts
  end
end

function M.by_worktree(paths)
  local status = require("yoonhee.claude_status").by_worktree(paths)
  for _, st in pairs(status) do
    st.providers = { "Claude" }
    st.Claude = { state = st.state, tool = st.tool, unread = st.unread }
  end
  local owner = worktree_index(paths)
  local function add(label, sessions)
    for _, session in ipairs(sessions) do
      local wt = owner(session, label)
      if wt then
        local st = status[wt] or { state = "session", providers = {} }
        status[wt] = st
        if not st[label] then table.insert(st.providers, label) end
        st[label] = st[label] or { count = 0, attached = 0 }
        local info = st[label]
        apply(info, session)
        apply(st, session)
        info.count = info.count + 1
        if session.attached then info.attached = info.attached + 1 end
      end
    end
  end
  local sessions = vim.tbl_filter(function(s) return owner(s, "Codex") ~= nil end, M.codex_sessions())
  codex.refresh(sessions)
  add("Codex", sessions)
  local opencode = require("yoonhee.opencode_tmux")
  add("OpenCode", opencode.list())
  return status
end

return M
