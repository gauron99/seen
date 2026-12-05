-- The :Seen sidebar in a real nvim, driven by keys over RPC as a person
-- drives it, so CursorMoved and the mappings fire the way they do by hand.
-- Run: nvim --clean -l tests/test_sidebar.lua
local T = dofile(vim.fn.fnamemodify(arg[0], ":p:h") .. "/lib.lua")
local check, eq = T.check, T.eq

local repo = T.fixture()
local real = vim.uv.fs_realpath(repo)

--- Start the nvim the test drives, in the repo.
local function start()
  return vim.fn.jobstart({
    "nvim",
    "--clean",
    "--embed",
    "--headless",
    "--cmd",
    "set rtp^=" .. T.root,
  }, { rpc = true, cwd = repo })
end
local nvim = start()

local function lua(code, ...)
  return vim.rpcrequest(nvim, "nvim_exec_lua", code, { ... })
end

local function keys(k)
  vim.rpcrequest(nvim, "nvim_input", k)
end

--- Wait until fn() is true in the child; true when it got there.
local function wait(fn, ms)
  return vim.wait(ms or 5000, function()
    local ok, v = pcall(fn)
    return ok and v
  end, 20)
end

local function wins()
  return #lua("return vim.api.nvim_tabpage_list_wins(0)")
end

local function side()
  return lua([[
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local b = vim.api.nvim_win_get_buf(w)
      if vim.bo[b].filetype == "jjseen" then
        return { win = w, lines = vim.api.nvim_buf_get_lines(b, 0, -1, false),
          cursor = vim.api.nvim_win_get_cursor(w)[1], width = vim.api.nvim_win_get_width(w),
          pos = vim.api.nvim_win_get_position(w), current = w == vim.api.nvim_get_current_win() }
      end
    end
  ]])
end

local function main()
  return lua([[
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local b = vim.api.nvim_win_get_buf(w)
      if vim.bo[b].filetype ~= "jjseen" then
        return { win = w, name = vim.api.nvim_buf_get_name(b), ft = vim.bo[b].filetype,
          line = vim.api.nvim_win_get_cursor(w)[1], current = w == vim.api.nvim_get_current_win() }
      end
    end
  ]])
end

local function shows(path)
  return function()
    return vim.uv.fs_realpath(main().name) == real .. "/" .. path
  end
end

local function main_last_line()
  return lua(
    "return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(...), -2, -1, false)[1]",
    main().win
  )
end

lua("vim.o.columns, vim.o.lines = 160, 40")
-- jj-nvim-signs stands in as a stub that notes each base it is given.
lua([[
  _G.bases = {}
  package.loaded.jjsigns = { change_base = function(b) table.insert(_G.bases, b or "") end }
]])

check("plugin/jjseen.lua defines :Seen", lua("return vim.fn.exists(':Seen')") == 2)
check("and no :JJ command", lua("return vim.fn.exists(':JJ')") == 0)

-- open -----------------------------------------------------------------------

keys(":Seen<CR>")
check(
  "Seen opens a second window",
  wait(function()
    return wins() == 2
  end)
)
local s = side()
eq("the sidebar holds the left, 40 columns wide, with the cursor in it", {
  s.pos,
  s.width,
  s.current,
}, { { 0, 0 }, 40, true })
eq("files by folder with numbers, and the header counts", s.lines, {
  " feat/demo · 2 commits",
  " 0/5 seen · 0 changed",
  "",
  "  1   README.md",
  "  2   old.txt",
  " lua/",
  "  3   a.lua",
  "  4   b.lua",
  " src/",
  "  5   new.lua",
  "",
  " x tick · enter go to file",
  " q close",
})
eq(
  "jj-nvim-signs' base is the stack's fork point",
  lua("return _G.bases"),
  { "fork_point(trunk() | @)" }
)
eq("the cursor starts on the first file not yet seen", s.cursor, 4)
check("and the main window shows it", wait(shows("README.md")))

-- move -------------------------------------------------------------------------

keys("3j")
check("moving the cursor shows that file in the main window", wait(shows("lua/a.lua")))
eq("at its first change", main().line, 9)
eq("as a file opened by hand: with its filetype", main().ft, "lua")
keys("2k")
check(
  "a file the stack deletes shows as its diff",
  wait(function()
    local m = main()
    return m.name:match("seen://old%.txt$") and m.ft == "diff"
  end)
)
-- That diff open in a second window too: showing it again takes the buffer
-- that has its name, so the main window still reads as old.txt.
lua("vim.api.nvim_win_call(..., function() vim.cmd('split') end)", main().win)
keys("2j")
check(
  "the main window moves on to a.lua",
  wait(function()
    return #lua([[return vim.tbl_filter(function(w)
    return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)):match("/lua/a%.lua$") ~= nil
  end, vim.api.nvim_tabpage_list_wins(0))]]) == 1
  end)
)
keys("2k")
check(
  "back on old.txt, both windows hold the one buffer named for its diff",
  wait(function()
    return lua([[
      local bufs = {}
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local b = vim.api.nvim_win_get_buf(w)
        if vim.api.nvim_buf_get_name(b):match("seen://old%.txt$") then bufs[#bufs + 1] = b end
      end
      return #bufs == 2 and bufs[1] == bufs[2]
    ]])
  end)
)
lua("vim.api.nvim_win_close(..., false)", main().win)
check(
  "the second window closed",
  wait(function()
    return wins() == 2
  end)
)

-- jj in a shell gives old.txt text again while its deletion diff is shown:
-- the main window shows it as it is now, so x ticks what is on screen.
T.sh("echo 'agent text' >old.txt && jj squash >/dev/null 2>&1")
check(
  "a shown diff whose file is back on disk shows the file",
  wait(function()
    return shows("old.txt")() and main_last_line() == "agent text"
  end),
  vim.inspect({ main(), main_last_line() })
)
T.sh("rm old.txt && jj squash >/dev/null 2>&1")
check(
  "and a shown file jj deletes shows as its diff",
  wait(function()
    local m = main()
    return m.name:match("seen://old%.txt$") and m.ft == "diff" and main_last_line() == "-old"
  end),
  vim.inspect({ main(), main_last_line() })
)

-- tick -------------------------------------------------------------------------

--- The state seen lists for a file: seen, unseen, changed or conflict.
local function state(path)
  for _, f in ipairs(vim.json.decode(T.seen("--json").stdout).files) do
    if f.path == path then
      return f.state
    end
  end
end

-- No setup call so far: x ticks; space ticks nothing. The : command comes
-- after space in the input, so once it has run, space has done all it does.
keys("2j<Space>:lua _G.after_space = true<CR>")
check(
  "space on a file",
  wait(function()
    return lua("return _G.after_space")
  end)
)
eq(
  "ticks nothing: the row and the ticks file stay as they were",
  { side().lines[7], state("lua/a.lua") },
  { "  3   a.lua", "unseen" }
)
keys("x")
check(
  "x ticks the file under the cursor",
  wait(function()
    return side().lines[7] == "  3 ✓ a.lua"
  end)
)
s = side()
eq(
  "the header counts it, and the cursor stays",
  { s.lines[2], s.cursor },
  { " 1/5 seen · 0 changed", 7 }
)
local listed = T.seen()
check(
  "the tick is in the ticks file the command reads",
  listed.stdout:find("3  seen      lua/a.lua", 1, true),
  listed.stdout
)
keys("x")
check(
  "x again unticks it",
  wait(function()
    return side().lines[7] == "  3   a.lua"
  end)
)

local r = T.seen("mark", "src/new.lua", "README.md")
check("seen mark in a shell", r.code == 0, r.stderr)
check(
  "shows in the open sidebar",
  wait(function()
    local l = side().lines
    return l[10] == "  5 ✓ new.lua"
      and l[4] == "  1 ✓ README.md"
      and l[2] == " 2/5 seen · 0 changed"
  end)
)

-- An agent edits a.lua while the list shows it ticked: the row is stale, and
-- x on it must not tick the new diff the person has not seen.
T.seen("mark", "lua/a.lua")
check(
  "a.lua ticked from a shell",
  wait(function()
    return side().lines[7] == "  3 ✓ a.lua"
  end)
)
local a_ticks = vim.json.decode(T.seen("--json").stdout).ticks
local before_edit = vim.fn.readfile(a_ticks)
T.sh("sed -i 's/^A9$/A9 by agent/' lua/a.lua")
eq("the row still shows the tick", side().lines[7], "  3 ✓ a.lua")
keys("7Gx")
check(
  "x on it shows the file changed",
  wait(function()
    return side().lines[7] == "  3 ~ a.lua"
  end),
  vim.inspect(side())
)
eq(
  "and ticks nothing: the tick is the one made before the edit",
  vim.fn.readfile(a_ticks),
  before_edit
)
T.sh("sed -i 's/^A9 by agent$/A9/' lua/a.lua")
T.seen("unmark", "lua/a.lua")
check(
  "back as it was",
  wait(function()
    local l = side().lines
    return l[7] == "  3   a.lua" and l[1] == " feat/demo · 2 commits"
  end),
  vim.inspect(side())
)

-- jj in a shell changes a.lua on disk while the main window shows it: the
-- read that follows checks the buffer, so it shows what x would tick.
check("the main window shows a.lua", wait(shows("lua/a.lua")))
T.sh("echo 'SQUASHED LINE' >>lua/a.lua && jj squash >/dev/null 2>&1")
check(
  "after jj squash in a shell, the main window shows a.lua as it is now",
  wait(function()
    return main_last_line() == "SQUASHED LINE"
  end),
  main_last_line()
)
T.sh("sed -i '$d' lua/a.lua && jj squash >/dev/null 2>&1")
check(
  "and again once the line is gone",
  wait(function()
    return main_last_line() == "a20"
  end),
  main_last_line()
)
-- the same with 'noautoread': the sidebar reads the file again itself
lua("vim.o.autoread = false")
T.sh("echo 'NOAUTOREAD LINE' >>lua/a.lua && jj squash >/dev/null 2>&1")
check(
  "with 'noautoread', too, the main window shows a.lua as it is now",
  wait(function()
    return main_last_line() == "NOAUTOREAD LINE"
  end),
  main_last_line()
)
T.sh("sed -i '$d' lua/a.lua && jj squash >/dev/null 2>&1")
wait(function()
  return main_last_line() == "a20"
end)
lua("vim.o.autoread = true")
-- Unsaved changes in the main window are neither the file nor its diff:
-- x says so and ticks nothing.
local a_ticks_file = vim.json.decode(T.seen("--json").stdout).ticks
local a_ticks_before = vim.fn.readfile(a_ticks_file)
lua(
  "vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(...), 0, 1, false, { 'unsaved' })",
  main().win
)
keys("x")
check(
  "x with unsaved changes in the main window says so",
  wait(function()
    return table.concat(lua("return _G.notes or {}"), "\n"):find("unsaved changes", 1, true)
      or lua("return vim.v.errmsg .. vim.api.nvim_exec2('messages', { output = true }).output"):find(
        "unsaved changes",
        1,
        true
      )
  end)
)
eq("and ticks nothing", vim.fn.readfile(a_ticks_file), a_ticks_before)
lua("vim.api.nvim_win_call(..., function() vim.cmd('silent edit!') end)", main().win)
-- A rebase onto a trunk that moved a.lua's lines far from the stack's own:
-- the tick's hash stays, but the text on disk is new, and the main window
-- reads it again. Trunk moves in a workspace of its own, so this one's @
-- moves once, by the rebase, and no read between sees a.lua's hash move.
T.sh("jj workspace add ../trunkside >/dev/null 2>&1")
T.sh(
  "jj new main >/dev/null 2>&1 && sed -i '1i top 1' lua/a.lua && jj bookmark set main -r @ >/dev/null 2>&1",
  T.tmp .. "/trunkside"
)
local a_hash = vim.json.decode(T.seen("--json").stdout).files[3].hash
T.sh("jj rebase -b feat/demo -d main >/dev/null 2>&1")
eq(
  "a rebase onto lines far from the stack's own keeps a.lua's hash",
  vim.json.decode(T.seen("--json").stdout).files[3].hash,
  a_hash
)
check(
  "and the main window shows a.lua as it is on disk now",
  wait(function()
    return lua(
      "return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(...), 0, 1, false)[1]",
      main().win
    ) == "top 1"
  end),
  lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(...), 0, 2, false)", main().win)
)

keys("j<CR>")
check(
  "enter goes to the file",
  wait(function()
    local m = main()
    return m.current and shows("lua/b.lua")()
  end)
)
-- The person opens another file in the main window; enter on b.lua's row,
-- the cursor never having left it, must show b.lua again.
keys(":edit docs/guide.md<CR><C-w>h")
check(
  "back in the sidebar, the main window on a file of the person's",
  wait(function()
    return side().current and shows("docs/guide.md")()
  end)
)
keys("<CR>")
check(
  "enter shows the row's file, not the one last shown",
  wait(function()
    local m = main()
    return m.current and shows("lua/b.lua")()
  end),
  vim.inspect(main())
)
-- From the main window, the person writes a new file that sorts above b.lua:
-- the redraw moves the sidebar's cursor down with b.lua, and going back to
-- the sidebar must not be taken for a move.
keys(":edit lua/0new.lua<CR>")
lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'new' }); vim.cmd('write')")
check(
  "a file written in the repo joins the list, the cursor staying on b.lua",
  wait(function()
    local s = side()
    return s.lines[7] == "  3   0new.lua" and s.lines[9] == "  5   b.lua" and s.cursor == 9
  end),
  vim.inspect(side())
)
keys("<C-w>h")
wait(function()
  return side().current
end)
vim.wait(300, function()
  return false
end)
check("going back to the sidebar leaves the person's new file shown", shows("lua/0new.lua")())
keys("<C-w>l:edit lua/b.lua<CR>:bwipeout! lua/0new.lua<CR>")
T.sh("rm lua/0new.lua")
check(
  "the main window back on b.lua, the new file gone",
  wait(function()
    return shows("lua/b.lua")()
  end)
)

-- close and reopen ---------------------------------------------------------------

lua("vim.api.nvim_set_current_win(...)", side().win)
keys("q")
check(
  "q closes it",
  wait(function()
    return wins() == 1
  end)
)
eq(
  "and gives a jj-nvim-signs with no info() its configured base back",
  lua("return _G.bases"),
  { "fork_point(trunk() | @)", "" }
)

-- From here the stub has info(), as jj-nvim-signs' main has.
lua([[package.loaded.jjsigns.info = function() return { base = "trunk()", revision = "@" } end]])
keys(":Seen<CR>")
check(
  "Seen opens it again",
  wait(function()
    return wins() == 2
  end)
)
s = side()
eq("on the main window's file", s.cursor, 8)
eq("with every tick still there", { s.lines[2], s.lines[4], s.lines[10] }, {
  " 2/5 seen · 0 changed",
  "  1 ✓ README.md",
  "  5 ✓ new.lua",
})
keys(":Seen<CR>")
check(
  "Seen closes it",
  wait(function()
    return wins() == 1
  end)
)
eq("and gives jj-nvim-signs back the base info() gave before", lua("return _G.bases"), {
  "fork_point(trunk() | @)",
  "",
  "fork_point(trunk() | @)",
  "trunk()",
})

keys(":enew<CR>:Seen<CR>")
check(
  "opened over a file not in the list",
  wait(function()
    return wins() == 2
  end)
)
eq("it lands on the first file not yet seen", side().cursor, 5)
check(
  "old.txt, deleted, shows as its diff",
  wait(function()
    return main().name:match("seen://old%.txt$")
  end)
)
keys("x")
check(
  "ticked",
  wait(function()
    return side().lines[5] == "  2 ✓ old.txt"
  end)
)
keys(":Seen<CR>")
wait(function()
  return wins() == 1
end)
keys(":Seen<CR>")
check(
  "reopened over a deleted file's diff",
  wait(function()
    return wins() == 2
  end)
)
eq("it lands on that file, not on the first not yet seen", side().cursor, 5)
check("and leaves its diff in the main window", main().name:match("seen://old%.txt$"))
keys(":Seen<CR>")
wait(function()
  return wins() == 1
end)

-- a changed file ---------------------------------------------------------------

T.seen("mark", "lua/b.lua")
T.sh("sed -i 's/^B5$/B5 again/' lua/b.lua && jj squash")
keys(":Seen<CR>")
check(
  "a file edited since its tick shows changed",
  wait(function()
    local l = side().lines
    return l[8] == "  4 ~ b.lua" and l[2] == " 3/5 seen · 1 changed"
  end),
  vim.inspect(side())
)

-- A write in the repo redraws: the ticks file did not change, the diff did.
T.seen("mark", "lua/a.lua")
check(
  "a.lua ticked from a shell",
  wait(function()
    return side().lines[7] == "  3 ✓ a.lua"
  end)
)
lua(
  [[
  vim.api.nvim_set_current_win(...)
  vim.cmd("edit lua/a.lua")
  _G.a_reads = 0
  vim.api.nvim_create_autocmd("BufReadPost", { buffer = 0, callback = function() _G.a_reads = _G.a_reads + 1 end })
  vim.api.nvim_buf_set_lines(0, 8, 9, false, { "A9 edited" })
  vim.cmd("write")
]],
  main().win
)
check(
  "writing a file in the repo redraws the sidebar",
  wait(function()
    local l = side().lines
    return l[7] == "  3 ~ a.lua"
      and l[1] == " feat/demo · 3 commits"
      and l[2] == " 3/5 seen · 2 changed"
  end),
  vim.inspect(side())
)
eq("and does not read the written file again", lua("return _G.a_reads"), 0)

-- :Seen <rev> -------------------------------------------------------------------

keys(":Seen<CR>")
wait(function()
  return wins() == 1
end)
keys(":Seen feat/demo<CR>")
check(
  "Seen feat/demo opens the stack under that bookmark, without @'s edit",
  wait(function()
    local l = side().lines
    return l[1] == " feat/demo · 2 commits" and l[7] == "  3 ✓ a.lua"
  end),
  vim.inspect(side())
)
eq(
  "with jj-nvim-signs' base at its fork point",
  lua("return _G.bases[#_G.bases]"),
  "fork_point(trunk() | feat/demo)"
)
-- @ holds an edit to a.lua that feat/demo does not: the working copy's file
-- is not the text a tick of feat/demo keys, so a.lua shows as its diff.
keys("7G")
check(
  "a file the working copy holds otherwise than feat/demo shows as feat/demo's diff",
  wait(function()
    local m = main()
    return m.name:match("seen://lua/a%.lua$") and m.ft == "diff"
  end),
  vim.inspect(main())
)
-- README.md, shown as the file, is edited on disk with no jj command after:
-- the working copy no longer holds it as feat/demo does, and x must not
-- tick feat/demo's text under the edited file.
keys("4G")
check("README.md shows as the file", wait(shows("README.md")), vim.inspect(main()))
local rev_ticks = vim.json.decode(T.seen("-r", "feat/demo", "--json").stdout).ticks
local rev_before = vim.fn.readfile(rev_ticks)
T.sh("echo 'EDITED ON DISK' >>README.md")
keys("x")
check(
  "x on it then shows its diff",
  wait(function()
    local m = main()
    return m.name:match("seen://README%.md$") and m.ft == "diff"
  end),
  vim.inspect(main())
)
eq("and ticks nothing", vim.fn.readfile(rev_ticks), rev_before)
T.sh("sed -i '$d' README.md && jj status >/dev/null 2>&1")
check(
  "undone, and a jj command in a shell, it shows as the file again",
  wait(function()
    return shows("README.md")()
  end),
  vim.inspect(main())
)
keys(":Seen<CR>")
check(
  "Seen alone closes it",
  wait(function()
    return wins() == 1
  end)
)

-- a conflict -----------------------------------------------------------------------

T.sh([[
jj new main -m 'trunk moves' >/dev/null 2>&1
sed -i 's/^b5$/trunk b5/' lua/b.lua
jj bookmark set main -r @ >/dev/null 2>&1
jj rebase -b feat/demo -d main >/dev/null 2>&1
jj new feat/demo >/dev/null 2>&1
]])
lua([[
  _G.notes = {}
  vim.notify = function(m) table.insert(_G.notes, m) end
]])
keys(":Seen<CR>")
check(
  "a file in conflict shows !",
  wait(function()
    local l = side().lines
    return l[8] == "  4 ! b.lua" and vim.endswith(l[2], " · 1 conflict")
  end),
  vim.inspect(side())
)
local ticks_file = vim.json.decode(T.seen("--json").stdout).ticks
local function ticked(path)
  for _, l in ipairs(vim.fn.readfile(ticks_file)) do
    if vim.split(l, "\t", { plain = true })[3] == path then
      return true
    end
  end
  return false
end
check("b.lua, ticked before its conflict, still has its tick", ticked("lua/b.lua"))
keys("8Gx")
check(
  "x on it takes the tick off",
  wait(function()
    return not ticked("lua/b.lua")
  end)
)
local before = vim.fn.readfile(ticks_file)
keys("x")
check(
  "x again says it is in conflict",
  wait(function()
    return table
      .concat(lua("return _G.notes"), "\n")
      :find("in conflict, so not ticked: 'lua/b.lua'", 1, true)
  end),
  vim.inspect(lua("return _G.notes"))
)
eq("and ticks nothing", { vim.fn.readfile(ticks_file), side().lines[8] }, { before, "  4 ! b.lua" })

-- a main window that cannot leave its buffer ------------------------------------

lua(
  [[
  vim.o.hidden = false
  local w = ...
  local b = vim.api.nvim_win_get_buf(w)
  vim.api.nvim_buf_set_lines(b, 0, 1, false, { "unsaved" })
]],
  main().win
)
keys("4G")
check(
  "with 'nohidden' and a modified buffer, the move cannot show README.md",
  wait(function()
    return table.concat(lua("return _G.notes"), "\n"):find("E37", 1, true)
  end),
  vim.inspect(lua("return _G.notes"))
)
check("so the main window keeps its buffer", not shows("README.md")())
check(
  "and the cursor goes back to the row of the file it shows, so x cannot tick another",
  wait(function()
    return side().cursor == 8 and shows("lua/b.lua")()
  end),
  vim.inspect({ side(), main() })
)
lua("vim.o.hidden = true")
keys("4G<CR>")
check(
  "once it can, the move shows README.md, and enter goes there",
  wait(function()
    return main().current and shows("README.md")()
  end),
  vim.inspect(main())
)

-- a mistyped rev --------------------------------------------------------------

keys(":Seen nosuchrev<CR>")
check(
  "Seen with a rev jj rejects says so",
  wait(function()
    return table.concat(lua("return _G.notes"), "\n"):find("nosuchrev", 1, true)
  end),
  vim.inspect(lua("return _G.notes"))
)
check("and leaves the open sidebar as it was", wins() == 2 and type(side()) == "table")

-- a symlink ----------------------------------------------------------------------

keys(":Seen<CR>")
wait(function()
  return wins() == 1
end)
T.sh("ln -s README.md link.md && jj commit -m link >/dev/null 2>&1")
keys(":Seen<CR>")
local link
check(
  "a symlink the stack adds is listed",
  wait(function()
    for l, text in ipairs(side().lines) do
      if text:match(" link%.md$") then
        link = l
        return true
      end
    end
  end),
  vim.inspect(side())
)
keys(link .. "G")
check(
  "and shows as its diff, the path it stores, not its target's text",
  wait(function()
    local m = main()
    return m.name:match("seen://link%.md$") and m.ft == "diff"
  end),
  vim.inspect(main())
)

-- jj from a shell ---------------------------------------------------------------

T.sh("echo zed >0zed.txt && jj commit -m zed >/dev/null 2>&1")
local function line_with(pattern)
  for l, text in ipairs(side().lines) do
    if text:match(pattern) then
      return l
    end
  end
end
check(
  "a commit made in a shell shows in the open sidebar, with its number",
  wait(function()
    local l = line_with(" 0zed%.txt$")
    return l and side().lines[l]:match("^  1 ")
  end),
  vim.inspect(side())
)
T.sh("jj bookmark create feat/top -r @- >/dev/null 2>&1")
check(
  "a bookmark that renames the review shows in the header",
  wait(function()
    return side().lines[1]:match("^ feat/top · ")
  end),
  vim.inspect(side())
)
T.seen("mark", "0zed.txt")
check(
  "and a seen mark under the new name shows",
  wait(function()
    return line_with("✓ 0zed%.txt$")
  end),
  vim.inspect(side())
)
keys(line_with(" 0zed%.txt$") .. "G")
check("the cursor on 0zed.txt shows it", wait(shows("0zed.txt")))
local zed_line = line_with(" 0zed%.txt$")
T.sh("jj abandon feat/top >/dev/null 2>&1")
check(
  "when its file leaves the list, the row under the cursor shows its own file",
  wait(function()
    local l = side()
    return not line_with(" 0zed%.txt$")
      and l.cursor == zed_line
      and l.lines[zed_line]:match(" README%.md$")
      and shows("README.md")()
  end),
  vim.inspect({ side(), main() })
)

-- A read that a jj operation starts takes no snapshot: the operation holds the
-- state, and a snapshot of a file that keeps changing would make an operation,
-- which would start another read, on and on.
lua([[
  local core = require("jjseen.core")
  local review = core.review
  _G.reads = 0
  core.review = function(...)
    _G.reads = _G.reads + 1
    return review(...)
  end
]])
local function ops()
  return #vim.split(T.sh("jj --ignore-working-copy op log --no-graph -T 'id ++ \"\\n\"'"), "\n", {
    trimempty = true,
  })
end
T.sh("echo 'not yet snapshotted' >>README.md")
local before = ops()
T.sh("jj --ignore-working-copy bookmark create feat/probe -r main >/dev/null 2>&1")
check(
  "a jj operation from a shell starts a read",
  wait(function()
    return lua("return _G.reads") >= 1
  end)
)
vim.wait(500, function()
  return false
end)
eq("which makes no operation of its own", ops(), before + 1)
T.sh("jj --ignore-working-copy bookmark delete feat/probe >/dev/null 2>&1 && sed -i '$d' README.md")

-- x on a file that left the stack with no jj command (written back to its
-- trunk text outside nvim): the row under the cursor is then another file's,
-- and the main window shows it, so a second x ticks what is on screen.
check(
  "the cursor on README.md, shown",
  wait(function()
    local s = side()
    return s.lines[s.cursor]:match(" README%.md$") and shows("README.md")()
  end),
  vim.inspect({ side(), main() })
)
T.sh("sed -i '$d' README.md")
keys("x")
check(
  "x on it, gone from the stack, shows the file the row holds now",
  wait(function()
    local s = side()
    return not line_with(" README%.md$")
      and s.lines[s.cursor]:match(" link%.md$")
      and main().name:match("seen://link%.md$")
  end),
  vim.inspect({ side(), main() })
)

-- The cursor rests on a folder row and a commit from a shell shifts a file
-- row under it: x there shows that file and ticks nothing, as the main
-- window showed another.
keys("6G")
check(
  "the cursor on a folder row",
  wait(function()
    local s = side()
    return s.cursor == 6 and s.lines[6] == " lua/"
  end),
  vim.inspect(side())
)
T.sh("echo new >0new.txt && jj commit -m 0new >/dev/null 2>&1")
check(
  "a commit from a shell puts a file row under the cursor",
  wait(function()
    local s = side()
    return s.cursor == 6 and s.lines[6]:match(" old%.txt$")
  end),
  vim.inspect(side())
)
local ticks_now = vim.json.decode(T.seen("--json").stdout).ticks
local ticks_before = vim.fn.readfile(ticks_now)
keys("x")
check(
  "x there shows old.txt",
  wait(function()
    return main().name:match("seen://old%.txt$")
  end),
  vim.inspect(main())
)
check(
  "and says x again ticks it",
  vim.tbl_contains(
    lua("return _G.notes"),
    "seen: old.txt was not on screen: it is now, and x again ticks it"
  ),
  vim.inspect(lua("return _G.notes"))
)
eq("and ticks nothing", vim.fn.readfile(ticks_now), ticks_before)

-- The file under the cursor leaves the list while the person is in the main
-- window: coming back to the sidebar shows the row's new file.
keys("4G")
check(
  "the cursor on 0new.txt, shown",
  wait(function()
    local s = side()
    return s.cursor == 4 and s.lines[4]:match(" 0new%.txt$") and shows("0new.txt")()
  end),
  vim.inspect({ side(), main() })
)
keys("<C-w>l")
wait(function()
  return main().current
end)
-- the 0new commit took README.md's earlier edit too: abandoned, README.md
-- comes back, onto row 4
T.sh("jj abandon @- >/dev/null 2>&1")
check(
  "from a shell, 0new.txt leaves the list",
  wait(function()
    return not line_with(" 0new%.txt$") and side().lines[4]:match(" README%.md$")
  end),
  vim.inspect(side())
)
check("while the person is in the main window, it stays", main().name:match("/0new%.txt$"))
keys("<C-w>h")
check(
  "coming back to the sidebar shows the row's file",
  wait(function()
    return side().current and shows("README.md")()
  end),
  vim.inspect({ side(), main() })
)

-- The sidebar alone in its tab makes its own main window, with nvim's own
-- window options, not the sidebar's.
local function options(w)
  return lua(
    "local w = ...; return { vim.wo[w].signcolumn, vim.wo[w].wrap, vim.wo[w].cursorline }",
    w
  )
end
local function plain_wins()
  return lua([[return vim.tbl_filter(function(w)
    return vim.api.nvim_win_get_config(w).relative == ""
  end, vim.api.nvim_tabpage_list_wins(0))]])
end
keys(":only<CR>")
check(
  "with :only, the sidebar is alone",
  wait(function()
    return wins() == 1
  end)
)
keys("j")
check(
  "a move makes a main window on the right, the sidebar still 40 wide",
  wait(function()
    local s = side()
    return wins() == 2 and s.width == 40 and s.pos[2] == 0 and main().name ~= ""
  end),
  vim.inspect({ side(), main() })
)
eq("with nvim's own options", options(main().win), { "auto", true, false })
keys(":only<CR>")
wait(function()
  return wins() == 1
end)
-- a floating window open, as a hover or a notice, does not count as a window
lua([[vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
  { relative = "editor", row = 1, col = 1, width = 10, height = 2 })]])
keys("q")
check(
  "q on a sidebar alone, a float open, leaves a window of its own",
  wait(function()
    local s = side() -- a nil over RPC is vim.NIL
    return (s == nil or s == vim.NIL) and #plain_wins() == 1
  end),
  vim.inspect({ wins(), side() })
)
eq("with nvim's own options too", options(plain_wins()[1]), { "auto", true, false })

-- The sidebar's window ends while its buffer lives on: <C-w>T moves it to a
-- tab of its own, and a split of it outlives the first. The sidebar goes on
-- in the window left, with no "Invalid window id".
local function messages()
  return lua(
    [[return vim.v.errmsg .. "\n" .. vim.api.nvim_exec2("messages", { output = true }).output]]
  )
end
lua("vim.cmd('messages clear'); vim.v.errmsg = ''")
keys(":Seen<CR>")
check(
  "Seen opens it again",
  wait(function()
    return type(side()) == "table"
  end)
)
keys("<C-w>T")
check(
  "<C-w>T moves the sidebar to a tab of its own",
  wait(function()
    return lua("return #vim.api.nvim_list_tabpages()") == 2 and type(side()) == "table"
  end)
)
keys("j")
check(
  "where a move makes its main window and shows the row's file",
  wait(function()
    return wins() == 2 and main().name ~= ""
  end),
  vim.inspect({ side(), main() })
)
keys("<C-w>t<C-w>s")
local first = lua("return vim.fn.win_getid(vim.fn.winnr('j'))")
lua("vim.api.nvim_win_close(..., false)", first)
T.sh("echo more >>docs/guide.md && jj status >/dev/null 2>&1")
vim.wait(500, function()
  return false
end)
check(
  "a split of it outlives the first, and a read from jj comes in",
  wait(function()
    return type(side()) == "table" and line_with(" guide%.md$")
  end),
  vim.inspect(side())
)
check("with no error", not messages():find("Invalid window id", 1, true), messages())

-- The rev stops resolving (its bookmark deleted): each jj command elsewhere
-- starts a read that fails the same way, and the sidebar says so once.
keys(":Seen<CR>")
wait(function()
  return type(side()) ~= "table"
end)
keys(":Seen feat/demo<CR>")
wait(function()
  return type(side()) == "table" and side().lines[1]:match("^ feat/demo")
end)
lua("_G.notes = {}")
T.sh("jj bookmark delete feat/demo >/dev/null 2>&1")
for i = 1, 3 do
  -- a message of its own each time: the same one again is no operation
  T.sh(("jj describe -m 'again %d' >/dev/null 2>&1"):format(i))
  vim.wait(200, function()
    return false
  end)
end
local gone = vim.tbl_filter(function(n)
  return n:find("feat/demo", 1, true) ~= nil
end, lua("return _G.notes"))
eq("a rev that stops resolving is said once", #gone, 1)

-- Opened over a main window older than the read: a shell edit nvim has not
-- checked, or a diff shown before the sidebar last closed. The open brings
-- each up to date before x can tick it.
keys(":Seen<CR>")
wait(function()
  return type(side()) ~= "table"
end)
keys(":edit README.md<CR>")
wait(shows("README.md"))
lua("vim.o.autoread = false") -- no focus events, as in a terminal without them
T.sh("echo 'AGENT LINE' >>README.md && jj st >/dev/null 2>&1")
keys(":Seen<CR>")
check(
  "Seen opened over a file a shell changed shows the file as it is now",
  wait(function()
    return type(side()) == "table" and main_last_line() == "AGENT LINE"
  end),
  vim.inspect({ main(), main_last_line() })
)
lua("vim.o.autoread = true")
local link_line = line_with(" link%.md$")
keys(link_line .. "G")
check(
  "link.md shows as its diff",
  wait(function()
    return main().name:match("seen://link%.md$")
  end)
)
keys("q")
wait(function()
  return type(side()) ~= "table"
end)
T.sh("ln -sfn docs/guide.md link.md && jj st >/dev/null 2>&1")
keys(":Seen<CR>")
check(
  "Seen reopened over a diff from before shows the diff as it is now",
  wait(function()
    return type(side()) == "table"
      and vim.tbl_contains(
        lua(
          "return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(...), 0, -1, false)",
          main().win
        ),
        "+docs/guide.md"
      )
  end),
  vim.inspect(main())
)

-- A split of the sidebar: keys act on the row under the cursor of the window
-- the person is in, and q closes both, leaving none dead.
keys("<C-w>t:split<CR>")
wait(function()
  return #lua("return vim.fn.win_findbuf(vim.fn.bufnr())") == 2
end)
keys(line_with(" a%.lua$") .. "G")
check(
  "in a split of the sidebar, a move shows that split's row",
  wait(function()
    return shows("lua/a.lua")()
  end),
  vim.inspect(main())
)
lua("_G.bases = {}")
keys("q")
check(
  "q closes every window on the sidebar",
  wait(function()
    return lua([[return #vim.tbl_filter(function(b)
      return vim.bo[b].filetype == "jjseen"
    end, vim.tbl_map(vim.api.nvim_win_get_buf, vim.api.nvim_tabpage_list_wins(0)))]]) == 0
  end)
)
eq("and gives jj-nvim-signs its base back once", #lua("return _G.bases"), 1)

-- A window that cannot change its buffer ('winfixbuf') is no main window.
keys(":enew<CR>:set winfixbuf<CR>:Seen<CR>")
wait(function()
  return type(side()) == "table"
end)
keys("j")
check(
  "Seen over a 'winfixbuf' window shows the files in another",
  wait(function()
    return lua([[return #vim.tbl_filter(function(w)
      local b = vim.api.nvim_win_get_buf(w)
      return vim.bo[b].filetype ~= "jjseen" and vim.api.nvim_buf_get_name(b) ~= ""
        and not vim.wo[w].winfixbuf
    end, vim.api.nvim_tabpage_list_wins(0))]]) >= 1
  end),
  vim.inspect(lua("return vim.v.errmsg"))
)

-- Files of every shape tick: no final newline, empty, a BOM, latin1. nvim
-- reads each as it is; whether one changed on disk is nvim's own check.
T.sh([[
printf 'no newline' >nonl.txt
: >empty.txt
printf '\357\273\277with a bom\n' >bom.txt
printf 'caf\351\n' >latin.txt
jj commit -m shapes >/dev/null 2>&1
]])
check(
  "four files of odd shapes join the list",
  wait(function()
    return line_with(" nonl%.txt$")
      and line_with(" empty%.txt$")
      and line_with(" bom%.txt$")
      and line_with(" latin%.txt$")
  end),
  vim.inspect(side())
)
keys("<C-w>t")
for _, name in ipairs({ "nonl.txt", "empty.txt", "bom.txt", "latin.txt" }) do
  local pattern = " " .. vim.pesc(name) .. "$"
  keys(line_with(pattern) .. "G")
  wait(shows(name))
  keys("x")
  check(
    "x ticks " .. name,
    wait(function()
      local l = line_with(pattern)
      return l and side().lines[l]:match("✓ " .. vim.pesc(name) .. "$")
    end),
    vim.inspect({ side(), main(), lua("return _G.notes and _G.notes[#_G.notes]") })
  )
end

-- A read leaves a buffer's own 'autoread' as it was. The window that shows
-- latin.txt is the sidebar's main window here (main() would find the empty
-- 'winfixbuf' window of the test before).
local latin_buf = lua([[for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
  local b = vim.api.nvim_win_get_buf(w)
  if vim.api.nvim_buf_get_name(b):match("latin%.txt$") then return b end
end]])
lua("vim.api.nvim_buf_call(..., function() vim.cmd('setlocal noautoread') end)", latin_buf)
local reads_before = lua("return _G.reads")
T.sh("jj describe -m 'shapes, again' >/dev/null 2>&1")
wait(function()
  return lua("return _G.reads") > reads_before
end)
vim.wait(200, function()
  return false
end)
eq(
  "a read keeps the main window's own 'noautoread'",
  lua("return vim.api.nvim_get_option_value('autoread', { scope = 'local', buf = ... })", latin_buf),
  false
)

-- A window of another kind (a quickfix list) is no main window.
keys(":Seen<CR>")
wait(function()
  return type(side()) ~= "table"
end)
keys(":copen<CR>")
wait(function()
  return lua("return vim.bo.buftype") == "quickfix"
end)
keys(":Seen<CR>")
wait(function()
  return type(side()) == "table"
end)
keys("j")
vim.wait(500, function()
  return false
end)
local function window_kinds()
  return lua([[return vim.tbl_map(function(w)
    local b = vim.api.nvim_win_get_buf(w)
    return vim.bo[b].buftype .. ":" .. vim.fn.fnamemodify(vim.api.nvim_buf_get_name(b), ":t")
  end, vim.api.nvim_tabpage_list_wins(0))]])
end
check(
  "Seen from a quickfix window shows files elsewhere, the list kept",
  vim.tbl_contains(window_kinds(), "quickfix:"),
  vim.inspect(window_kinds())
)

vim.fn.jobstop(nvim)

-- setup ---------------------------------------------------------------------------

-- Everything above ran with no setup call. Here a fresh nvim, on a fresh
-- repo with no ticks, sets the tick key through setup().
repo = T.fixture("keys")
real = vim.uv.fs_realpath(repo)
nvim = start()
lua([[
  vim.o.columns, vim.o.lines = 160, 40
  _G.notes = {}
  vim.notify = function(m) table.insert(_G.notes, m) end
]])

--- Call setup with the Lua source of its argument, from line 1 of a chunk
--- named config.lua, as a person's config calls it; the error it raises, or
--- "" when it takes the argument.
local function setup(arg)
  return lua(
    [[local ok, err = pcall(load(...))
    return not ok and err or ""]],
    ('require("jjseen").setup(%s)'):format(arg),
    "@config.lua"
  )
end

local function is_open()
  return type(side()) == "table"
end

local function is_closed()
  return not is_open()
end

local HINT_X = " x tick · enter go to file"
local HINT_SPACE = " <Space> tick · enter go to file"

keys(":Seen<CR>")
check("Seen opens with no setup call", wait(is_open))
eq("and its hint line names x", side().lines[12], HINT_X)
eq("setup takes keys.tick", setup([[{ keys = { tick = "<Space>" } }]]), "")
T.seen("mark", "README.md")
check(
  "the sidebar open before setup keeps its key: redrawn, it names x",
  wait(function()
    local l = side().lines
    return l[4] == "  1 ✓ README.md" and l[12] == HINT_X
  end),
  vim.inspect(side())
)
keys("7G")
check("on a.lua, shown", wait(shows("lua/a.lua")))
keys("x")
check(
  "x ticks a.lua",
  wait(function()
    return side().lines[7] == "  3 ✓ a.lua"
  end),
  vim.inspect(side())
)
keys("x")
check(
  "and unticks it",
  wait(function()
    return side().lines[7] == "  3   a.lua"
  end),
  vim.inspect(side())
)

keys(":Seen<CR>")
wait(is_closed)
keys(":Seen<CR>")
check("the next sidebar opened", wait(is_open))
eq("names <Space> in its hint line", side().lines[12], HINT_SPACE)
check("starts on a.lua, shown", wait(shows("lua/a.lua")), vim.inspect(main()))
eq("its cursor there", side().cursor, 7)
-- The : command comes after x in the input, so once it has run, x has done
-- all it does.
keys("x:lua _G.after_x = true<CR>")
check(
  "x on a file",
  wait(function()
    return lua("return _G.after_x")
  end)
)
eq(
  "ticks nothing: the row and the ticks file stay as they were",
  { side().lines[7], state("lua/a.lua") },
  { "  3   a.lua", "unseen" }
)
keys("<Space>")
check(
  "space ticks the file under the cursor",
  wait(function()
    return side().lines[7] == "  3 ✓ a.lua"
  end),
  vim.inspect(side())
)
eq("in the ticks file the command reads", state("lua/a.lua"), "seen")
keys("<Space>")
check(
  "space again unticks it",
  wait(function()
    return side().lines[7] == "  3   a.lua"
  end),
  vim.inspect(side())
)
eq("there too", state("lua/a.lua"), "unseen")

-- The person opens a file of their own: space on a.lua's row shows a.lua,
-- ticks nothing, and the message names space as the key to tick it.
keys("<C-w>l:edit docs/guide.md<CR><C-w>h")
check(
  "back in the sidebar, the main window on a file of the person's",
  wait(function()
    return side().current and shows("docs/guide.md")()
  end),
  vim.inspect({ side(), main() })
)
keys("<Space>")
check("space there shows a.lua", wait(shows("lua/a.lua")), vim.inspect(main()))
check(
  "and says <Space> again ticks it",
  wait(function()
    return vim.tbl_contains(
      lua("return _G.notes"),
      "seen: lua/a.lua was not on screen: it is now, and <Space> again ticks it"
    )
  end),
  vim.inspect(lua("return _G.notes"))
)
eq("and ticks nothing", state("lua/a.lua"), "unseen")

-- What setup refuses, and the options stay as they were.
local refused = {
  { [[{ keys = { tick = "q" } }]], "keys.tick cannot start with q: q closes the sidebar" },
  { [[{ keys = { tick = "qt" } }]], "keys.tick cannot start with q: q closes the sidebar" },
  {
    [[{ keys = { tick = "<Enter>" } }]],
    "keys.tick cannot start with <CR>: <CR> goes to the file",
  },
  { [[{ keys = { tick = "" } }]], 'keys.tick must be a key, as "<Space>", got ""' },
  { [[{ keys = { tick = 1 } }]], 'keys.tick must be a key, as "<Space>", got 1' },
  { [[{ keys = { tik = "t" } }]], "there is no key keys.tik" },
  { [[{ keys = "t" }]], "keys must be a table, got string" },
  { [[{ keys = false }]], "keys must be a table, got boolean" },
  { [[{ key = { tick = "t" } }]], "there is no option key" },
  { [["t"]], "the options must be a table, got string" },
  { [[false]], "the options must be a table, got boolean" },
}
for _, r in ipairs(refused) do
  local err = setup(r[1])
  -- the error names the line that called setup, not one in jjseen
  eq("setup refuses " .. r[1], err, "config.lua:1: jjseen.setup: " .. r[2])
end
keys(":Seen<CR>")
wait(is_closed)
keys(":Seen<CR>")
wait(is_open)
eq("the next sidebar opened still ticks with space", side().lines[12], HINT_SPACE)

-- The key as the person writes it, and as a mapping writes it.
eq("setup takes <c-t>", setup([[{ keys = { tick = "<c-t>" } }]]), "")
keys(":Seen<CR>")
wait(is_closed)
keys(":Seen<CR>")
wait(is_open)
eq(
  "the hint line names it as a mapping writes it",
  side().lines[12],
  " <C-T> tick · enter go to file"
)
eq("setup takes a space as typed", setup([[{ keys = { tick = " " } }]]), "")
keys(":Seen<CR>")
wait(is_closed)
keys(":Seen<CR>")
wait(is_open)
eq("the hint line names it <Space>", side().lines[12], HINT_SPACE)

eq("setup with no options", setup("nil"), "")
keys(":Seen<CR>")
wait(is_closed)
keys(":Seen<CR>")
wait(is_open)
eq("gives the next sidebar opened x again", side().lines[12], HINT_X)
keys("x")
check(
  "and x ticks",
  wait(function()
    return side().lines[7] == "  3 ✓ a.lua"
  end),
  vim.inspect(side())
)

vim.fn.jobstop(nvim)
T.done()
