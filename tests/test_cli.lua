-- The seen command against a real jj repo: list, mark, unmark, the ticks
-- file, and a tick across rewrites of the stack.
-- Run: nvim --clean -l tests/test_cli.lua
local T = dofile(vim.fn.fnamemodify(arg[0], ":p:h") .. "/lib.lua")
local check, eq, sh, seen = T.check, T.eq, T.sh, T.seen

local repo = T.fixture()

local function json(...)
  local r = seen("list", "--json", ...)
  assert(r.code == 0, r.stderr)
  return vim.json.decode(r.stdout)
end

local function states(...)
  local out = {}
  for _, f in ipairs(json(...).files) do
    out[f.path] = f.state
  end
  return out
end

local function all(state)
  local out = {}
  for _, p in ipairs({ "README.md", "old.txt", "lua/a.lua", "lua/b.lua", "src/new.lua" }) do
    out[p] = state
  end
  return out
end

-- <config>/seen/<repo's folder>-<16 hex of its path's sha256>/<review, / as %2F>
local real = vim.uv.fs_realpath(repo)
local ticks_file = ("%s/seen/repo-%s/feat%%2Fdemo"):format(
  vim.env.XDG_CONFIG_HOME,
  vim.fn.sha256(real):sub(1, 16)
)

local function ticks()
  local out = {}
  if vim.fn.filereadable(ticks_file) == 0 then
    return out
  end
  for _, l in ipairs(vim.fn.readfile(ticks_file)) do
    if l:sub(1, 1) ~= "#" then
      local f = vim.split(l, "\t", { plain = true })
      out[f[3]] = { hash = f[1], commit = f[2], by = f[4], at = f[5], fields = #f }
    end
  end
  return out
end

-- list ----------------------------------------------------------------------

local r = seen()
eq(
  "seen alone lists, numbered by folder then name",
  r.stdout,
  table.concat({
    "feat/demo · 2 commits · 0/5 seen · 0 changed",
    "1            README.md",
    "2            old.txt",
    "3            lua/a.lua",
    "4            lua/b.lua",
    "5            src/new.lua",
    "",
  }, "\n")
)
eq("seen list prints the same", seen("list").stdout, r.stdout)
eq("-r @ is the default", seen("-r", "@").stdout, r.stdout)
eq("-r feat/demo names the same stack", seen("-r", "feat/demo").stdout, r.stdout)
eq("-R reaches the repo from elsewhere", T.run({ T.seen_bin, "-R", repo }, T.tmp).stdout, r.stdout)
eq(
  "--repository and --revision are -R and -r",
  T.run({ T.seen_bin, "--repository", repo, "--revision", "feat/demo" }, T.tmp).stdout,
  r.stdout
)
eq(
  "and take jj's forms, -rREV and --revision=REV",
  { seen("-rfeat/demo").stdout, seen("--revision=feat/demo").stdout },
  { r.stdout, r.stdout }
)
local not_repo = T.run({ T.seen_bin, "-R", T.tmp }, T.tmp)
check(
  "-R a folder that is no jj repo names it",
  not_repo.code == 1 and not_repo.stderr:find("seen: no jj repo at " .. T.tmp, 1, true) == 1,
  not_repo.stderr
)
eq(
  "from a subfolder, paths stay the repo's",
  T.run({ T.seen_bin }, repo .. "/lua").stdout,
  r.stdout
)

local j = json()
eq("--json: review, commits, counts", {
  j.review,
  j.commits,
  j.seen,
  j.changed,
  j.conflict,
  j.unseen,
}, { "feat/demo", 2, 0, 0, 0, 5 })
eq(
  "--json: files in list order with their state",
  vim.tbl_map(function(f)
    return { f.n, f.path, f.state, f.tick }
  end, j.files),
  {
    { 1, "README.md", "unseen", vim.NIL },
    { 2, "old.txt", "unseen", vim.NIL },
    { 3, "lua/a.lua", "unseen", vim.NIL },
    { 4, "lua/b.lua", "unseen", vim.NIL },
    { 5, "src/new.lua", "unseen", vim.NIL },
  }
)
eq("--json: the ticks file", j.ticks, ticks_file)

-- The key is the director's: this pipeline, from the item, hashes every file
-- of the diff span names.
local FORK = "--from 'fork_point(trunk() | @)' --to @"
local function pipeline(span)
  return "jj diff --git --context 3 --color never "
    .. span
    .. [[ | awk '/^diff --git /{if(c)close(c);c="sha256sum|sed \"s|-$| "$0"|\""} /^index /{i=$0;next} /^Binary /{print i|c} /^@@/{$0="@@"} {print|c} END{close(c)}']]
end
local function hashes(span)
  local out = {}
  for _, l in ipairs(vim.split(sh(pipeline(span)), "\n", { trimempty = true })) do
    local hash, header = l:match("^(%x+)%s+(diff %-%-git .*)$")
    out[header:match(" b/(.*)$")] = hash
  end
  return out
end
local function hashes_of(review)
  local out = {}
  for _, f in ipairs(review.files) do
    out[f.path] = f.hash
  end
  return out
end
local want = hashes(FORK)
eq("each file's hash is what the item's shell pipeline prints", hashes_of(j), want)
eq(
  "on a linear stack, what it prints over -r 'trunk()..@', so ticks keyed by that hold",
  hashes("-r 'trunk()..@'"),
  want
)

local empty = seen("-r", "main")
eq("a rev with nothing over trunk lists nothing", { empty.code, empty.stdout }, {
  0,
  "nothing over trunk() at main · 0 files\n",
})

eq(
  "the jj alias runs it as jj seen",
  -- jj takes no alias from --config, so the alias goes in a config file
  (function()
    local config = T.tmp .. "/alias.toml"
    vim.fn.writefile({ "[aliases]", 'seen = ["util", "exec", "--", "seen"]' }, config)
    return T.run({
      "env",
      "JJ_CONFIG=" .. config,
      "PATH=" .. T.root .. "/bin:" .. vim.env.PATH,
      "jj",
      "seen",
    }).stdout
  end)(),
  r.stdout
)

-- mark and unmark ------------------------------------------------------------

r = seen("mark", "1", "lua/*.lua", "src/new.lua")
eq("mark takes numbers, globs and paths, and prints each path", { r.code, r.stdout }, {
  0,
  "ticked README.md\nticked lua/a.lua\nticked lua/b.lua\nticked src/new.lua\n",
})
eq("marked files show seen", states(), {
  ["README.md"] = "seen",
  ["old.txt"] = "unseen",
  ["lua/a.lua"] = "seen",
  ["lua/b.lua"] = "seen",
  ["src/new.lua"] = "seen",
})
eq(
  "the header counts them",
  seen().stdout:match("^[^\n]*"),
  "feat/demo · 2 commits · 4/5 seen · 0 changed"
)

local top = vim.trim(sh("jj log --no-graph -r feat/demo -T commit_id"))
local t = ticks()
local line = t["lua/a.lua"]
check("ticks go to one file per repo and review", line ~= nil, ticks_file)
eq("a tick line: hash, commit id, path, who, when", {
  line.fields,
  line.hash,
  line.commit,
  line.by,
  line.at:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$") ~= nil,
}, { 5, want["lua/a.lua"], top, "tester", true })

r = seen("mark", "--by", "reviewer-bot", "old.txt")
eq(
  "--by names who ticks",
  { r.stdout, ticks()["old.txt"].by },
  { "ticked old.txt\n", "reviewer-bot" }
)

-- A line seen cannot read (written by hand, spaces for tabs) is kept.
local by_hand, note = "0000 written by hand with spaces", "# a note, by hand"
vim.fn.writefile({ by_hand, note }, ticks_file, "a")
r = seen("mark", "lua/a.lua")
check(
  "a tick keeps a line it cannot read, and a comment, as they were",
  r.code == 0
    and vim.tbl_contains(vim.fn.readfile(ticks_file), by_hand)
    and vim.tbl_contains(vim.fn.readfile(ticks_file), note),
  r.stderr
)
vim.fn.writefile(
  vim.tbl_filter(function(l)
    return l ~= by_hand and l ~= note
  end, vim.fn.readfile(ticks_file)),
  ticks_file
)

-- A ticks file seen cannot read is an error, not "no ticks": else the next
-- tick would write over the ticks in it.
local kept_ticks = vim.fn.readfile(ticks_file)
vim.uv.fs_chmod(ticks_file, 0)
local list_r, mark_r = seen(), seen("mark", "lua/a.lua")
vim.uv.fs_chmod(ticks_file, 420) -- 0644
check(
  "a ticks file that cannot be read fails the list, naming it",
  list_r.code == 1 and list_r.stderr:find("seen: cannot read " .. ticks_file, 1, true) == 1,
  list_r.stderr
)
check(
  "and fails a tick, which leaves it as it was",
  mark_r.code == 1 and vim.deep_equal(vim.fn.readfile(ticks_file), kept_ticks),
  mark_r.stderr
)

local before = vim.fn.readfile(ticks_file)
r = seen("unmark", "nope", "2", "99", "lua/*.go")
check("an argument that matches no file fails", r.code == 1, r.code)
eq(
  "the error names each such argument",
  r.stderr,
  "seen: no file matches 'nope', '99', 'lua/*.go'\n"
)
eq("and nothing is unticked", vim.fn.readfile(ticks_file), before)

r = seen("unmark", "2", "README.md")
eq("unmark prints each path", { r.code, r.stdout }, { 0, "unticked README.md\nunticked old.txt\n" })
eq("unticked files lose their line", { ticks()["old.txt"], ticks()["README.md"] }, { nil, nil })
eq("unmark needs files", seen("unmark").code, 2)
eq("an unknown command fails", seen("frob").code, 2)
-- each usage error: exit 2, its message, then the synopsis
for _, case in ipairs({
  { { "frob" }, "seen: unknown command 'frob'" },
  { { "--frob" }, "seen: unknown option '--frob'" },
  { { "list", "1" }, "seen: list takes no files" },
  { { "mark" }, "seen: mark needs files: numbers, paths or globs" },
  { { "mark", "--json", "1" }, "seen: --json is for list" },
  { { "list", "--by", "x" }, "seen: --by is for mark" },
  { { "-R" }, "seen: -R needs a value" },
}) do
  local u = seen(unpack(case[1]))
  eq(
    "seen " .. table.concat(case[1], " ") .. ": exit 2, says why, shows usage",
    { u.code, vim.split(u.stderr, "\n")[1], u.stderr:find("\nusage: seen", 1, true) ~= nil },
    { 2, case[2], true }
  )
end
for _, help in ipairs({ { "--help" }, { "-h" }, { "help" } }) do
  local h = seen(unpack(help))
  check(
    "seen " .. help[1] .. " prints the help, exit 0",
    h.code == 0 and h.stdout:find("^usage: seen") and h.stdout:find("XDG_CONFIG_HOME", 1, true),
    h.stdout .. h.stderr
  )
end
eq("mark on an empty stack fails", seen("mark", "-r", "main", "1").code, 1)
r = seen("unmark", "old.txt")
eq("unmark of a file with no tick says so", { r.code, r.stdout }, { 0, "not ticked old.txt\n" })
r = seen("unmark", "--", "old.txt")
eq("after --, an argument is a file", { r.code, r.stdout }, { 0, "not ticked old.txt\n" })
r = seen("unmark", "--", "--json")
eq("even one that starts with -", { r.code, r.stderr }, { 1, "seen: no file matches '--json'\n" })
r = seen("mark", "lua/{a.lua")
eq("a bad glob is named as one", r.stderr, "seen: no file matches 'lua/{a.lua' (not a glob)\n")
r = seen("-r", "all()")
check(
  "a -r that names several revisions fails",
  r.code == 1 and r.stderr:match("^seen: 'all%(%)' names %d+ revisions, not one\n$"),
  r.stderr
)

-- Writers at once: each seen mark reads, changes and writes the ticks file
-- under a lock, so none loses another's tick.
local lost, failed = 0, 0
for _ = 1, 10 do
  seen("unmark", "1", "2", "3", "4", "5")
  local procs = {}
  for n = 1, 5 do
    procs[n] = vim.system({ T.seen_bin, "mark", tostring(n) }, { cwd = repo, text = true })
  end
  for _, p in ipairs(procs) do
    failed = failed + (p:wait().code == 0 and 0 or 1)
  end
  lost = lost + (json().seen == 5 and 0 or 1)
end
eq("five seen marks at once keep all five ticks, ten times over", { lost, failed }, { 0, 0 })
seen("unmark", "1", "2")

-- The lock is flock(2): held by another writer, seen mark waits its turn, and
-- names a writer that holds it past the wait.
local ffi = require("ffi")
ffi.cdef("int flock(int fd, int operation);")
local lock = vim.fs.dirname(ticks_file) .. "/.feat%2Fdemo.lock"
local fd = assert(vim.uv.fs_open(lock, "a", 420))
assert(ffi.C.flock(fd, 2) == 0)
local t0 = vim.uv.hrtime()
r = seen("mark", "1")
eq("a writer that holds the lock past the wait is named", { r.code, r.stderr }, {
  1,
  ("seen: cannot write %s: another writer holds the lock %s\n"):format(ticks_file, lock),
})
check("after the wait", (vim.uv.hrtime() - t0) / 1e6 >= 2000)
local waiting = vim.system({ T.seen_bin, "mark", "1" }, { cwd = repo, text = true })
vim.wait(1000, function()
  return false
end)
vim.uv.fs_close(fd)
r = waiting:wait()
eq("a writer waits while another holds the lock, then ticks", { r.code, r.stdout }, {
  0,
  "ticked README.md\n",
})
seen("unmark", "1")

-- A ticks folder that cannot be made: the seen folder takes no writes (jj's
-- own folder beside it still does).
local blocked = T.tmp .. "/blocked"
vim.fn.mkdir(blocked .. "/seen", "p")
vim.uv.fs_chmod(blocked .. "/seen", 365) -- 0555
r = T.run({ "env", "XDG_CONFIG_HOME=" .. blocked, T.seen_bin, "mark", "1" })
vim.uv.fs_chmod(blocked .. "/seen", 493) -- 0755
check(
  "a ticks folder that cannot be made fails with a plain error",
  r.code == 1
    and r.stderr:find("seen: cannot make " .. blocked .. "/seen/", 1, true) == 1
    and not r.stderr:find("E5113", 1, true),
  r.stderr
)
-- A file stands where the seen folder would go: the ticks cannot be read.
local filed = T.tmp .. "/filed"
vim.fn.mkdir(filed, "p")
vim.fn.writefile({}, filed .. "/seen")
r = T.run({ "env", "XDG_CONFIG_HOME=" .. filed, T.seen_bin })
check(
  "ticks that cannot be read fail the list with a plain error",
  r.code == 1
    and r.stderr:find("seen: cannot read " .. filed .. "/seen/", 1, true) == 1
    and not r.stderr:find("E5113", 1, true),
  r.stderr
)

-- the review's name --------------------------------------------------------

sh("jj bookmark create feat/one -r @--")
eq("with bookmarks on two commits, the topmost names the review", json().review, "feat/demo")
sh("jj bookmark delete feat/demo")
eq("the first bookmark met walking down names it", json().review, "feat/one")
sh("jj bookmark delete feat/one")
local change = vim.trim(sh("jj log --no-graph -r @- -T 'change_id.short()'"))
local at_change = vim.trim(sh("jj log --no-graph -r @ -T 'change_id.short()'"))
local named = json()
eq(
  "with no bookmark, the review is the change id of the top non-empty commit",
  named.review,
  change
)
check("never the empty @", named.review ~= at_change, at_change)
eq("that review has ticks of its own", named.seen, 0)
sh("jj bookmark create feat/demo -r @-")
eq("the bookmark back, its ticks are back", json().seen, 3)
sh("jj bookmark create a-first -r feat/demo")
eq(
  "of two bookmarks on one commit, the one -r names wins",
  json("-r", "feat/demo").review,
  "feat/demo"
)
eq("else the first by name", json().review, "a-first")
sh("jj bookmark delete a-first")
-- jj quotes a bookmark name that is no bare symbol; the review takes the name
sh([[jj bookmark create '"fix#1"' -r feat/demo]])
eq("a bookmark jj must quote names the review as it is", json("-r", '"fix#1"').review, "fix#1")
check(
  "and its ticks file has no quotes",
  vim.endswith(json("-r", '"fix#1"').ticks, "/fix#1"),
  json("-r", '"fix#1"').ticks
)
sh([[jj bookmark delete '"fix#1"']])
-- a remote's bookmark, by fetch: feat/demo@origin is feat/demo
T.run({ "git", "clone", "-q", "--bare", ".", T.tmp .. "/remote.git" })
sh("jj git remote add origin ../remote.git && jj git fetch >/dev/null 2>&1")
sh("jj bookmark forget feat/demo >/dev/null 2>&1")
local remote = json()
eq(
  "a bookmark only a remote has names the review by its name",
  { remote.review, remote.seen },
  { "feat/demo", 3 }
)
sh("jj bookmark track feat/demo@origin >/dev/null 2>&1")
eq("tracked again, the same review", json().review, "feat/demo")
sh("jj bookmark create a-first -r feat/demo")
eq(
  "-r a remote's bookmark wins as its name, over the first by name",
  json("-r", "feat/demo@origin").review,
  "feat/demo"
)
sh("jj bookmark delete a-first")

-- a tick across rewrites -------------------------------------------------------

seen("mark", "1", "2", "3", "4", "5")
eq("all ticked", states(), all("seen"))

sh("jj describe -r feat/demo -m 'two, reworded'")
eq("a reword keeps every tick", states(), all("seen"))

local function on_trunk(edit)
  sh(
    "jj new main -m 'trunk moves'\n"
      .. edit
      .. "\njj bookmark set main -r @\njj rebase -b feat/demo -d main\njj new feat/demo"
  )
end

on_trunk("echo 'guide 6' >>docs/guide.md")
eq("a rebase onto a trunk that touched another file keeps every tick", states(), all("seen"))

local a_diff = sh("jj diff --git -r 'trunk()..@' lua/a.lua")
on_trunk("sed -i '1i top 1\\ntop 2' lua/a.lua && sed -i 's/^a18$/trunk a18/' lua/a.lua")
check(
  "trunk moved a.lua's hunk",
  sh("jj diff --git -r 'trunk()..@' lua/a.lua") ~= a_diff,
  "the hunk header did not move, so the test proves nothing"
)
eq(
  "a rebase onto a trunk that touched other lines of the file keeps every tick",
  states(),
  all("seen")
)
-- a12 is two lines below the stack's A10: in the hunk's context, so in the key
on_trunk("sed -i 's/^a12$/trunk a12/' lua/a.lua")
eq("but not lines within three of the stack's own", states()["lua/a.lua"], "changed")
seen("mark", "lua/a.lua")

sh("jj squash -r feat/demo -m 'one and two'")
local squashed = json()
eq("a squash keeps every tick", states(), all("seen"))
eq("the squashed stack is one commit", squashed.commits, 1)

-- An edit made sitting on `jj new feat/demo`: @ is no longer empty, and has
-- no bookmark, but feat/demo under it still names the review.
sh("sed -i 's/^B5$/B5 again/' lua/b.lua")
eq("an edit made sitting on the stack keeps the review's name", json().review, "feat/demo")
local edited = states()
eq("an edit to a ticked file's lines shows it changed", edited["lua/b.lua"], "changed")
edited["lua/b.lua"] = nil
local rest = all("seen")
rest["lua/b.lua"] = nil
eq("and leaves the others seen", edited, rest)
eq(
  "the header counts it, and @ as a commit",
  seen().stdout:match("^[^\n]*"),
  "feat/demo · 2 commits · 4/5 seen · 1 changed"
)
sh("jj squash")
eq(
  "squashed into the stack, the edit still shows changed",
  states(),
  vim.tbl_extend("force", rest, {
    ["lua/b.lua"] = "changed",
  })
)
eq(
  "on a stack of one commit again",
  seen().stdout:match("^[^\n]*"),
  "feat/demo · 1 commit · 4/5 seen · 1 changed"
)
seen("mark", "lua/b.lua")
eq("a new tick takes the file's new diff", states()["lua/b.lua"], "seen")

on_trunk("sed -i 's/^b5$/trunk b5/' lua/b.lua")
local c = states()
eq("a file the range leaves in conflict shows conflict, not changed", c["lua/b.lua"], "conflict")
c["lua/b.lua"] = nil
eq("and the others stay seen", c, rest)
check("the header counts conflicts", vim.endswith(seen().stdout:match("^[^\n]*"), "· 1 conflict"))
vim.opt.rtp:prepend(T.root)
local _, two = require("jjseen.core").summary({
  name = "x",
  rev = "@",
  commits = 1,
  files = { {}, {} },
  seen = 0,
  changed = 0,
  conflict = 2,
})
eq("two read as conflicts", two, "0/2 seen · 0 changed · 2 conflicts")
before = vim.fn.readfile(ticks_file)
r = seen("mark", "lua/b.lua")
eq("a file in conflict is not ticked, and says why", { r.code, r.stderr }, {
  1,
  "seen: in conflict, so not ticked: 'lua/b.lua'; resolve, then tick\n",
})
eq("and nothing is written", vim.fn.readfile(ticks_file), before)

-- workspaces of one repo share their reviews ---------------------------------

sh("jj workspace add ../second >/dev/null 2>&1")
local here, there =
  json("-r", "feat/demo"),
  vim.json.decode(T.run({ T.seen_bin, "-r", "feat/demo", "--json" }, T.tmp .. "/second").stdout)
eq("another workspace of the repo shares its ticks file", there.ticks, here.ticks)
eq(
  "and sees the same ticks",
  vim.tbl_map(function(f)
    return f.state
  end, there.files),
  vim.tbl_map(function(f)
    return f.state
  end, here.files)
)

-- a person's jj config ---------------------------------------------------------

local prefixless = T.tmp .. "/prefixless.toml"
vim.fn.writefile({ "[diff.git]", "show-path-prefix = false" }, prefixless)
local plain = T.run({ "env", "JJ_CONFIG=" .. prefixless, T.seen_bin, "-r", "feat/demo", "--json" })
eq(
  "a jj config with no a/ b/ prefixes reads the same",
  { plain.code, plain.code == 0 and vim.json.decode(plain.stdout) },
  { 0, json("-r", "feat/demo") }
)

-- a stack that merges trunk back in ---------------------------------------------

-- jj new <stack> main, as a pull request branch that merges main in. jj will
-- not diff trunk()..@ for the gap the merge leaves; the files are what @
-- holds over fork_point(trunk() | @): the stack's own changes, not trunk's.
repo = T.fixture("merged")
seen("mark", "README.md", "lua/a.lua")
local function trunk_moves(n)
  sh(
    ("jj new main -m 'trunk moves'\necho 'guide %d' >>docs/guide.md\njj bookmark set main -r @"):format(
      n
    )
  )
end
trunk_moves(6)
sh("jj new feat/demo main -m 'merge main'")
local merge = vim.trim(sh("jj log --no-graph -r @ -T change_id"))
check(
  "jj will not diff trunk()..@ on a stack that merged trunk",
  T.run({ "jj", "diff", "-r", "trunk()..@" }).stderr
    :find("Cannot diff revsets with gaps in", 1, true),
  "the stack does not merge trunk, so the test proves nothing"
)
local merged = json()
eq(
  "a stack that merged trunk lists its own files, not trunk's",
  vim.tbl_map(function(f)
    return f.path
  end, merged.files),
  { "README.md", "old.txt", "lua/a.lua", "lua/b.lua", "src/new.lua" }
)
eq(
  "under its bookmark, with its two commits",
  { merged.review, merged.commits },
  { "feat/demo", 2 }
)
eq("each file's hash is what the item's shell pipeline prints", hashes_of(merged), hashes(FORK))
eq(
  "ticks made before the merge hold",
  states(),
  vim.tbl_extend("force", all("unseen"), { ["README.md"] = "seen", ["lua/a.lua"] = "seen" })
)
r = seen("mark", "old.txt", "lua/b.lua", "src/new.lua")
eq(
  "its files tick",
  { r.code, r.stdout },
  { 0, "ticked old.txt\nticked lua/b.lua\nticked src/new.lua\n" }
)
eq("and show seen", states(), all("seen"))

trunk_moves(7)
sh("jj rebase -s " .. merge .. " -d feat/demo -d main\njj edit " .. merge)
eq("its ticks hold when the merge is rebased onto a newer trunk", states(), all("seen"))
trunk_moves(8)
sh("jj rebase -b " .. merge .. " -d main\njj edit " .. merge)
eq("and when the stack under the merge is", states(), all("seen"))

-- files of every kind ----------------------------------------------------------

repo = T.fixture("odd")
seen("mark", "1", "2", "3", "4", "5")
sh([[
mkdir -p 'my dir' 'foo b'
mv docs/guide.md 'foo b/manual.md'
mv lua/b.lua lua/c.lua
printf 'bin\000ary\n' >dot.bin
echo spaced >'my dir/a file.txt'
echo tricky >'foo b/bar.txt'
echo odd >"$(printf 'ta\tb\\c.txt')"
jj commit -m odd >/dev/null 2>&1
]])
local odd = json()
eq(
  "binary, renamed and spaced paths list by their new names",
  vim.tbl_map(function(f)
    return f.path
  end, odd.files),
  {
    "README.md",
    "dot.bin",
    "old.txt",
    "ta\tb\\c.txt",
    "foo b/bar.txt",
    "foo b/manual.md",
    "lua/a.lua",
    "lua/c.lua",
    "my dir/a file.txt",
    "src/new.lua",
  }
)
local function sorted(t)
  table.sort(t)
  return t
end
eq(
  "and each hashes as the item's pipeline hashes it",
  sorted(vim.tbl_map(function(f)
    return f.hash
  end, odd.files)),
  sorted(vim.tbl_map(function(l)
    return l:match("^%x+")
  end, vim.split(sh(pipeline(FORK)), "\n", { trimempty = true })))
)
eq(
  "and as over -r 'trunk()..@', so ticks keyed by that hold for every kind",
  sh(pipeline("-r 'trunk()..@'")),
  sh(pipeline(FORK))
)
local odd_states = {}
for _, f in ipairs(odd.files) do
  odd_states[f.path] = f.state
end
eq("a ticked file renamed is a new path with no tick", odd_states["lua/c.lua"], "unseen")
eq("the files the new commit left alone stay seen", {
  odd_states["README.md"],
  odd_states["old.txt"],
  odd_states["lua/a.lua"],
  odd_states["src/new.lua"],
}, { "seen", "seen", "seen", "seen" })

r = seen("mark", "ta\tb\\c.txt")
eq("a path with a tab and a backslash ticks", { r.code, r.stdout }, { 0, "ticked ta\tb\\c.txt\n" })
local odd_ticks = vim.fn.readfile(json().ticks)
check(
  "its line escapes them, and reads back",
  vim.tbl_contains(
    vim.tbl_map(function(l)
      return l:match("^%x+\t%x+\t(.-)\t")
    end, odd_ticks),
    "ta\\tb\\\\c.txt"
  ) and states()["ta\tb\\c.txt"] == "seen",
  table.concat(odd_ticks, "\n")
)

-- A path with a newline in it splits jj's diff header: that file is left out
-- and named, and the rest still lists.
-- A newline in a path splits jj's diff header, and the parts can read as
-- another path: "x b/y<newline>z" as x and y, "q b/q<newline>X" as q, and a
-- name with two newlines can put any line jj writes after its first part.
sh([[
echo nl >"$(printf 'nl\nname.txt')"
mkdir -p 'x b' 'q b' 's b' 't b' 'u b'
echo xy >"$(printf 'x b/y\nz')"
echo qq >"$(printf 'q b/q\nX')"
echo ss >"$(printf 's b/s\nnew file mode 100644')"
echo tt >"$(printf 't b/t\nindex 1..2')"
echo uu >"$(printf 'u b/u\nnew file mode 100644\nZ')"
jj commit -m nl >/dev/null 2>&1
]])
local newline_paths = {
  "nl\\nname.txt",
  "q b/q\\nX",
  "s b/s\\nnew file mode 100644",
  "t b/t\\nindex 1..2",
  "u b/u\\nnew file mode 100644\\nZ",
  "x b/y\\nz",
}
r = seen("list", "--json")
eq(
  "each file with a newline in its path is left out, and named by its path",
  { r.code, r.stderr },
  {
    0,
    table.concat(vim.tbl_map(function(p)
      return "seen: left out, as a newline in its path splits jj's diff: " .. p .. "\n"
    end, newline_paths)),
  }
)
eq("--json names them", vim.json.decode(r.stdout).unreadable, newline_paths)
-- Which files the working copy holds otherwise than the top, as the sidebar
-- asks: a newline in a path stays in it.
sh([[echo more >>"$(printf 'nl\nname.txt')"]])
vim.opt.rtp:prepend(T.root)
local core = require("jjseen.core")
local top = assert(core.review(repo, "@-"))
eq("a path with a newline is one path to unlike_working_copy", core.unlike_working_copy(top), {
  ["nl\nname.txt"] = true,
})
sh([[sed -i '$d' "$(printf 'nl\nname.txt')"]])

-- A file with a newline in its path, left in conflict, marks no other file:
-- "x b/y<newline>z" is not "x b/y" and "z".
local nl_tip = vim.trim(sh("jj log --no-graph -r @- -T change_id"))
sh([[
echo z >z
jj squash >/dev/null 2>&1
jj new main -m 'trunk adds x b/y<newline>z' >/dev/null 2>&1
mkdir -p 'x b'
printf 'trunk\n' >"$(printf 'x b/y\nz')"
jj bookmark set main -r @ >/dev/null 2>&1
jj rebase -b feat/demo -d main >/dev/null 2>&1
]])
sh("jj new " .. nl_tip .. " >/dev/null 2>&1")
local in_conflict = json()
local z_state
for _, f in ipairs(in_conflict.files) do
  if f.path == "z" then
    z_state = f.state
  end
end
eq("a conflict in a path with a newline marks no other file", z_state, "unseen")
check("and the stack is in conflict", vim.trim(sh("jj log --no-graph -r @- -T conflict")) == "true")
eq(
  "the rest still lists, and no path is made up",
  vim.tbl_map(function(f)
    return f.path
  end, vim.json.decode(r.stdout).files),
  vim.tbl_map(function(f)
    return f.path
  end, odd.files)
)

-- a repo deep enough that its path, written out, would not fit a folder name

repo = T.fixture(("a-folder-of-some-length/"):rep(12) .. "repo")
r = seen("mark", "1")
eq("a repo with a long path still ticks", { r.code, r.stdout }, { 0, "ticked README.md\n" })
check(
  "under a short folder name",
  #vim.fs.basename(vim.fs.dirname(json().ticks)) <= 64 + 1 + 16,
  json().ticks
)

T.done()
