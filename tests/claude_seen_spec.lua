-- Tests for lua/yoonhee/claude_seen.lua: when each Claude was last on
-- screen, for unread marks in the <leader>gw picker. Run with tests/run.sh.
local seen = require("yoonhee.claude_seen")

describe("claude_seen", function()
  local dir

  before_each(function()
    dir = vim.fn.tempname()
    seen.SEEN_DIR = dir .. "/seen"
  end)
  after_each(function() vim.fn.delete(dir, "rf") end)

  it("counts a Claude never looked at as seen when unread marks started", function()
    local before = os.time()
    local t = seen.get("/tmp/wt-a")
    assert.is_true(t >= before)
    assert.equals(t, seen.get("/tmp/wt-b")) -- the same start time for every folder
  end)

  it("returns the last time each folder's Claude was on screen", function()
    seen.mark("/tmp/wt-a", 1000)
    seen.mark("/tmp/wt-b", 2000)
    seen.mark("/tmp/wt-a", 3000)
    assert.equals(3000, seen.get("/tmp/wt-a"))
    assert.equals(2000, seen.get("/tmp/wt-b"))
  end)

  it("marks a Claude seen when you enter or leave its terminal", function()
    local claude_buf = vim.api.nvim_create_buf(false, true)
    local other_buf = vim.api.nvim_get_current_buf()
    package.loaded["claude-code"] = { claude_code = { instances = { ["/tmp/wt-a"] = claude_buf } } }
    seen.setup()
    seen.mark("/tmp/wt-a", 1)
    vim.api.nvim_set_current_buf(claude_buf)
    assert.is_true(seen.get("/tmp/wt-a") >= os.time() - 1)
    assert.is_true(seen.visible("/tmp/wt-a"))
    seen.mark("/tmp/wt-a", 1)
    vim.api.nvim_set_current_buf(other_buf)
    assert.is_true(seen.get("/tmp/wt-a") >= os.time() - 1)
    assert.is_false(seen.visible("/tmp/wt-a"))
    package.loaded["claude-code"] = nil
  end)
end)
