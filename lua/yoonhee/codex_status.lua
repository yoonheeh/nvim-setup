-- Read the bottom of the live Codex UI. Detached clients still have a pane.
-- tmux activity alone includes redraws, so it cannot identify a new reply.
local M = {}

function M.tmux(args)
  local bin = vim.fn.expand("~/.local/bin/tmux")
  if vim.fn.executable(bin) == 0 then bin = vim.fn.exepath("tmux") end
  if bin == "" then return end
  local lines = vim.fn.systemlist(vim.list_extend({ bin, "-L", "nvim-codex" }, args))
  if vim.v.shell_error == 0 then return lines end
end

-- Only recognize controls near the current prompt. Old requests can remain
-- visible higher up in the conversation.
function M.classify(lines)
  local prompt, interrupt, approval, confirm, footer
  for i, line in ipairs(lines) do
    local text = vim.trim(line):lower()
    if text:match("^›") and not text:match("^›%s*%d+%.") then prompt = i end
    if text:find("esc to interrupt", 1, true) then interrupt = i end
    if text:match("^would you like to ") or text:match("1%. yes, proceed")
        or text:match("1%. yes, allow") or text:match("^do you want to ") then approval = i end
    if text:find("enter to confirm", 1, true) or text:find("esc to cancel", 1, true) then confirm = i end
    if text:find("? for shortcuts", 1, true) or text:find("context left", 1, true)
        or text:match("^gpt%-") then footer = i end
  end
  if approval and confirm and confirm >= approval and (not prompt or confirm > prompt) then
    return "permission"
  end
  if interrupt and (not prompt or interrupt >= prompt - 5) then return "working" end
  if not prompt or not footer or footer <= prompt then return "session" end

  -- Ignore the composer, borders and changing context counters. Use the end
  -- of the reply so that rewrapping the pane does not normally change it.
  local reply = {}
  for i = prompt - 1, 1, -1 do
    local line = vim.trim(lines[i])
    if line:match("^›") or line:find("OpenAI Codex", 1, true) then break end
    if line ~= "" and not line:match("^──") then
      table.insert(reply, 1, line)
      if line:match("^•") then break end
    end
  end
  local text = table.concat(reply):gsub("%s+", "")
  if text == "" or text:find("╰", 1, true) then return "done" end
  return "done", vim.fn.sha256(text:sub(-256))
end

local function capture(target, height)
  return { "capture-pane", "-p", "-t", target, "-S", tostring(math.max(0, height - 20)) }
end

-- Batch the captures into one tmux call per refresh. Don't keep pane text
-- in picker entries or write it to disk.
function M.refresh(sessions)
  local args, panes = {}, {}
  for _, s in ipairs(sessions) do
    if s.pane and s.height then
      panes[s.pane] = s
      if #args > 0 then table.insert(args, ";") end
      vim.list_extend(args, { "display-message", "-p", "-t", s.pane, "NVIM_CODEX:#{pane_id}", ";" })
      vim.list_extend(args, capture(s.pane, s.height))
    end
  end
  if #args == 0 then return end
  local current, lines
  local function finish()
    if not current then return end
    local state, fingerprint = M.classify(lines)
    current.state = state
    if current.seen == "" and state ~= "session" then
      -- No reading history yet. Establish a baseline without overwriting a
      -- concurrent mark from another Neovim client (-o).
      M.tmux({ "set-option", "-o", "-t", "=" .. current.name .. ":",
        "@nvim_codex_seen", fingerprint or "waiting" })
    elseif fingerprint and fingerprint ~= current.seen then
      current.unread = true
    end
  end
  for _, line in ipairs(M.tmux(args) or {}) do
    local pane = line:match("^NVIM_CODEX:(%%%d+)$")
    if pane then
      finish()
      current, lines = panes[pane], {}
    elseif current then
      table.insert(lines, line)
    end
  end
  finish()
end

-- Store the fingerprint on this tmux session so all Neovim instances agree.
function M.mark_seen(name)
  local target = "=" .. name .. ":"
  local height = M.tmux({ "display-message", "-p", "-t", target, "#{pane_height}" })
  if not height or not tonumber(height[1]) then return end
  local state, fingerprint = M.classify(M.tmux(capture(target, tonumber(height[1]))) or {})
  if state ~= "session" then
    M.tmux({ "set-option", "-t", target, "@nvim_codex_seen", fingerprint or "waiting" })
  end
end

return M
