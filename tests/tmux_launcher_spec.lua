local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h")

for _, agent in ipairs({ "claude", "opencode" }) do
  describe(agent .. " launcher", function()
    local home, work, link, name
    before_each(function()
      home = vim.fn.tempname() .. " home"
      vim.fn.mkdir(home .. "/.local/bin", "p")
      home = vim.uv.fs_realpath(home)
      work, link = home .. "/résumé (branch)", home .. "/link"
      vim.fn.mkdir(work)
      assert(vim.uv.fs_symlink(work, link))
      name = require("yoonhee." .. agent .. "_tmux").session_name(link)
      -- Capture arguments without ever connecting to a real tmux server.
      local fake = home .. "/.local/bin/tmux"
      vim.fn.writefile({
        "#!/bin/sh",
        [[printf '%s\n' "$@" >> "$HOME/args"]],
        [[if [ "$3" = has-session ]; then exit "$MISSING"; fi]],
      }, fake)
      assert(vim.uv.fs_chmod(fake, 448))
    end)

    after_each(function() vim.fn.delete(home, "rf") end)

    local function run(missing, expected)
      local result = vim.system({ root .. "/scripts/" .. agent .. "-tmux.sh", "two words" }, {
        cwd = link, env = { HOME = home, MISSING = missing },
      }):wait()
      assert.equals(0, result.code, result.stderr)
      local socket = "nvim-" .. agent
      local args = { "-L", socket, "has-session", "-t", "=" .. name,
        "-L", socket, "-f", vim.uv.fs_realpath(root .. "/scripts/claude-tmux.conf") }
      assert.same(vim.list_extend(args, expected), vim.fn.readfile(home .. "/args"))
    end

    it("creates a session with the Lua name and physical cwd", function()
      run("1", { "new-session", "-s", name, "-c", work, agent, "two words" })
    end)

    it("reattaches to the exact session without starting another agent", function()
      run("0", { "attach-session", "-t", "=" .. name })
    end)
  end)
end
