local M = {}

local function local_html(buf)
  local path = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype == "" and path:lower():match("%.html?$")
      and vim.fn.filereadable(path) == 1 then
    return path
  end
end

local function preview(path)
  local ok, job, err = pcall(vim.ui.open, vim.uri_from_fname(path))
  if not ok or not job then
    vim.notify("Cannot open HTML preview: " .. tostring(err or job), vim.log.levels.WARN)
  end
end

function M.setup()
  vim.api.nvim_create_user_command("HtmlPreview", function()
    local path = local_html(0)
    if not path then
      vim.notify("Open a saved .html or .htm file first", vim.log.levels.WARN)
      return
    end
    preview(path)
  end, { desc = "Open the saved HTML file in the browser" })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = vim.api.nvim_create_augroup("LocalHtmlPreview", { clear = true }),
    pattern = { "*.[hH][tT][mM]", "*.[hH][tT][mM][lL]" },
    callback = function(ev)
      local buf = ev.buf
      if vim.g.html_auto_preview == false or vim.b[buf].html_previewed
          or vim.wo.diff or vim.wo.previewwindow or #vim.api.nvim_list_uis() == 0 then return end
      local path = local_html(buf)
      if not path then return end
      -- Wait for the picker to close. Only open the file the user selected.
      vim.schedule(function()
        if vim.api.nvim_get_current_buf() ~= buf or vim.b[buf].html_previewed
            or vim.wo.diff or vim.wo.previewwindow or local_html(buf) ~= path then return end
        vim.b[buf].html_previewed = true
        preview(path)
      end)
    end,
  })
end

return M
