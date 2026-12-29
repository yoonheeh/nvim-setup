local M = {}
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h:h")
local windows = {}

local function executable(name)
  local local_bin = vim.fn.expand("~/.local/bin/") .. name
  if vim.fn.executable(local_bin) == 1 then return local_bin end
  return vim.fn.exepath(name)
end

local function toggle(opts)
  local cwd = vim.uv.fs_realpath(vim.fn.getcwd()) or vim.fn.getcwd()
  local previous = windows[cwd]
  if previous and vim.api.nvim_win_is_valid(previous) then
    local here = vim.api.nvim_win_get_tabpage(previous) == vim.api.nvim_get_current_tabpage()
    vim.api.nvim_win_close(previous, true)
    if here then return end
  end

  local tmux, codex = executable("tmux"), executable("codex")
  if tmux == "" or codex == "" then
    vim.notify("Missing executable: " .. (tmux == "" and "tmux" or "codex"), vim.log.levels.ERROR)
    return
  end

  -- -A attaches when the session exists. Hash the physical path so directories
  -- like project/a and project-a never share a session.
  local agents = require("yoonhee.agent_status")
  local name = agents.codex_target(cwd, agents.codex_sessions())
  local cmd = { tmux, "-L", "nvim-codex", "-f", root .. "/scripts/claude-tmux.conf",
    "new-session", "-A", "-s", name, "-c", cwd }
  -- tmux treats a single argument as a shell command and multiple as argv.
  cmd[#cmd + 1] = #opts.fargs == 0 and vim.fn.shellescape(codex) or codex
  vim.list_extend(cmd, opts.fargs)

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor", row = 0, col = 0, width = vim.o.columns,
    height = math.max(1, vim.o.lines - vim.o.cmdheight - 1),
    border = "none", style = "minimal",
  })
  windows[cwd] = win
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win), once = true,
    callback = function()
      if windows[cwd] == win then windows[cwd] = nil end
    end,
  })

  -- Start the server outside the worktree so deleting it won't break tmux.
  local job = vim.fn.termopen(cmd, {
    cwd = vim.env.HOME,
    on_exit = vim.schedule_wrap(function(_, code)
      if not vim.api.nvim_buf_is_valid(buf) then return end
      if code ~= 0 then
        vim.notify("Codex terminal exited with status " .. code, vim.log.levels.ERROR)
        return
      end
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
        vim.api.nvim_win_close(win, true)
      end
    end),
  })
  if job <= 0 then
    vim.api.nvim_win_close(win, true)
    vim.notify("Failed to start the Codex terminal", vim.log.levels.ERROR)
    return
  end
  vim.api.nvim_create_autocmd({ "BufLeave", "VimLeavePre" }, {
    buffer = buf,
    callback = function()
      if vim.api.nvim_get_current_buf() == buf then
        require("yoonhee.codex_status").mark_seen(name)
      end
    end,
  })
  vim.keymap.set("t", "<Esc><Esc>", [[<C-\><C-n>]], { buffer = buf, desc = "Exit terminal mode" })
  vim.cmd("startinsert")
end

function M.setup()
  vim.api.nvim_create_user_command("Codex", toggle, {
    nargs = "*", desc = "Toggle Codex in a persistent tmux session for this directory",
  })
end

return M
