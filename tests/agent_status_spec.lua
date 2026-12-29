local agents = require("yoonhee.agent_status")
local claude = require("yoonhee.claude_status")
local opencode = require("yoonhee.opencode_tmux")
local tree = require("yoonhee.worktree_tree")

describe("worktree agent status", function()
  local original, work, nested
  before_each(function()
    original = { agents.codex_sessions, claude.by_worktree, opencode.list }
    agents.codex_sessions = function() return {} end
    claude.by_worktree = function() return {} end
    opencode.list = function() return {} end
    work = "/example/work tree"
    nested = work .. "/nested"
  end)
  after_each(function()
    agents.codex_sessions, claude.by_worktree, opencode.list = unpack(original)
  end)

  it("does not invent a session when servers are absent", function()
    assert.same({}, agents.by_worktree({ work }))
  end)

  it("uses the Codex hash even if the session has moved", function()
    agents.codex_sessions = function()
      return { { name = "codex-" .. vim.fn.sha256(work), path = nested, attached = false } }
    end
    local found = agents.by_worktree({ work, nested })
    assert.is_nil(found[nested])
    assert.same({ "Codex" }, found[work].providers)
    assert.equals("session", found[work].state)
    assert.is_nil(tree.inbox_of({}, found[work]))
  end)

  it("assigns sessions to the nearest worktree and counts attached clients by session", function()
    opencode.list = function()
      return { { path = nested .. "/src", attached = true }, { path = nested },
        { path = work .. "-other" } }
    end
    local found = agents.by_worktree({ work, nested })
    assert.is_nil(found[work])
    assert.same({ count = 2, attached = 1 }, found[nested].OpenCode)
  end)

  it("keeps approval and unread indicators when all three providers share a worktree", function()
    agents.codex_sessions = function() return { { path = work, name = "spinoff" } } end
    opencode.list = function() return { { path = work } } end
    for _, case in ipairs({ { "permission", false, "attention" }, { "done", true, "unread" } }) do
      claude.by_worktree = function() return { [work] = { state = case[1], unread = case[2] } } end
      local st = agents.by_worktree({ work })[work]
      assert.same({ "Claude", "Codex", "OpenCode" }, st.providers)
      assert.equals(case[3], tree.inbox_of({}, st))
    end
  end)

  it("rejects a colliding spinoff name and prefers a matching hashed session", function()
    local old = { name = "codex-example-work-tree", path = "/example/work-tree" }
    local hash = agents.codex_name(work)
    assert.equals(hash, agents.codex_target(work, { old }))
    old.path = work
    assert.equals(hash, agents.codex_target(work, { old, { name = hash } }))
  end)
end)
