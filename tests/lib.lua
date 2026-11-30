-- What the tests share: a private environment, the fixture repo, a runner for
-- commands, and check/done. Each test file runs under `nvim --clean -l`.
local T = {}

T.root = vim.fn.fnamemodify(arg[0], ":p:h:h")
T.tmp = vim.fn.tempname()
vim.fn.mkdir(T.tmp, "p")

-- Nothing from the person's setup: jj reads no user config, and jj's repo
-- config and seen's ticks both go under this test's own config directory.
vim.env.XDG_CONFIG_HOME = T.tmp .. "/config"
vim.env.JJ_CONFIG = "/dev/null"
vim.env.JJ_USER = "Test"
vim.env.JJ_EMAIL = "test@example.com"
vim.env.USER = "tester"

T.seen_bin = T.root .. "/bin/seen"

--- Run a command; returns { code, stdout, stderr }.
function T.run(cmd, cwd)
  return vim.system(cmd, { cwd = cwd or T.repo, text = true }):wait()
end

--- Run a shell script in the repo, and fail the test run if it fails.
function T.sh(script, cwd)
  local r = T.run({ "sh", "-ec", script }, cwd)
  if r.code ~= 0 then
    error(("sh failed (%d): %s\n%s%s"):format(r.code, script, r.stdout, r.stderr))
  end
  return r.stdout
end

function T.seen(...)
  return T.run({ T.seen_bin, ... })
end

--- Build the fixture repo afresh; see tests/fixture.sh for its shape.
function T.fixture(name)
  T.repo = T.tmp .. "/" .. (name or "repo")
  T.sh(("%q %q"):format(T.root .. "/tests/fixture.sh", T.repo), T.tmp)
  return T.repo
end

local pass, fail = 0, 0

function T.check(name, cond, detail)
  if cond then
    pass = pass + 1
    io.stdout:write("PASS: ", name, "\n")
  else
    fail = fail + 1
    io.stdout:write("FAIL: ", name, detail and ("\n  " .. tostring(detail)) or "", "\n")
  end
end

function T.eq(name, got, want)
  T.check(
    name,
    vim.deep_equal(got, want),
    ("got  %s\n  want %s"):format(vim.inspect(got), vim.inspect(want))
  )
end

function T.done()
  io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
  vim.fn.delete(T.tmp, "rf")
  os.exit(fail == 0 and 0 or 1)
end

return T
