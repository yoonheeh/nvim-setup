-- Side-by-side diffs (:DiffviewOpen, :DiffviewFileHistory). The unified,
-- whole-branch view on <leader>gv is lua/yoonhee/pr_diff.lua.

-- History of the current file. -C pins the repo to the tab's cwd (worktree
-- tabs set it with :tcd); without it diffview picks the repo from the file.
local function file_history()
  local file = vim.api.nvim_buf_get_name(0)
  if file == "" or vim.bo.buftype ~= "" then
    vim.notify("No file in this window", vim.log.levels.WARN)
    return
  end
  vim.cmd("DiffviewFileHistory -C" .. vim.fn.fnameescape(vim.fn.getcwd()) .. " " .. vim.fn.fnameescape(file))
end

return {
  "sindrets/diffview.nvim",
  dependencies = { "nvim-tree/nvim-web-devicons" },
  cmd = {
    "DiffviewOpen",
    "DiffviewClose",
    "DiffviewToggleFiles",
    "DiffviewFocusFiles",
    "DiffviewRefresh",
    "DiffviewFileHistory",
  },
  keys = {
    { "<leader>gf", file_history, desc = "Git history of this file" },
  },
  opts = {},
}
