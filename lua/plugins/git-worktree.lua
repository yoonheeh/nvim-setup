local status_by_worktree = require("yoonhee.agent_status").by_worktree

local AGENT = {
  permission = { icon = "❓", label = "waiting for your approval" },
  tool       = { icon = "🔧", label = "running a tool" },
  working    = { icon = "⏳", label = "working" },
  unread     = { icon = "📬", label = "done, answer not read yet" },
  done       = { icon = "✅", label = "done / idle" },
  session    = { icon = "●", label = "tmux session" },
  none       = { icon = "  ", label = "not running" },
}
local function strip_slash(path)
  return (path:gsub("/$", ""))
end

-- ── Colors ──────────────────────────────────────────────────────────────────
-- Taken from the colorscheme's own groups each time the picker opens, so
-- they follow a colorscheme change.

local HEADER_HL = {
  priority = "WorktreePickerPriority",
  attention = "WorktreePickerAttention",
  unread = "WorktreePickerUnread",
  all = "WorktreePickerAll",
}

local LAYOUT = { width = 0.95, height = 0.9, preview_width = 0.4, preview_cutoff = 120 }

local function set_picker_highlights()
  local function fg(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false }).fg
  end
  vim.api.nvim_set_hl(0, "WorktreePickerPriority", { fg = fg("DiagnosticWarn"), bold = true })
  vim.api.nvim_set_hl(0, "WorktreePickerAttention", { fg = fg("DiagnosticError"), bold = true })
  vim.api.nvim_set_hl(0, "WorktreePickerUnread", { fg = fg("DiagnosticInfo"), bold = true })
  vim.api.nvim_set_hl(0, "WorktreePickerAll", { fg = fg("Title") or fg("Normal"), bold = true })
  vim.api.nvim_set_hl(0, "WorktreePickerCount", { link = "Comment" })
  vim.api.nvim_set_hl(0, "WorktreePickerRule", { link = "NonText" })
  vim.api.nvim_set_hl(0, "WorktreePickerMuted", { link = "TelescopeResultsComment" })
end

-- ── Worktrees ───────────────────────────────────────────────────────────────

-- Parses `git worktree list --porcelain` (handles spaces in paths, detached
-- HEAD, bare and prunable worktrees).
local function list_worktrees()
  local out = vim.fn.systemlist({ "git", "worktree", "list", "--porcelain" })
  if vim.v.shell_error ~= 0 then return {} end
  local worktrees, cur = {}, nil
  for _, line in ipairs(out) do
    local key, val = line:match("^(%S+) ?(.*)$")
    if key == "worktree" then
      cur = { path = strip_slash(val) }
      table.insert(worktrees, cur)
    elseif cur and key == "HEAD" then
      cur.head = val
    elseif cur and key == "branch" then
      cur.branch = val:gsub("^refs/heads/", "")
    elseif cur and key == "detached" then
      cur.detached = true
    elseif cur and key == "bare" then
      cur.bare = true
    elseif cur and key == "prunable" then
      cur.prunable = true
    end
  end
  local result = {}
  for _, wt in ipairs(worktrees) do
    if not wt.bare then
      wt.name = wt.branch or ("(detached " .. (wt.head or ""):sub(1, 7) .. ")")
      table.insert(result, wt)
    end
  end
  return result
end

-- Diff tabs (:PrDiff in pr_diff.lua, and diffview's) inherit the worktree
-- tab's cwd but are not the worktree's own tab.
local function is_diff_tab(tab)
  if require("yoonhee.pr_diff").is_diff_tab(tab) then return true end
  local lib = package.loaded["diffview.lib"]
  return lib ~= nil and lib.tabpage_to_view(tab) ~= nil
end

local function switch_to_worktree_tab(path)
  local abs_path = strip_slash(vim.fn.fnamemodify(path, ":p"))

  -- Check if a tab already exists for this worktree
  for _, tabnr in ipairs(vim.api.nvim_list_tabpages()) do
    local tab_cwd = strip_slash(vim.fn.getcwd(-1, vim.api.nvim_tabpage_get_number(tabnr)))
    if tab_cwd == abs_path and not is_diff_tab(tabnr) then
      vim.api.nvim_set_current_tabpage(tabnr)
      require("lualine.components.branch.git_branch").find_git_dir()
      require("lualine").refresh()
      return
    end
  end

  -- No existing tab — create a new one
  vim.cmd("tabnew")
  vim.cmd("tcd " .. vim.fn.fnameescape(abs_path))
  vim.cmd("edit .")
  require("lualine.components.branch.git_branch").find_git_dir()
  require("lualine").refresh()
end

return {
  "polarmutex/git-worktree.nvim",
  version = "^2",
  dependencies = { "nvim-telescope/telescope.nvim" },
  init = function()
    vim.g.git_worktree = {
      change_directory_command = "tcd",
    }
  end,
  config = function()
    require("telescope").load_extension("git_worktree")
  end,
  keys = {
    {
      "<leader>gw",
      function()
        local pickers = require("telescope.pickers")
        local finders = require("telescope.finders")
        local actions = require("telescope.actions")
        local action_state = require("telescope.actions.state")
        local previewers = require("telescope.previewers")

        -- Build tab info: path -> list of window details
        local tab_windows = {}
        for _, tabnr in ipairs(vim.api.nvim_list_tabpages()) do
          if is_diff_tab(tabnr) then goto continue end
          local tabnr_num = vim.api.nvim_tabpage_get_number(tabnr)
          local tab_cwd = strip_slash(vim.fn.getcwd(-1, tabnr_num))
          local wins = {}
          for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(tabnr)) do
            local bufnr = vim.api.nvim_win_get_buf(winid)
            local name = vim.api.nvim_buf_get_name(bufnr)
            local bt = vim.api.nvim_get_option_value("buftype", { buf = bufnr })
            local ft = vim.api.nvim_get_option_value("filetype", { buf = bufnr })
            local modified = vim.api.nvim_get_option_value("modified", { buf = bufnr })
            if bt == "terminal" then
              table.insert(wins, { type = "terminal", name = "Terminal", modified = false })
            elseif name ~= "" then
              local rel = name:gsub("^" .. vim.pesc(tab_cwd) .. "/", "")
              table.insert(wins, { type = ft ~= "" and ft or "file", name = rel, modified = modified })
            end
          end
          tab_windows[tab_cwd] = wins
          ::continue::
        end

        local worktrees = list_worktrees()
        local paths = vim.tbl_map(function(wt) return wt.path end, worktrees)
        local status = status_by_worktree(paths)
        local removing = {} -- paths being removed in the background by <M-d>
        local failed = {} -- path -> why the last <M-d> kept it (shown for a few seconds)

        local worktree_tree = require("yoonhee.worktree_tree")
        local entry_display = require("telescope.pickers.entry_display")
        set_picker_highlights()

        -- "12-08" this year, "2025-05-15" before.
        local function short_date(created)
          local y, md = created:match("^(%d+)%-(%d+%-%d+)")
          if not y then return created end
          return y == os.date("%Y") and md or created
        end

        -- What needs you first, then every worktree as trees
        -- (worktree_tree.listing in lua/yoonhee/worktree_tree.lua):
        --   📬 Unread / ⭐ Priority / ❓ Needs your attention: flat, with ↳ the parent;
        --   🌳 All worktrees: each under the one it was spun off from.
        -- Each heading shows how many worktrees are under it.
        -- Columns: Agent icon | ticket | providers and title | ↳ parent | age of agent
        -- state (the created date when no timestamp is available), or a note
        -- (removing…, removed, ...) in its place | why <M-d> failed.
        local function make_finder()
          local items = worktree_tree.listing(worktree_tree.build(worktrees), status)
          local key_width, parent_width = 1, 1
          local header
          for i, item in ipairs(items) do
            item.order = i
            local row = item.row
            if item.header then
              header = item
              header.count = 0
            elseif row then
              if row.wt then header.count = header.count + 1 end
              row.key = row.main and "main" or row.ticket or "no ticket"
              item.lead = item.inbox and "" or row.prefix
              key_width = math.max(key_width, vim.fn.strdisplaywidth(item.lead .. row.key))
              if item.inbox and row.parent_node then
                item.parent_label = "↳ " .. (row.parent_node.ticket or row.parent_node.name)
                parent_width = math.max(parent_width, vim.fn.strdisplaywidth(item.parent_label))
              end
            end
          end
          -- The title gets what's left of the list's width: 95% of the screen
          -- (LAYOUT), less the preview when the screen is wide enough to show
          -- it, the borders and the "> " caret.
          parent_width = math.min(parent_width, 16)
          local list_width = math.floor(vim.o.columns * LAYOUT.width) - 4
          if vim.o.columns >= LAYOUT.preview_cutoff then
            list_width = list_width - math.floor(vim.o.columns * LAYOUT.width * LAYOUT.preview_width) - 2
          end
          local title_width = math.max(30, list_width - 2 - key_width - parent_width - 9 - 4)
          local displayer = entry_display.create({
            separator = " ",
            items = {
              { width = 2 }, { width = key_width }, { width = title_width }, { width = parent_width },
              { width = 9, right_justify = true }, { remaining = true },
            },
          })
          local now = os.time()
          return finders.new_table({
            results = items,
            entry_maker = function(item)
              if item.header then
                local title = item.header.title .. "  " .. item.count
                -- A rule to the edge of the window (the rest is cut off).
                local text = "   " .. title .. " " .. string.rep("─", 200)
                local hl = HEADER_HL[item.header.id]
                return {
                  value = "group:" .. item.header.id,
                  ordinal = "", -- hidden while typing
                  order = item.order,
                  header = item.header,
                  display = function()
                    return text, {
                      { { 3, 3 + #item.header.title }, hl },
                      { { 3 + #item.header.title, 3 + #title }, "WorktreePickerCount" },
                      { { 3 + #title, #text }, "WorktreePickerRule" },
                    }
                  end,
                }
              end
              local row = item.row
              local wt = row.wt
              local path = wt and wt.path
              local st = path and status[path] or { state = "none" }
              local icon = removing[path] and "🧹" or failed[path] and "❌"
                or st.unread and AGENT.unread.icon or AGENT[st.state].icon
              local title = row.main and ("main checkout · " .. wt.name:gsub("^%((.*)%)$", "%1")) or row.title
              local providers = table.concat(st.providers or {}, ", ")
              if providers ~= "" then title = "[" .. providers .. "] " .. title end
              -- Short notes go where the age is; why <M-d> failed, after it.
              local note = row.archived and "removed"
                or removing[path] and "removing…"
                or failed[path] and "kept"
                or wt.prunable and "missing" or nil
              local dim = row.archived and "Comment" or nil
              local when = st.ts and worktree_tree.age(st.ts, now) or short_date(row.created)
              -- Tree lines in the rule color, so the ticket keys stand out.
              local lead, key_hl = item.lead, row.ticket and "TelescopeResultsIdentifier" or "WorktreePickerMuted"
              local function key_highlights()
                return { { { 0, #lead }, "WorktreePickerRule" }, { { #lead, #lead + #row.key }, dim or key_hl } }
              end
              return {
                value = path or row.file,
                ordinal = table.concat({ row.ticket or "", row.name, row.title, providers }, " "),
                order = item.order,
                inbox = item.inbox,
                row = row,
                worktree = wt,
                windows = path and tab_windows[path],
                agents = st,
                display = function()
                  return displayer({
                    icon, { lead .. row.key, key_highlights }, { title, dim },
                    { item.parent_label or "", "WorktreePickerMuted" },
                    { note or when, note and (dim or "WarningMsg") or "WorktreePickerMuted" },
                    { failed[path] or "", "WarningMsg" },
                  })
                end,
              }
            end,
          })
        end

        -- Keep the tree order while typing: hide rows that don't contain every
        -- typed word, but don't reorder the rest by how well they match.
        local function words(prompt)
          local list = {}
          for w in prompt:lower():gmatch("%S+") do table.insert(list, w) end
          return list
        end
        local tree_sorter = require("telescope.sorters").Sorter:new({
          scoring_function = function(_, prompt, _, entry)
            local ordinal = entry.ordinal:lower()
            for _, w in ipairs(words(prompt)) do
              if not ordinal:find(w, 1, true) then return -1 end
            end
            return entry.order
          end,
          highlighter = function(_, prompt, display)
            local hits, lower = {}, display:lower()
            for _, w in ipairs(words(prompt)) do
              local from = lower:find(w, 1, true)
              if from then
                for i = from, from + #w - 1 do table.insert(hits, i) end
              end
            end
            return hits
          end,
        })

        local preview_ns = vim.api.nvim_create_namespace("git_worktree_preview")
        local worktree_previewer = previewers.new_buffer_previewer({
          title = "Worktree",
          define_preview = function(self, entry)
            local bufnr = self.state.bufnr
            local lines = {}
            local highlights = {}

            local row = entry.row
            if not row then -- section heading
              vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
              return
            end
            local function field(label, value, hl)
              table.insert(lines, "  " .. label .. ": " .. value)
              table.insert(highlights, { line = #lines - 1, col = 2, end_col = 3 + #label, hl = "TelescopeResultsIdentifier" })
              if hl then
                table.insert(highlights, { line = #lines - 1, col = 4 + #label, end_col = #lines[#lines], hl = hl })
              end
            end

            if row.ticket then field("Ticket", row.ticket .. (row.url and ("  " .. row.url) or "")) end
            field("Title", row.main and "main checkout" or row.title)
            if entry.worktree then
              local st = entry.agents
              field("Branch", entry.worktree.name)
              field("Path", entry.value)
              if not st.providers then field("Agents", "No sessions detected") end
              for _, name in ipairs(st.providers or {}) do
                local info = st[name]
                local label = ""
                if info.state and info.state ~= "session" then
                  label = AGENT[info.unread and "unread" or info.state].label
                  if info.tool then label = label .. " (" .. info.tool .. ")" end
                end
                if info.count then
                  if label ~= "" then label = label .. " · " end
                  label = label .. ("%d tmux session%s (%d attached)"):format(
                    info.count, info.count == 1 and "" or "s", info.attached)
                end
                field(name, label)
              end
            else
              field("Removed", "task.md kept in " .. vim.fn.fnamemodify(entry.value, ":~"), "TelescopeResultsComment")
            end
            if row.created ~= "" then field("Created", row.created) end
            if row.parent then field("Spun off from", row.parent) end
            if #row.kids > 0 then
              field("Spun off into", table.concat(vim.tbl_map(function(k) return k.name end, row.kids), ", "))
            end
            if entry.worktree and entry.worktree.prunable then
              table.insert(lines, "  Directory is missing; run `git worktree prune`")
              table.insert(highlights, { line = #lines - 1, col = 2, end_col = #lines[#lines], hl = "WarningMsg" })
            end
            table.insert(lines, "")

            local wins = entry.windows
            if not entry.worktree then
              -- removed worktree: no tabs to show
            elseif not wins or #wins == 0 then
              table.insert(lines, "  No open tab")
              table.insert(highlights, { line = #lines - 1, col = 2, end_col = 13, hl = "TelescopeResultsComment" })
            else
              table.insert(lines, "  Open Windows (" .. #wins .. ")")
              table.insert(highlights, { line = #lines - 1, col = 2, end_col = #lines[#lines], hl = "TelescopeResultsIdentifier" })
              table.insert(lines, "")
              for _, win in ipairs(wins) do
                local icon, hl_icon
                if win.type == "terminal" then
                  icon = ">"
                  hl_icon = "TelescopeResultsSpecialComment"
                else
                  icon = "#"
                  hl_icon = "TelescopeResultsNumber"
                end
                local mod = win.modified and " [+]" or ""
                local line = "  " .. icon .. " " .. win.name .. mod
                table.insert(lines, line)
                table.insert(highlights, { line = #lines - 1, col = 2, end_col = 3, hl = hl_icon })
                if win.modified then
                  table.insert(highlights, { line = #lines - 1, col = #line - 3, end_col = #line, hl = "WarningMsg" })
                end
              end
            end

            if #row.body > 0 then
              table.insert(lines, "")
              table.insert(lines, "  Task (" .. worktree_tree.TASK_FILE .. ")")
              table.insert(highlights, { line = #lines - 1, col = 2, end_col = #lines[#lines], hl = "TelescopeResultsIdentifier" })
              table.insert(lines, "")
              for _, l in ipairs(row.body) do table.insert(lines, "  " .. l) end
            end

            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
            for _, hl in ipairs(highlights) do
              vim.api.nvim_buf_set_extmark(bufnr, preview_ns, hl.line, hl.col, { end_col = hl.end_col, hl_group = hl.hl })
            end
          end,
        })

        -- Rebuild the list in place, keeping the selected row (see the
        -- completion callback below).
        local picker, restore_path, restore_inbox
        local function refresh_picker()
          if not vim.api.nvim_buf_is_valid(picker.prompt_bufnr or -1) then return end
          local selection = picker:get_selection()
          restore_path = selection and selection.value
          restore_inbox = selection and selection.inbox
          picker:refresh(make_finder(), { reset_prompt = false })
        end

        picker = pickers.new({}, {
          prompt_title = "Worktrees",
          results_title = "<CR> open   <M-p> priority   <M-d> delete",
          layout_strategy = "horizontal",
          layout_config = LAYOUT,
          default_selection_index = 2, -- the first row is a heading
          previewer = worktree_previewer,
          finder = make_finder(),
          sorter = tree_sorter,
          sorting_strategy = "ascending", -- the inbox and the tree read top-down
          attach_mappings = function(prompt_bufnr, map)
            actions.select_default:replace(function()
              local selection = action_state.get_selected_entry()
              if selection and selection.header then return end
              if selection and not selection.worktree then
                vim.notify("This worktree was removed", vim.log.levels.INFO)
                return
              end
              if selection and selection.worktree.prunable then
                vim.notify("Worktree directory is missing: " .. selection.value, vim.log.levels.WARN)
                return
              end
              actions.close(prompt_bufnr)
              if selection then
                switch_to_worktree_tab(selection.value)
              end
            end)

            local delete_worktree = function()
              local selection = action_state.get_selected_entry()
              if not selection then return end
              local wt = selection.worktree
              if not wt or selection.row.main or removing[wt.path] then return end
              local what = wt.branch and (wt.name .. " and its branch") or wt.name
              local confirmed = vim.fn.input("Delete worktree " .. what .. "? [y/n]: ")
              if confirmed:lower():sub(1, 1) ~= "y" then
                print(" Cancelled")
                return
              end
              -- Stay in the picker: mark the row now, drop it once removed.
              local worktree_remove = require("yoonhee.worktree_remove")
              removing[wt.path] = true
              failed[wt.path] = nil
              refresh_picker()
              worktree_remove.start(wt, vim.schedule_wrap(function(err)
                removing[wt.path] = nil
                if err then
                  failed[wt.path] = err
                  vim.defer_fn(function()
                    if failed[wt.path] ~= err then return end
                    failed[wt.path] = nil
                    refresh_picker()
                  end, worktree_remove.FAIL_MS)
                end
                worktrees = list_worktrees()
                paths = vim.tbl_map(function(w) return w.path end, worktrees)
                refresh_picker()
              end))
            end

            map("i", "<m-d>", delete_worktree)
            map("n", "<m-d>", delete_worktree)

            -- Tag or untag the worktree as priority: `priority: true` in its task.md.
            local toggle_priority = function()
              local selection = action_state.get_selected_entry()
              if not selection or not selection.worktree then return end
              worktree_tree.set_field(selection.worktree.path .. "/" .. worktree_tree.TASK_FILE,
                "priority", (not selection.row.priority) and "true" or nil)
              refresh_picker()
            end
            map("i", "<m-p>", toggle_priority)
            map("n", "<m-p>", toggle_priority)

            return true
          end,
        })

        -- Live agent status: re-check every second while the picker is open,
        -- and rebuild the list only when a state changed, keeping the selection.
        picker:register_completion_callback(function(p)
          if not restore_path then return end
          local path, inbox = restore_path, restore_inbox
          restore_path = nil
          -- A worktree in the inbox is listed twice: go back to the same
          -- copy, or to the other one if it left the inbox.
          local index, fallback = 0, nil
          for entry in p.manager:iter() do
            index = index + 1
            if entry.value == path then
              if entry.inbox == inbox then
                p:set_selection(p:get_row(index))
                return
              end
              fallback = fallback or index
            end
          end
          if fallback then p:set_selection(p:get_row(fallback)) end
        end)

        local last_minute = os.date("%M")
        local timer = vim.uv.new_timer()
        timer:start(1000, 1000, vim.schedule_wrap(function()
          if not vim.api.nvim_buf_is_valid(picker.prompt_bufnr or -1) then
            if not timer:is_closing() then timer:stop(); timer:close() end
            return
          end
          -- Also once a minute, so the age column stays current.
          local new_status = status_by_worktree(paths)
          local minute = os.date("%M")
          if vim.deep_equal(new_status, status) and minute == last_minute then return end
          status, last_minute = new_status, minute
          refresh_picker()
        end))

        picker:find()
      end,
      desc = "Switch worktree (tab-per-worktree)",
    },
    { "<leader>gc", function() require("telescope").extensions.git_worktree.create_git_worktree() end, desc = "Create worktree" },
  },
}
