-- Regression tests for scripts/claude-status-hook.sh, which records each
-- Claude session's state for the <leader>gw picker. Run with tests/run.sh.
-- Needs bash and jq.
local config_dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h")
local HOOK = config_dir .. "/scripts/claude-status-hook.sh"

describe("claude-status-hook.sh", function()
  local state_home

  -- Run the hook for one event; returns the recorded state and its time, or
  -- nil if none.
  local function fire(event, extra)
    local input = vim.tbl_extend("force", {
      session_id = "s1", hook_event_name = event, cwd = "/tmp/wt", transcript_path = "/tmp/t.jsonl",
    }, extra or {})
    local res = vim.system({ HOOK }, { stdin = vim.json.encode(input), env = { XDG_STATE_HOME = state_home } }):wait()
    assert.equals(0, res.code)
    local file = state_home .. "/nvim-claude-status/s1.json"
    if vim.fn.filereadable(file) == 0 then return nil end
    local s = vim.json.decode(table.concat(vim.fn.readfile(file), "\n"))
    return s.state, s.ts
  end

  before_each(function() state_home = vim.fn.tempname() end)
  after_each(function() vim.fn.delete(state_home, "rf") end)

  it("follows a turn with a tool call", function()
    assert.equals("done", fire("SessionStart"))
    assert.equals("working", fire("UserPromptSubmit"))
    assert.equals("tool", fire("PreToolUse", { tool_name = "Bash" }))
    assert.equals("working", fire("PostToolUse", { tool_name = "Bash" }))
    assert.equals("done", fire("Stop"))
  end)

  it("stays done when a background request ends after Stop", function()
    fire("UserPromptSubmit")
    fire("Stop")
    -- e.g. the "while you were away" summary, minutes later
    assert.equals("done", fire("SubagentStop"))
  end)

  it("keeps the time the state changed while the state stays the same", function()
    fire("UserPromptSubmit")
    local _, stopped = fire("Stop")
    local file = state_home .. "/nvim-claude-status/s1.json"
    local s = vim.json.decode(table.concat(vim.fn.readfile(file), "\n"))
    s.ts = stopped - 60 -- as if Stop ran a minute ago
    vim.fn.writefile({ vim.json.encode(s) }, file)
    -- The idle notification a minute later must not make the answer look new.
    local state, ts = fire("Notification", { notification_type = "idle_prompt" })
    assert.equals("done", state)
    assert.equals(stopped - 60, ts)
    local _, next_ts = fire("UserPromptSubmit")
    assert.is_true(next_ts >= stopped)
  end)

  it("shows a permission prompt, and removes the file on SessionEnd", function()
    fire("UserPromptSubmit")
    assert.equals("permission", fire("Notification", { notification_type = "permission_prompt" }))
    assert.equals("done", fire("Notification", { notification_type = "idle_prompt" }))
    assert.is_nil(fire("SessionEnd"))
  end)
end)
