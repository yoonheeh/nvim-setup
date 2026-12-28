-- ── Claude status ───────────────────────────────────────────────────────────
-- scripts/claude-status-hook.sh (registered as a Claude Code hook in
-- ~/.claude/settings.json) writes one JSON file per session into STATUS_DIR.
-- Sessions started before the hook was installed have no file; for those we
-- fall back to guessing from the tail of the session transcript.

local M = {}
M.STATUS_DIR = (vim.env.XDG_STATE_HOME or vim.fn.expand("~/.local/state")) .. "/nvim-claude-status"

-- When several sessions share a worktree, show the one that most needs you.
local PRIORITY = { permission = 4, tool = 3, working = 2, done = 1, none = 0 }

local function strip_slash(path)
  return (path:gsub("/$", ""))
end

-- { [pid] = cwd } for every process named `claude`.
function M.processes()
  local procs = {}
  if vim.fn.has("mac") == 1 then
    if vim.fn.executable("pgrep") == 0 or vim.fn.executable("lsof") == 0 then return nil end
    local pids = vim.fn.systemlist({ "pgrep", "-x", "-u", tostring(vim.uv.getuid()), "claude" })
    if vim.v.shell_error == 1 then return procs end -- no matches
    if vim.v.shell_error ~= 0 then return nil end
    local fields = vim.fn.systemlist({ "lsof", "-a", "-p", table.concat(pids, ","), "-d", "cwd", "-Fn" })
    if vim.v.shell_error ~= 0 then return nil end
    local pid
    for _, field in ipairs(fields) do
      if field:sub(1, 1) == "p" then
        pid = tonumber(field:sub(2))
      elseif pid and field:sub(1, 2) == "n/" then
        procs[pid] = strip_slash(field:sub(2))
      end
    end
    -- A process may have exited between pgrep and lsof. Retry on the next refresh.
    if vim.tbl_count(procs) ~= #pids then return nil end
    return procs
  end

  if not vim.uv.fs_stat("/proc/self") then return nil end
  local entries = vim.fn.glob("/proc/[0-9]*", false, true)
  if #entries == 0 then return nil end
  for _, proc in ipairs(entries) do
    local ok, comm = pcall(vim.fn.readfile, proc .. "/comm", "", 1)
    if ok and comm[1] == "claude" then
      local st = vim.uv.fs_stat(proc)
      if st and st.uid == vim.uv.getuid() then
        local cwd = vim.uv.fs_readlink(proc .. "/cwd")
        if not cwd then return nil end
        procs[tonumber(proc:match("%d+$"))] = strip_slash(cwd)
      end
    end
  end
  return procs
end

local function read_tail_lines(path)
  local fd = vim.uv.fs_open(path, "r", 438)
  if not fd then return {} end
  local st = vim.uv.fs_fstat(fd)
  local off = math.max(0, st.size - 65536)
  local chunk = vim.uv.fs_read(fd, st.size - off, off) or ""
  vim.uv.fs_close(fd)
  local lines = {}
  for line in chunk:gmatch("[^\n]+") do table.insert(lines, line) end
  return lines
end

-- Last user/assistant entry of a session transcript (.jsonl), decoded.
local function last_turn_entry(transcript)
  local lines = read_tail_lines(transcript)
  for i = #lines, 1, -1 do
    local ok, msg = pcall(vim.json.decode, lines[i])
    if ok and type(msg) == "table" and (msg.type == "assistant" or msg.type == "user") then
      return msg
    end
  end
end

-- Esc in Claude fires no hook; the transcript gets "[Request interrupted by user…]".
local function is_interrupt(entry)
  if not entry or entry.type ~= "user" or not entry.message then return false end
  local content = entry.message.content
  if type(content) == "string" then return content:find("^%[Request interrupted by user") ~= nil end
  if type(content) == "table" then
    for _, part in ipairs(content) do
      if type(part) == "table" and type(part.text) == "string"
        and part.text:find("^%[Request interrupted by user") then
        return true
      end
    end
  end
  return false
end

-- Fallback for sessions without a status file. A pending tool call can't be
-- told apart from a permission prompt here, so it shows as "tool".
local function guess_from_transcript(cwd)
  local proj = vim.fn.expand("~/.claude/projects/" .. cwd:gsub("[/.]", "-"))
  local newest, newest_mtime = nil, 0
  for _, f in ipairs(vim.fn.glob(proj .. "/*.jsonl", false, true)) do
    local st = vim.uv.fs_stat(f)
    if st and st.mtime.sec > newest_mtime then newest, newest_mtime = f, st.mtime.sec end
  end
  if not newest then return "working", nil end
  local msg = last_turn_entry(newest)
  if not msg then return "working", newest_mtime end
  if is_interrupt(msg) then return "done", newest_mtime end
  if msg.type == "assistant" then
    local sr = msg.message and msg.message.stop_reason
    if sr == "end_turn" or sr == "stop_sequence" or sr == "max_tokens" then return "done", newest_mtime end
    if sr == "tool_use" then return "tool", newest_mtime end
  end
  return "working", newest_mtime
end

-- tmux session (on the nvim-claude server) that pid runs in, or nil. Looks
-- a few parents up in case claude was started from a shell in the pane.
local function tmux_session_of(pid, panes)
  for _ = 1, 4 do
    if not pid or pid <= 1 then return nil end
    if panes[pid] then return panes[pid] end
    if vim.fn.has("mac") == 1 then
      pid = tonumber(vim.fn.system({ "ps", "-p", tostring(pid), "-o", "ppid=" }))
    else
      local ok, stat = pcall(vim.fn.readfile, "/proc/" .. pid .. "/stat", "", 1)
      pid = ok and stat[1] and tonumber(stat[1]:match("^%d+ %b() %S+ (%d+)")) or nil
    end
  end
end

-- List of { cwd, tmux, state, tool, ts } for every live Claude session; tmux
-- is the nvim-claude tmux session it runs in, if any; ts is when the state
-- was recorded (seconds since the epoch), or nil if unknown.
local function claude_sessions()
  local procs = M.processes()
  if not procs then return {} end -- preserve hook files if process lookup failed
  local panes = require("yoonhee.claude_tmux").pane_pids()
  local running_cwds = {}
  for _, cwd in pairs(procs) do running_cwds[cwd] = true end

  local sessions, covered = {}, {}
  for _, f in ipairs(vim.fn.glob(M.STATUS_DIR .. "/*.json", false, true)) do
    local ok, s = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(f), "\n")) end)
    if ok and type(s) == "table" and type(s.cwd) == "string" then
      local cwd = strip_slash(s.cwd)
      local pid = type(s.pid) == "number" and s.pid > 0 and s.pid or nil
      local alive
      if pid then
        alive = procs[pid] ~= nil
      else
        alive = running_cwds[cwd] ~= nil
      end
      if not alive then
        os.remove(f) -- process died without SessionEnd (e.g. killed with nvim)
      else
        local state = s.state
        if state ~= "done" and type(s.transcript_path) == "string"
          and is_interrupt(last_turn_entry(s.transcript_path)) then
          state = "done"
        end
        table.insert(sessions, {
          cwd = cwd, tmux = tmux_session_of(pid, panes),
          state = state, tool = s.tool ~= vim.NIL and s.tool or nil,
          ts = type(s.ts) == "number" and s.ts or nil,
        })
        covered[pid or cwd] = true
      end
    end
  end

  for pid, cwd in pairs(procs) do
    if not covered[pid] and not covered[cwd] then
      local state, ts = guess_from_transcript(cwd)
      table.insert(sessions, { cwd = cwd, tmux = tmux_session_of(pid, panes), state = state, ts = ts })
    end
  end
  return sessions
end

-- { [worktree_path] = { state, tool, ts, unread } }. A session started from the
-- picker belongs to the worktree its tmux session is named after, even after
-- Claude moves to another folder (e.g. EnterWorktree). Other sessions belong
-- to the worktree with the longest path containing their cwd, so Claude
-- started in a subdirectory still counts.
function M.by_worktree(worktree_paths)
  local claude_tmux = require("yoonhee.claude_tmux")
  local tmux_names = {}
  for _, wt in ipairs(worktree_paths) do tmux_names[wt] = claude_tmux.session_name(wt) end
  local status = {}
  for _, s in ipairs(claude_sessions()) do
    local best
    for _, wt in ipairs(worktree_paths) do
      local match
      if s.tmux then -- also "<name>-<suffix>", for a second session in the same folder
        match = s.tmux == tmux_names[wt] or vim.startswith(s.tmux, tmux_names[wt] .. "-")
      else
        match = s.cwd == wt or vim.startswith(s.cwd, wt .. "/")
      end
      if match and (not best or #wt > #best) then best = wt end
    end
    if best then
      local cur = status[best]
      if not cur or PRIORITY[s.state] > PRIORITY[cur.state] then
        status[best] = { state = s.state, tool = s.tool, ts = s.ts }
      end
    end
  end
  -- Unread: Claude answered after you last looked at it (claude_seen.lua).
  local claude_seen = require("yoonhee.claude_seen")
  for wt, st in pairs(status) do
    if st.state == "done" and st.ts and st.ts > claude_seen.get(wt) and not claude_seen.visible(wt) then
      st.unread = true
    end
  end
  return status
end

return M
