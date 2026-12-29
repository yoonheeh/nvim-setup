local api = vim.api
local preview = require("yoonhee.html_preview")

describe("local HTML preview", function()
  local dir, opened, open, uis, auto, original

  before_each(function()
    preview.setup()
    dir = vim.fn.tempname() .. " plan"
    vim.fn.mkdir(dir, "p")
    dir = vim.uv.fs_realpath(dir)
    opened = {}
    original = api.nvim_get_current_buf()
    open, uis, auto = vim.ui.open, api.nvim_list_uis, vim.g.html_auto_preview
    api.nvim_list_uis = function() return { {} } end
    vim.ui.open = function(uri)
      table.insert(opened, vim.uri_to_fname(uri))
      return {}
    end
  end)

  after_each(function()
    vim.ui.open, api.nvim_list_uis, vim.g.html_auto_preview = open, uis, auto
    vim.wo.diff = false
    api.nvim_set_current_buf(original)
    for _, buf in ipairs(api.nvim_list_bufs()) do
      if vim.startswith(api.nvim_buf_get_name(buf), dir .. "/") then
        api.nvim_buf_delete(buf, { force = true })
      end
    end
    vim.fn.delete(dir, "rf")
  end)

  local function edit(name)
    local path = dir .. "/" .. name
    vim.fn.writefile({ "<h1>Plan</h1>" }, path)
    vim.cmd.edit(vim.fn.fnameescape(path))
    vim.wait(30)
    return path
  end

  it("opens the selected file once and keeps the source editable", function()
    local path = edit("steps #1.html")
    assert.same({ path }, opened)
    assert.equals("<h1>Plan</h1>", api.nvim_get_current_line())
    api.nvim_exec_autocmds("BufWinEnter", { buffer = 0 })
    vim.wait(30)
    assert.same({ path }, opened)
    vim.cmd("HtmlPreview")
    assert.same({ path, path }, opened)
  end)

  it("allows manual preview with automatic opening disabled", function()
    vim.g.html_auto_preview = false
    local path = edit("PLAN.HTM")
    assert.same({}, opened)
    vim.cmd("HtmlPreview")
    assert.same({ path }, opened)
  end)

  it("skips non-HTML files, diffs and headless sessions", function()
    edit("notes.md")
    vim.wo.diff = true
    edit("diff.html")
    vim.wo.diff = false
    api.nvim_list_uis = function() return {} end
    edit("headless.html")
    assert.same({}, opened)
  end)
end)
