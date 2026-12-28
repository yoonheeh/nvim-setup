local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h")
local function dashboard()
  return dofile(root .. "/lua/plugins/agent-dashboard.lua")
end

describe("optional agent dashboard", function()
  local home, expand
  before_each(function()
    home = vim.fn.tempname() .. " user"
    expand = vim.fn.expand
    vim.fn.expand = function(path, ...)
      if path:sub(1, 2) == "~/" then return home .. path:sub(2) end
      return expand(path, ...)
    end
  end)

  after_each(function()
    vim.fn.expand = expand
    vim.fn.delete(home, "rf")
  end)

  it("registers nothing without a local checkout", function()
    assert.same({}, dashboard())
  end)

  it("uses the current home directory and exposes the shortcut when installed", function()
    local dir = home .. "/developments/neovim-plugin/agent-dashboard.nvim"
    vim.fn.mkdir(dir, "p")
    local spec = dashboard()
    assert.equals(dir, spec.dir)
    assert.equals("<leader>ad", spec.keys[1][1])
  end)
end)
