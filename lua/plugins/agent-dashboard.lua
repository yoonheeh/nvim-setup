local dir = vim.fn.expand("~/developments/neovim-plugin/agent-dashboard.nvim")
if vim.fn.isdirectory(dir) == 0 then return {} end

return {
  dir = dir,
  config = function()
    require("agent-dashboard").setup()
  end,
  keys = {
    { "<leader>ad", "<cmd>AgentDashboard<cr>", desc = "Agent Dashboard" },
  },
}
