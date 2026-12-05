-- The core of seen: the files a jj stack adds over trunk, the hash that keys
-- each file's tick, and the ticks file. Both faces use it: the command (bin/seen,
-- through cli.lua) and the sidebar (init.lua). This is the only code that
-- writes ticks.
local M = {}

local uv = vim.uv

--- Run jj in dir and return its stdout, or nil and its error.
--- Output stays binary (no \r\n folding), so a hash sees the bytes jj wrote.
local function jj(dir, args)
  local cmd = { "jj", "--color=never" }
  vim.list_extend(cmd, args)
  local ok, proc = pcall(vim.system, cmd, { cwd = dir })
  if not ok then
    return nil, "cannot run jj: " .. tostring(proc)
  end
  local r = proc:wait()
  if r.code ~= 0 then
    local err = vim.trim(r.stderr or "")
    return nil, err ~= "" and err or ("jj exited " .. r.code)
  end
  return r.stdout or ""
end

--- Paths jj wrote NUL-separated: a newline in a path stays in it.
local function nul_split(text)
  local out = vim.split(text, "\0", { plain = true })
  if out[#out] == "" then
    out[#out] = nil
  end
  return out
end

local function lines(text)
  local out = vim.split(text, "\n", { plain = true })
  if out[#out] == "" then
    out[#out] = nil
  end
  return out
end

--- A path's folder (with its trailing slash, "" at the root) and its name.
function M.split_path(path)
  local dir, name = path:match("^(.*/)([^/]*)$")
  return dir or "", name or path
end

--- Files sort by folder, then by name, so a folder's files stay together in
--- the sidebar and the numbers mean the same in the command and the sidebar.
local function by_folder(a, b)
  local da, na = M.split_path(a.path or "")
  local db, nb = M.split_path(b.path or "")
  if da ~= db then
    return da < db
  end
  return na < nb
end

--- The path of a "diff --git a/X b/X" line, or nil when the two sides differ
--- (a rename or a copy, whose "rename to" or "copy to" line names it).
local function header_path(line)
  local rest = line:sub(#"diff --git a/" + 1)
  local half = (#rest - 3) / 2
  if half >= 1 and half % 1 == 0 then
    local a = rest:sub(1, half)
    if rest:sub(half + 1) == " b/" .. a then
      return a
    end
  end
end

--- Split `jj diff --git` output into one entry per file: { path, hash, diff }.
---
--- The hash is the tick's key: the sha256 of the file's own section with its
--- index lines dropped (kept before a "Binary files" line, the only trace of a
--- binary change) and each "@@ -a,b +c,d @@ text" line cut to "@@". It holds
--- when the stack is reworded, squashed, rebased onto a trunk that moved
--- other files, or lines of this one more than three away from the stack's
--- own (closer, they are in the hunk's context), or merges such a trunk in;
--- an edit to the file's lines changes it. It equals what the director's
--- shell pipeline prints:
---   jj diff --git --context 3 --color never \
---     --from 'fork_point(trunk() | REV)' --to REV | awk '...'
--- On a linear stack that diff is the one of -r 'trunk()..REV', so ticks
--- keyed by that one hold.
---@param text string
---@return table[] files in jj's order
function M.parse_diff(text)
  local files = {}
  local cur, index
  local function finish()
    if cur then
      cur.hash = vim.fn.sha256(table.concat(cur.key))
      cur.diff = table.concat(cur.raw)
      cur.key, cur.raw = nil, nil
      files[#files + 1] = cur
    end
  end
  for _, line in ipairs(lines(text)) do
    if line:sub(1, 11) == "diff --git " then
      finish()
      cur = { path = header_path(line), key = {}, raw = {}, body = false }
      index = nil
    end
    if cur then
      cur.raw[#cur.raw + 1] = line .. "\n"
      if line:sub(1, 6) == "index " then
        index = line
      else
        if line:sub(1, 2) == "@@" then
          cur.body = true
          line = "@@"
        elseif not cur.body then
          if line:sub(1, 7) == "Binary " and index then
            cur.key[#cur.key + 1] = index .. "\n"
          end
          local moved = line:match("^rename to (.*)$") or line:match("^copy to (.*)$")
          if moved then
            cur.path = moved
          end
        end
        cur.key[#cur.key + 1] = line .. "\n"
      end
    end
  end
  finish()
  return files
end

-- Ticks file ---------------------------------------------------------------

--- Where ticks live: $XDG_CONFIG_HOME/seen, else ~/.config/seen.
function M.config_dir()
  local xdg = os.getenv("XDG_CONFIG_HOME")
  if not xdg or xdg == "" then
    xdg = (os.getenv("HOME") or "") .. "/.config"
  end
  return xdg .. "/seen"
end

--- A name as one file name: "%" and "/" percent-encoded, and a leading "."
--- too, so no name reads as "." or ".." or hides.
local function file_name(s)
  s = s:gsub("%%", "%%25"):gsub("/", "%%2F")
  return (s:gsub("^%.", "%%2E"))
end

--- The folder of a repo's ticks: its folder's name and a hash of its whole
--- path, so the name stays short and two repos never share it. Each ticks
--- file's first line names the repo's whole path.
function M.repo_dir(repo)
  local name = vim.fs.basename(repo):sub(1, 64)
  return file_name(name) .. "-" .. vim.fn.sha256(repo):sub(1, 16)
end

--- mkdir -p, as a result: vim.fn.mkdir raises on failure.
function M.make_dir(dir)
  local ok, err = pcall(vim.fn.mkdir, dir, "p")
  if not ok then
    return nil, "cannot make " .. dir .. ": " .. tostring(err):gsub("^Vim:", "")
  end
  return true
end

-- Paths are kept as written, but for the three characters that would break
-- a line of the ticks file.
local function esc(s)
  return (s:gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n"))
end

local function unesc(s)
  return (s:gsub("\\(.)", { ["\\"] = "\\", t = "\t", n = "\n" }))
end

local HEADER = "# hash\tcommit\tpath\twho\twhen"

--- Read a ticks file: path -> { hash, commit, by, at }, its raw text, and
--- the lines it cannot read (one written by hand, say), which a write keeps
--- as they are. A missing file is no ticks; a file it cannot open is an
--- error, as reading it as no ticks would let the next tick write over it.
function M.read_ticks(file)
  local ticks, kept = {}, {}
  if not file then
    return ticks, "", kept
  end
  local f, err, code = io.open(file, "rb")
  if not f then
    if code == 2 then -- ENOENT
      return ticks, "", kept
    end
    return nil, "cannot read " .. file .. ": " .. tostring(err)
  end
  local raw = f:read("*a")
  f:close()
  for _, l in ipairs(lines(raw)) do
    -- the two header lines are written afresh; any other line is a tick,
    -- or kept as it is (a comment or a line written by hand)
    if l ~= "" and not l:match("^# seen ticks of review ") and l ~= HEADER then
      local hash, commit, path, by, at =
        l:match("^([^#\t][^\t]*)\t([^\t]*)\t([^\t]+)\t([^\t]*)\t([^\t]*)$")
      if hash then
        ticks[unesc(path)] = { hash = hash, commit = commit, by = by, at = at }
      else
        kept[#kept + 1] = l
      end
    end
  end
  return ticks, raw, kept
end

--- Write a ticks file whole: to a temporary file beside it, then a rename,
--- so a reader sees the old file or the new one, never a part of either.
local function write_ticks(review, ticks, kept)
  local dir = review.ticks_dir
  local out = {
    ("# seen ticks of review %s in %s\n"):format(review.name, review.repo),
    HEADER .. "\n",
  }
  local paths = vim.tbl_keys(ticks)
  table.sort(paths)
  for _, p in ipairs(paths) do
    local t = ticks[p]
    out[#out + 1] = table.concat({ t.hash, t.commit, esc(p), t.by, t.at }, "\t") .. "\n"
  end
  for _, l in ipairs(kept or {}) do
    out[#out + 1] = l .. "\n"
  end
  local tmp = ("%s/.%s.%d.%d"):format(
    dir,
    vim.fs.basename(review.ticks_file),
    uv.os_getpid(),
    uv.hrtime()
  )
  local f, err = io.open(tmp, "wb")
  if not f then
    return nil, err
  end
  -- A full disk shows at close, when the buffer is written out, not at write.
  local ok, werr = f:write(table.concat(out))
  local closed, cerr = f:close()
  if ok and not closed then
    ok, werr = nil, cerr
  end
  if ok then
    ok, werr = os.rename(tmp, review.ticks_file)
  end
  if not ok then
    os.remove(tmp)
    return nil, werr
  end
  return true
end

-- flock(2), through LuaJIT's ffi: the kernel lets a lock go when its holder
-- exits, so a writer that dies leaves no lock behind for others to take over.
local has_ffi, ffi = pcall(require, "ffi")
if has_ffi then
  pcall(ffi.cdef, "int flock(int fd, int operation);")
end
local LOCK_EX, LOCK_NB = 2, 4

--- Run fn holding the review's lock, so writers (the sidebar, a shell,
--- agents) take turns at reading, changing and writing the ticks file and no
--- tick is lost between them. A writer holds it for a read and a write, so
--- WAIT_MS is long; past it, the error names the lock that is held. An nvim
--- built without LuaJIT has no ffi: there the writes go unlocked, each still
--- whole by its rename.
local WAIT_MS = 2000
local function locked(review, fn)
  local lock = ("%s/.%s.lock"):format(review.ticks_dir, vim.fs.basename(review.ticks_file))
  local fd, err = uv.fs_open(lock, "a", 420)
  if not fd then
    return nil, err
  end
  local waited = 0
  while has_ffi and ffi.C.flock(fd, LOCK_EX + LOCK_NB) ~= 0 do
    -- EWOULDBLOCK, which is EAGAIN, is another writer; any other error is not
    local errno = ffi.errno()
    if errno ~= -uv.errno.EAGAIN then
      uv.fs_close(fd)
      return nil, ("cannot lock %s: errno %d"):format(lock, errno)
    elseif waited >= WAIT_MS then
      uv.fs_close(fd)
      return nil, "another writer holds the lock " .. lock
    end
    uv.sleep(10)
    waited = waited + 10
  end
  local ok, a, b = pcall(fn)
  uv.fs_close(fd) -- the lock goes with the file
  if not ok then
    return nil, a
  end
  return a, b
end

-- Review ---------------------------------------------------------------------

--- The repo's store (its .jj/repo), the same from every workspace of the
--- repo, so a review has one ticks file whichever workspace ticks it; and
--- the repo, the folder that holds that .jj.
local function repo_of(root)
  local store = root .. "/.jj/repo"
  local st = uv.fs_stat(store)
  if st and st.type == "file" then
    local f = io.open(store, "rb")
    if f then
      local to = vim.trim(f:read("*a"))
      f:close()
      store = to:sub(1, 1) == "/" and to or (root .. "/.jj/" .. to)
    end
  end
  store = uv.fs_realpath(store) or store
  return store, vim.fs.dirname(vim.fs.dirname(store))
end

--- Mark each file seen, changed, conflict or unseen against ticks, and count.
local function judge(review, ticks, raw)
  review.ticks_raw = raw
  review.seen, review.changed, review.conflict, review.unseen = 0, 0, 0, 0
  for _, f in ipairs(review.files) do
    f.tick = ticks[f.path]
    if review.conflicts[f.path] then
      f.state = "conflict"
    elseif not f.tick then
      f.state = "unseen"
    elseif f.tick.hash == f.hash then
      f.state = "seen"
    else
      f.state = "changed"
    end
    review[f.state] = review[f.state] + 1
  end
  return review
end

-- bookmarks are local and remote ones, each by its name (feat@origin is
-- feat), as the name is, not as a revset quotes it ("fix#1"), and split by
-- \x1f, which no name holds
local LOG = 'commit_id ++ "\\t" ++ change_id.short() ++ "\\t" ++ empty ++ "\\t" ++ conflict'
  .. ' ++ "\\t" ++ bookmarks.map(|b| stringify(b.name())).join("\\x1f") ++ "\\n"'

--- Everything about one review, read fresh from jj and the ticks file.
---
--- The stack's commits are trunk()..rev, looking down from rev only; its
--- files are what rev holds over fork_point(trunk() | rev), so a stack that
--- merges trunk back in lists its own changes, not trunk's. The review is
--- named by the first bookmark met walking down the commits from rev, so
--- `jj new <bookmark>` names it by the bookmark, and an edit made sitting
--- there keeps that name. With no bookmark on the commits, it is named by
--- the change id of the topmost commit that is not empty: never by an empty
--- @, which `jj new` makes afresh each time.
---@param dir string a directory in the repo
---@param rev string? a revset naming one commit, "@" when nil
---@param snapshot boolean? false to read without a snapshot of the working
--- copy: for a read that a jj operation started, as the operation holds the
--- state, and a snapshot would make an operation of its own
---@return table? review, string? err
function M.review(dir, rev, snapshot)
  rev = rev or "@"
  if vim.fn.isdirectory(dir) == 0 then
    return nil, "no such directory: " .. dir
  end
  local out, err = jj(dir, { "root" })
  if not out then
    return nil, ("no jj repo at %s (%s)"):format(vim.fn.fnamemodify(dir, ":p"), err)
  end
  local root = vim.trim(out)

  -- At most one snapshot of the working copy, first; then every call,
  -- resolving rev included, loads the repo at the operation that is newest
  -- then, so all of them see one @, one trunk() and one set of bookmarks,
  -- whatever jj runs meanwhile.
  if snapshot ~= false then
    out, err = jj(root, { "util", "snapshot" })
    if not out then
      return nil, err
    end
  end
  out, err =
    jj(root, { "op", "log", "--no-graph", "-n", "1", "--ignore-working-copy", "-T", "self.id()" })
  if not out then
    return nil, err
  end
  local op = vim.trim(out)
  local quiet = { "--at-op=" .. op }

  out, err = jj(root, vim.list_extend({ "log", "--no-graph", "-r", rev, "-T", LOG }, quiet))
  if not out then
    return nil, err
  end
  local heads = lines(out)
  if #heads ~= 1 then
    return nil, ("'%s' names %d revisions, not one"):format(rev, #heads)
  end
  local commit, change, _, top_conflict = unpack(vim.split(heads[1], "\t", { plain = true }))
  local range = ("trunk()..%s"):format(commit)
  -- The files: on a linear stack this diff is the one of trunk()..rev, byte
  -- for byte; on a stack that merges trunk back in, which jj will not diff
  -- as trunk()..rev for the gap the merge leaves, it is the stack's own
  -- changes over the trunk it merged.
  local span = { "--from", ("fork_point(trunk() | %s)"):format(commit), "--to", commit }

  out, err = jj(root, vim.list_extend({ "log", "--no-graph", "-r", range, "-T", LOG }, quiet))
  if not out then
    return nil, err
  end
  local review = {
    root = root,
    op = op,
    rev = rev,
    commit = commit,
    commits = 0,
    conflicts = {},
    unreadable = {},
  }
  review.store, review.repo = repo_of(root)
  local bookmark
  for _, l in ipairs(lines(out)) do
    local id, ch, empty, _, marks = unpack(vim.split(l, "\t", { plain = true }))
    if not bookmark and marks ~= "" then
      -- jj lists a commit's bookmarks by name; the one rev names comes first
      local names = vim.split(marks, "\31", { plain = true })
      local named = rev:match('^"(.+)"$') or rev:match("^'(.+)'$") or rev
      local bare = named:match("^(.+)@[^@]+$") -- feat@origin names feat
      bookmark = vim.tbl_contains(names, named) and named
        or bare and vim.tbl_contains(names, bare) and bare
        or names[1]
    end
    if not review.top and empty == "false" then
      review.top, review.change = id, ch
    end
    if review.top then
      review.commits = review.commits + 1
    end
  end
  if review.top then
    review.name = bookmark or review.change
  end
  review.ticks_dir = M.config_dir() .. "/" .. M.repo_dir(review.repo)
  if review.name then
    review.ticks_file = review.ticks_dir .. "/" .. file_name(review.name)
  end

  -- The a/ and b/ prefixes are forced: the paths are read from them, and
  -- the key is the hash of the diff as the item's pipeline sees it.
  out, err = jj(
    root,
    vim.list_extend({
      "--config=diff.git.show-path-prefix=true",
      "diff",
      "--git",
      "--context",
      "3",
      unpack(span),
    }, quiet)
  )
  if not out then
    return nil, err
  end
  -- A newline in a path splits jj's diff header, and the parts can read as
  -- another path. So a file counts only when exactly one section names a
  -- path that jj lists, NUL-separated, newlines kept; every other file jj
  -- lists is left out, and named in review.unreadable.
  local sections = M.parse_diff(out)
  out, err = jj(
    root,
    vim.list_extend(
      vim.list_extend({ "diff", "-T", 'target.path().display() ++ "\\0"' }, span),
      quiet
    )
  )
  if not out then
    return nil, err
  end
  local listed, claims = {}, {}
  for _, p in ipairs(nul_split(out)) do
    listed[p] = true
  end
  for _, f in ipairs(sections) do
    if f.path then
      claims[f.path] = (claims[f.path] or 0) + 1
    end
  end
  review.files = {}
  local counted = {}
  for _, f in ipairs(sections) do
    if f.path and listed[f.path] and claims[f.path] == 1 then
      review.files[#review.files + 1] = f
      counted[f.path] = true
    end
  end
  for p in pairs(listed) do
    if not counted[p] then
      review.unreadable[#review.unreadable + 1] = esc(p)
    end
  end
  table.sort(review.unreadable)
  table.sort(review.files, by_folder)
  review.by_path = {}
  for i, f in ipairs(review.files) do
    f.n = i
    review.by_path[f.path] = f
  end

  if top_conflict == "true" then
    out, err = jj(
      root,
      vim.list_extend(
        { "file", "list", "-r", commit, "-T", 'if(conflict, path.display() ++ "\\0")' },
        quiet
      )
    )
    if not out then
      return nil, err
    end
    for _, p in ipairs(nul_split(out)) do
      review.conflicts[p] = true
    end
  end

  local ticks, raw = M.read_ticks(review.ticks_file)
  if not ticks then
    return nil, raw
  end
  return judge(review, ticks, raw)
end

--- The files whose text in the working copy (@) is not their text at the
--- review's top commit, as a set of paths, read at the review's operation.
--- Empty when the review sits on @ or on the stack under an empty @. A face
--- that shows the working copy's file must not show these as the tick's
--- text: the tick keys the diff at the top commit.
---@return table<string, true>? paths, string? err
function M.unlike_working_copy(review)
  local out, err = jj(review.root, {
    "--at-op=" .. review.op,
    "diff",
    "--from",
    review.commit,
    "--to",
    "@",
    "-T",
    'target.path().display() ++ "\\0"',
  })
  if not out then
    return nil, err
  end
  local paths = {}
  for _, p in ipairs(nul_split(out)) do
    paths[p] = true
  end
  return paths
end

--- What a face says of each file in review.unreadable, before its path.
M.LEFT_OUT = "left out, as a newline in its path splits jj's diff: "

--- The review's name and size, and its counts, as the header shows them.
---@return string title, string counts
function M.summary(review)
  if not review.name then
    return ("nothing over trunk() at %s"):format(review.rev), "0 files"
  end
  local counts = ("%d/%d seen · %d changed"):format(review.seen, #review.files, review.changed)
  if review.conflict > 0 then
    counts = counts
      .. (" · %d conflict%s"):format(review.conflict, review.conflict == 1 and "" or "s")
  end
  return ("%s · %d commit%s"):format(
    review.name,
    review.commits,
    review.commits == 1 and "" or "s"
  ),
    counts
end

--- The files that arguments name: a number as the list shows it, a path as
--- the list shows it, or a glob ("lua/*.lua", "**/*_test.go"). Every argument
--- must name at least one file.
---@return table[]? files in list order, string? err naming each argument that matches no file
function M.match(review, args)
  local picked, missing = {}, {}
  for _, a in ipairs(args) do
    local hit = {}
    if a:match("^%d+$") then
      hit[1] = review.files[tonumber(a)]
    elseif review.by_path[a] then
      hit[1] = review.by_path[a]
    elseif a:find("[*?[{]") then
      local ok, glob = pcall(vim.glob.to_lpeg, a)
      if not ok then
        hit = nil
      end
      for _, f in ipairs(ok and review.files or {}) do
        if glob:match(f.path) then
          hit[#hit + 1] = f
        end
      end
    end
    if not hit then
      missing[#missing + 1] = "'" .. a .. "' (not a glob)"
      hit = {}
    elseif #hit == 0 then
      missing[#missing + 1] = "'" .. a .. "'"
    end
    for _, f in ipairs(hit) do
      picked[f.n] = f
    end
  end
  if #missing > 0 then
    return nil, "no file matches " .. table.concat(missing, ", ")
  end
  local files = {}
  for _, f in pairs(picked) do
    files[#files + 1] = f
  end
  table.sort(files, function(a, b)
    return a.n < b.n
  end)
  return files
end

--- Tick files as seen (on) or untick them (not on), and judge the review
--- again. The ticks file is read again under the lock, so a tick made
--- meanwhile elsewhere (the sidebar, another shell) is kept.
---@param files table[] files of this review
---@param on boolean
---@param by string? who ticks; $USER when nil
---@return table? review, table[]|string changed the files whose tick changed, or the error
function M.tick(review, files, on, by)
  if not review.ticks_file then
    return nil, "nothing to review over trunk() at " .. review.rev
  end
  -- A tick would hold the conflict's markers, and never show: conflict wins.
  local conflicted = {}
  for _, f in ipairs(on and files or {}) do
    if f.state == "conflict" then
      conflicted[#conflicted + 1] = "'" .. f.path .. "'"
    end
  end
  if #conflicted > 0 then
    return nil,
      "in conflict, so not ticked: " .. table.concat(conflicted, ", ") .. "; resolve, then tick"
  end
  local ok, err = M.make_dir(review.ticks_dir)
  if not ok then
    return nil, err
  end
  by = (by or os.getenv("USER") or "unknown"):gsub("[\t\n]", " ")
  local at = os.date("!%Y-%m-%dT%H:%M:%SZ")
  local changed = {}
  ok, err = locked(review, function()
    local ticks, rerr, kept = M.read_ticks(review.ticks_file)
    if not ticks then
      return nil, rerr
    end
    for _, f in ipairs(files) do
      if on or ticks[f.path] then
        changed[#changed + 1] = f
      end
      ticks[f.path] = on and { hash = f.hash, commit = review.top, by = by, at = at } or nil
    end
    return write_ticks(review, ticks, kept)
  end)
  if not ok then
    return nil, "cannot write " .. review.ticks_file .. ": " .. tostring(err)
  end
  local ticks, raw = M.read_ticks(review.ticks_file)
  if not ticks then
    return nil, raw
  end
  return judge(review, ticks, raw), changed
end

return M
