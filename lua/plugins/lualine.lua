return {
  {
    "lewis6991/gitsigns.nvim",
    config = function()
      local gs = require("gitsigns")
      gs.setup({
        current_line_blame = true,
        current_line_blame_opts = {
          delay = 300,
        },
      })

      vim.keymap.set("n", "<leader>gh", gs.toggle_linehl,    { desc = "Git: toggle line highlights" })
      vim.keymap.set("n", "<leader>gd", gs.toggle_word_diff, { desc = "Git: toggle word diff" })
    end,
  },
  {
    "nvim-lualine/lualine.nvim",
    dependencies = { "nvim-tree/nvim-web-devicons", "lewis6991/gitsigns.nvim" },
    config = function()
      -- Background worktree removal from <M-d> in the <leader>gw picker. Also
      -- in inactive_sections: while the picker has focus, every window's
      -- statusline is drawn as inactive.
      local worktree_remove = {
        function() return require("yoonhee.worktree_remove").status() end,
        color = "WarningMsg",
      }
      require("lualine").setup({
        inactive_sections = {
          lualine_c = { "filename" },
          lualine_x = { worktree_remove, "location" },
        },
        sections = {
          lualine_b = { "branch" },
          lualine_c = {
            "filename",
            {
              function()
                return vim.b.gitsigns_blame_line or ""
              end,
              cond = function()
                return vim.b.gitsigns_blame_line ~= nil
              end,
            },
          },
          lualine_x = {
            worktree_remove,
            "encoding", "fileformat", "filetype",
          },
        },
      })
    end,
  },
}
