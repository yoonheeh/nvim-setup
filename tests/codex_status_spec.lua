local codex = require("yoonhee.codex_status")
local agents = require("yoonhee.agent_status")
local claude = require("yoonhee.claude_status")
local opencode = require("yoonhee.opencode_tmux")
local tree = require("yoonhee.worktree_tree")

describe("Codex activity in the worktree picker", function()
  local original, screen, seen, other
  local work = "/example/work tree"
  local name = agents.codex_name(work)
  local function idle(message)
    return { "• " .. message, "", "────", "› Ask anything", "────", "  gpt-5", "? for shortcuts" }
  end
  local function status()
    return agents.by_worktree({ work })[work]
  end

  before_each(function()
    original = { codex.tmux, claude.by_worktree, opencode.list }
    claude.by_worktree = function() return {} end
    opencode.list = function() return {} end
    seen, other = "", nil
    codex.tmux = function(args)
      if args[1] == "list-sessions" then
        local result = { table.concat({name, "0", "%1", "40", "123", seen, work}, "\t") }
        if other then table.insert(result, "legacy\t1\t%2\t40\t124\twaiting\t" .. work) end
        return result
      elseif args[1] == "set-option" then
        assert.equals("=" .. name .. ":", args[#args-2])
        assert.equals("@nvim_codex_seen", args[#args-1])
        seen = args[#args]
      elseif args[1] == "capture-pane" then
        assert.equals("=" .. name .. ":", args[4])
        return screen
      elseif args[1] == "display-message" and args[5] == "#{pane_height}" then
        return { "40" }
      elseif screen then
        local result = vim.list_extend({ "NVIM_CODEX:%1" }, screen)
        if other then
          table.insert(result, "NVIM_CODEX:%2")
          vim.list_extend(result, other)
        end
        return result
      end
    end
  end)

  after_each(function()
    codex.tmux, claude.by_worktree, opencode.list = unpack(original)
  end)

  it("shows working, then unread until the answer is viewed", function()
    screen = { "• Working (3s • esc to interrupt)", "› Ask anything", "? for shortcuts" }
    assert.equals("working", status().state)
    screen = idle("Here is the answer")
    local result = status()
    assert.equals("done", result.state)
    assert.equals(123, result.ts)
    assert.equals("unread", tree.inbox_of({}, result))
    assert.equals("unread", tree.listing({ { wt = { path = work } } }, { [work] = result })[1].header.id)
    codex.mark_seen(name)
    assert.equals(64, #seen)
    assert.is_nil(tree.inbox_of({}, status()))
    screen = idle("A different answer")
    assert.is_true(status().unread)
  end)

  it("does not mark preexisting answers or footer redraws unread", function()
    screen = idle("Old answer")
    assert.is_nil(status().unread)
    screen[6] = "  gpt-5  20% context left"
    assert.is_nil(status().unread)
  end)

  it("shows approval ahead of a second working session and preserves Claude detail", function()
    screen = { "• Working (esc to interrupt)" }
    other = { "Would you like to run the following command?", "› 1. Yes, proceed (y)",
      "Press enter to confirm or esc to cancel" }
    claude.by_worktree = function() return { [work] = { state = "done", unread = true } } end
    local st = status()
    assert.equals("attention", tree.inbox_of({}, st))
    assert.equals("permission", st.Codex.state)
    assert.equals(2, st.Codex.count)
    assert.is_true(st.Claude.unread)
  end)

  it("keeps Claude questions ahead of a Codex reply", function()
    seen, screen = "waiting", idle("Done")
    claude.by_worktree = function() return { [work] = { state = "tool", tool = "AskUserQuestion" } } end
    local st = status()
    assert.is_true(st.Codex.unread)
    assert.equals("attention", tree.inbox_of({}, st))
  end)

  it("ignores old approval prompts above a new composer", function()
    screen = vim.list_extend({ "Would you like to run this?", "Enter to confirm" }, idle("Finished"))
    assert.equals("done", status().state)
  end)

  it("falls back to a session for missing or unfamiliar screens", function()
    screen = nil
    assert.equals("session", status().state)
    screen = { "Updating Codex" }
    assert.equals("session", status().state)
    assert.equals("", seen)
  end)
end)

-- Exercise real tmux target parsing and session options on a private socket.
if vim.fn.executable("tmux") == 1 then
  describe("Codex activity with real tmux", function()
    local original, dir
    before_each(function()
      original = codex.tmux
      dir = vim.fn.tempname()
      vim.fn.mkdir(dir, "p", 448)
      codex.tmux = function(args)
        local result = vim.system(vim.list_extend({ "tmux", "-S", dir .. "/sock", "-f", "/dev/null" },
          args), { cwd = dir, text = true }):wait()
        assert.equals(0, result.code, result.stderr)
        return vim.split(result.stdout, "\n", { plain = true, trimempty = false })
      end
    end)
    after_each(function()
      local test_tmux = codex.tmux
      codex.tmux = original
      pcall(test_tmux, { "kill-server" })
      vim.fn.delete(dir, "rf")
    end)

    it("remembers a reply after the pane changes and clears it when viewed", function()
      vim.fn.writefile({
        [[while true; do]],
        [[  printf '\033[2J\033[25;1H']],
        [[  cat screen]],
        [[  read -r input || exit]],
        [[done]],
      }, dir .. "/fixture.sh")
      vim.fn.writefile({ "• Working (esc to interrupt)" }, dir .. "/screen")
      codex.tmux({ "new-session", "-d", "-s", "codex-test", "-x", "100", "-y", "35",
        "-c", dir, "sh", "fixture.sh" })

      local function expect(expected, lines)
        if lines then
          vim.fn.writefile(lines, dir .. "/screen")
          codex.tmux({ "send-keys", "-t", "codex-test", "Enter" })
        end
        assert.is_true(vim.wait(2000, function()
          local sessions = agents.codex_sessions()
          codex.refresh(sessions)
          local st = sessions[1]
          return st and (tree.inbox_of({}, st) or st.state) == expected
        end, 50), expected)
      end
      expect("working")
      expect("attention", { "Would you like to run the following command?", "Press enter to confirm or esc to cancel" })
      expect("unread", { "• Finished the review", "› Ask anything", "? for shortcuts" })
      codex.mark_seen("codex-test")
      expect("done")
    end)
  end)
end
