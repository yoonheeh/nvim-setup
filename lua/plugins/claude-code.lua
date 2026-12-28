return {
  "greggh/claude-code.nvim",
  dependencies = {
    "nvim-lua/plenary.nvim", -- Required for git operations
  },
  config = function()
    require("claude-code").setup({
      -- Run Claude inside a tmux session so it survives Neovim exiting;
      -- reopening it in the same directory reconnects (scripts/claude-tmux.sh).
      command = vim.fn.shellescape(vim.fn.stdpath("config") .. "/scripts/claude-tmux.sh"),
      window = {
        position = "float",
        float = {
          width    = "100%",
          height   = "100%",
          border   = "none",
          relative = "editor",
        },
      },
      git = {
        use_git_root = false,
      },
    })

    -- Remember when each Claude was last on screen, for unread marks in <leader>gw.
    require("yoonhee.claude_seen").setup()

    local claude_tmux = require("yoonhee.claude_tmux")
    vim.api.nvim_create_user_command("ClaudeSessions", claude_tmux.pick_and_kill,
      { desc = "Close a running Claude tmux session" })

    -- Tabs in the same folder share one Claude (it is keyed by getcwd()), e.g.
    -- a worktree tab and its :PrDiff tab. The plugin's toggle closes Claude
    -- if it shows in *any* tab, so pressing it in a tab without Claude closed
    -- the window in the other tab instead of opening it here. Close the window
    -- in other tabs first, so the toggle opens Claude in the current tab.
    local claude_code = require("claude-code")
    local terminal = require("claude-code.terminal")
    local toggle = terminal.toggle
    terminal.toggle = function(...)
      local bufnr = claude_code.claude_code.instances[vim.fn.getcwd()]
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        local here = vim.api.nvim_get_current_tabpage()
        for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
          if vim.api.nvim_win_get_tabpage(win) ~= here then
            vim.api.nvim_win_close(win, true)
          end
        end
      end
      return toggle(...)
    end
  end
}
