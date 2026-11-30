-- The seen command. bin/seen runs this file with `nvim --clean -l`, so arg
-- holds the command line and lua/ is found from this file's own path.
vim.opt.rtp:prepend(vim.fn.fnamemodify(arg[0], ":p:h:h:h"))
local core = require("jjseen.core")

local SYNOPSIS = [[
usage: seen [list] [-R repo] [-r rev] [--json]
       seen mark   [-R repo] [-r rev] [--by who] <n|path|glob>...
       seen unmark [-R repo] [-r rev] <n|path|glob>...
]]

local USAGE = SYNOPSIS
  .. [[

Tick the files of a jj stack as seen while you review it, and see which ones
changed since. The stack is trunk()..rev, rev defaulting to @.

  list     the stack's files, numbered, each seen, changed, conflict or blank
  mark     tick files as seen; numbers and paths as list shows them, or
           quoted globs ('lua/*.lua'); a number is the stack's as it is
           now, so name files by path while the stack may change
  unmark   take ticks off

  -R, --repository repo  the repo to review (default: the current directory)
  -r, --revision rev     the top of the stack (default: @)
  --json                 list as JSON
  --by who               who ticks (default: $USER)
  --                     what follows is files, even if it starts with -

Ticks live under $XDG_CONFIG_HOME/seen (~/.config/seen).
]]

local function say(s)
  io.stdout:write(s, "\n")
end

local function fail(msg, code)
  io.stderr:write("seen: ", msg, "\n")
  return code or 1
end

local COMMANDS = { list = true, mark = true, unmark = true, help = true }
local VALUED = {
  ["-R"] = "repo",
  ["--repository"] = "repo",
  ["-r"] = "rev",
  ["--revision"] = "rev",
  ["--by"] = "by",
}

--- Parse argv into { cmd, repo, rev, by, json, files }, or nil and an error.
local function parse(argv)
  local o = { repo = ".", rev = "@", files = {} }
  local i, rest = 1, false
  while i <= #argv do
    local a = argv[i]
    if rest or a == "-" or a:sub(1, 1) ~= "-" then
      if not o.cmd then
        if not COMMANDS[a] then
          return nil, ("unknown command '%s'"):format(a)
        end
        o.cmd = a
      else
        o.files[#o.files + 1] = a
      end
    elseif a == "--" then
      rest = true
    elseif VALUED[a:match("^(%-%-[%w-]+)=") or ""] then
      -- --revision=@-, as jj takes it
      local opt, value = a:match("^(%-%-[%w-]+)=(.*)$")
      o[VALUED[opt]] = value
    elseif #a > 2 and a:sub(2, 2) ~= "-" and VALUED[a:sub(1, 2)] then
      -- -r@-, as jj takes it
      o[VALUED[a:sub(1, 2)]] = a:sub(3)
    elseif VALUED[a] then
      if argv[i + 1] == nil then
        return nil, a .. " needs a value"
      end
      o[VALUED[a]] = argv[i + 1]
      i = i + 1
    elseif a == "--json" then
      o.json = true
    elseif a == "-h" or a == "--help" then
      o.cmd = "help"
    else
      return nil, ("unknown option '%s'"):format(a)
    end
    i = i + 1
  end
  o.cmd = o.cmd or "list"
  if o.cmd == "list" and #o.files > 0 then
    return nil, "list takes no files"
  elseif (o.cmd == "mark" or o.cmd == "unmark") and #o.files == 0 then
    return nil, o.cmd .. " needs files: numbers, paths or globs"
  elseif o.json and o.cmd ~= "list" then
    return nil, "--json is for list"
  elseif o.by and o.cmd ~= "mark" then
    return nil, "--by is for mark"
  end
  return o
end

local function json(review)
  local files = {}
  for _, f in ipairs(review.files) do
    files[#files + 1] = {
      n = f.n,
      path = f.path,
      state = f.state,
      hash = f.hash,
      tick = f.tick or vim.NIL,
    }
  end
  return vim.json.encode({
    review = review.name or vim.NIL,
    root = review.root,
    rev = review.rev,
    commit = review.commit,
    top = review.top or vim.NIL,
    commits = review.commits,
    seen = review.seen,
    changed = review.changed,
    conflict = review.conflict,
    unseen = review.unseen,
    ticks = review.ticks_file or vim.NIL,
    files = files,
    -- files left out, as a newline in the path splits jj's diff: each path,
    -- with \n for its newlines
    unreadable = review.unreadable,
  })
end

local WORD = { seen = "seen", changed = "changed", conflict = "conflict", unseen = "" }

local function list(review)
  local title, counts = core.summary(review)
  say(title .. " · " .. counts)
  local w = #tostring(#review.files)
  for _, f in ipairs(review.files) do
    say((("%" .. w .. "d  %-8s  %s"):format(f.n, WORD[f.state], f.path)))
  end
end

local function main(argv)
  local o, err = parse(argv)
  if not o then
    return fail(err .. "\n" .. SYNOPSIS .. "seen --help says more", 2)
  end
  if o.cmd == "help" then
    io.stdout:write(USAGE)
    return 0
  end
  local review
  review, err = core.review(o.repo, o.rev)
  if not review then
    return fail(err)
  end
  for _, path in ipairs(review.unreadable) do
    io.stderr:write("seen: ", core.LEFT_OUT, path, "\n")
  end
  if o.cmd == "list" then
    if o.json then
      say(json(review))
    else
      list(review)
    end
    return 0
  end
  local files
  files, err = core.match(review, o.files)
  if not files then
    return fail(err)
  end
  local changed
  review, changed = core.tick(review, files, o.cmd == "mark", o.by)
  if not review then
    return fail(changed)
  end
  local did = {}
  for _, f in ipairs(changed) do
    did[f.path] = true
  end
  for _, f in ipairs(files) do
    if o.cmd == "mark" then
      say("ticked " .. f.path)
    else
      say((did[f.path] and "unticked " or "not ticked ") .. f.path)
    end
  end
  return 0
end

os.exit(main(arg))
