-- When you last looked at each Claude, so the <leader>gw picker
-- (lua/plugins/git-worktree.lua) can mark answers you haven't read yet.
--
-- Claude shows in a claude-code.nvim terminal, one per folder, running in a
-- tmux session named after that folder (scripts/claude-tmux.sh). Entering
-- or leaving that terminal writes the time to SEEN_DIR/<tmux session name>,
-- so every Neovim sees it. An answer that came back after that time is unread.

local M = {}

M.SEEN_DIR = (vim.env.XDG_STATE_HOME or vim.fn.expand("~/.local/state")) .. "/nvim-claude-status/seen"

local function file_for(dir)
  return M.SEEN_DIR .. "/" .. require("yoonhee.claude_tmux").session_name(dir)
end

-- Record that the Claude for dir was on screen at `now` (default: now).
function M.mark(dir, now)
  vim.fn.mkdir(M.SEEN_DIR, "p")
  pcall(vim.fn.writefile, { tostring(now or os.time()) }, file_for(dir))
end

local function read_time(file)
  local ok, lines = pcall(vim.fn.readfile, file, "", 1)
  return ok and tonumber(lines[1]) or nil
end

-- When unread marks started (SEEN_DIR/.since, written the first time it's
-- asked for).
local function since()
  local file = M.SEEN_DIR .. "/.since"
  local t = read_time(file)
  if not t then
    t = os.time()
    vim.fn.mkdir(M.SEEN_DIR, "p")
    pcall(vim.fn.writefile, { tostring(t) }, file)
  end
  return t
end

-- Last time the Claude for dir was on screen. Never looked at: when unread
-- marks started, so answers from before then don't all show as unread.
function M.get(dir)
  return read_time(file_for(dir)) or since()
end

-- Folder of the claude-code.nvim terminal in bufnr, or nil.
local function claude_dir(bufnr)
  local ok, claude_code = pcall(require, "claude-code")
  if not ok then return nil end
  for dir, b in pairs(claude_code.claude_code.instances) do
    if b == bufnr then return dir end
  end
end

-- Whether the Claude for dir shows in a window of the current tab.
function M.visible(dir)
  local ok, claude_code = pcall(require, "claude-code")
  local bufnr = ok and claude_code.claude_code.instances[dir]
  if not bufnr then return false end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == bufnr then return true end
  end
  return false
end

function M.setup()
  since()
  local group = vim.api.nvim_create_augroup("claude_seen", { clear = true })
  -- Leaving counts too: an answer that arrived while you watched is read.
  vim.api.nvim_create_autocmd({ "BufEnter", "BufLeave", "FocusLost", "VimLeavePre" }, {
    group = group,
    callback = function(ev)
      local dir = claude_dir(ev.buf)
      if dir then M.mark(dir) end
    end,
  })
end

return M
