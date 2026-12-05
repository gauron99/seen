-- jjseen: a sidebar on the left that lists the files of a jj stack, each
-- ticked as seen or not, with the file under the cursor shown on the right.
-- Ticks go through jjseen.core, the same as the seen command's, so a tick made
-- in either shows in both.
local core = require("jjseen.core")

local M = {}

local WIDTH = 40
local ns = vim.api.nvim_create_namespace("jjseen")
local BOX = { seen = "✓", changed = "~", conflict = "!", unseen = " " }
local HL = { seen = "DiagnosticOk", changed = "DiagnosticWarn", conflict = "DiagnosticError" }
local NAME_HL = { seen = "Comment", changed = "DiagnosticWarn", conflict = "DiagnosticError" }

-- What setup() sets, and the values it starts from.
local DEFAULTS = { keys = { tick = "x" } }
-- Keys the sidebar keeps, which no key setup() sets may take or start with.
local KEPT = { ["<CR>"] = "goes to the file", q = "closes the sidebar" }
-- The options in use; setup() replaces the table, never changes it.
local config = DEFAULTS

-- The open sidebar, or nil: { win, buf, main, dir, rev, review, rows, line,
-- watches, timer, snapshot, group, signs, base, tick_key }. rows maps a buffer
-- line to its file; tick_key names the key that ticks, as a mapping writes it.
local S

local function notify(msg, level)
  vim.notify("seen: " .. msg, level or vim.log.levels.WARN)
end

local function valid_win(win)
  return win and vim.api.nvim_win_is_valid(win)
end

--- Set the sidebar's window options on win, each the window's own (scope
--- local). Set as by :set, they would become the global values too, and a
--- window main_win() splits from the sidebar would take those for its new
--- buffer; set so, that window keeps Neovim's.
local function dress(win)
  for k, v in pairs({
    winfixwidth = true,
    winfixbuf = true,
    number = false,
    relativenumber = false,
    signcolumn = "no",
    foldcolumn = "0",
    cursorline = true,
    wrap = false,
    list = false,
    spell = false,
    colorcolumn = "",
  }) do
    vim.api.nvim_set_option_value(k, v, { win = win, scope = "local" })
  end
end

--- Is the sidebar open? When its window ended while its buffer lives on in
--- another (a split of it closed first, or <C-w>T), the sidebar moves to
--- that window, one in the current tab if it can, here, before any use.
local function alive()
  if not S then
    return false
  end
  -- of two windows on the sidebar (a split of it), the one the person is in
  local cur = vim.api.nvim_get_current_win()
  if cur ~= S.win and vim.api.nvim_win_get_buf(cur) == S.buf then
    S.win = cur
    return true
  end
  if valid_win(S.win) and vim.api.nvim_win_get_buf(S.win) == S.buf then
    return true
  end
  local wins = vim.fn.win_findbuf(S.buf)
  local tab = vim.api.nvim_get_current_tabpage()
  table.sort(wins, function(a, b)
    return (vim.api.nvim_win_get_tabpage(a) == tab and 0 or 1)
      < (vim.api.nvim_win_get_tabpage(b) == tab and 0 or 1)
  end)
  if not wins[1] then
    return false
  end
  S.win = wins[1]
  dress(S.win)
  return true
end

--- Does window w hold a file, or a diff the sidebar shows, not a window of
--- some other kind (a quickfix list, a terminal, help) that a file shown
--- there would put aside?
local function file_window(w)
  local b = vim.api.nvim_win_get_buf(w)
  return vim.bo[b].buftype == "" or vim.api.nvim_buf_get_name(b):match("^seen://") ~= nil
end

--- The window the files show in: the one :Seen started from, else another
--- window of the sidebar's tab, else a new one to its right.
local function main_win()
  local tab = vim.api.nvim_win_get_tabpage(S.win)
  -- a plain window of the tab that is not on the sidebar (nor a split of it)
  local function fit(w)
    return valid_win(w)
      and vim.api.nvim_win_get_tabpage(w) == tab
      and vim.api.nvim_win_get_buf(w) ~= S.buf
      and vim.api.nvim_win_get_config(w).relative == ""
      and not vim.wo[w].winfixbuf -- it could never show a file
      and file_window(w)
  end
  if fit(S.main) then
    return S.main
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    if fit(w) then
      S.main = w
      return w
    end
  end
  -- Opened on a buffer of its own, at the right edge, full height. Not by
  -- :vnew from the sidebar: its split shows the sidebar's buffer for a
  -- moment, and that would read as a split of the sidebar (see alive).
  local buf = vim.api.nvim_create_buf(false, false) -- a file window's buffer
  vim.bo[buf].bufhidden = "wipe"
  S.main = vim.api.nvim_open_win(buf, false, { split = "right", win = -1 })
  vim.api.nvim_win_set_width(S.win, WIDTH)
  return S.main
end

--- Read the review, and which of its files the working copy holds as other
--- text than the review's top commit: those show as their diff.
local function read(dir, rev, snapshot)
  local r, err = core.review(dir, rev, snapshot)
  if not r then
    return nil, err
  end
  r.unlike, err = core.unlike_working_copy(r)
  if not r.unlike then
    return nil, err
  end
  return r
end

local function render()
  local r = S.review
  local title, counts = core.summary(r)
  local lines = { " " .. title, " " .. counts, "" }
  local hls = { { 1, 0, -1, "Title" }, { 2, 0, -1, "Comment" } }
  local rows = {}
  local w = #tostring(#r.files)
  local dir
  for _, f in ipairs(r.files) do
    local d, name = core.split_path(f.path)
    if d ~= dir then
      dir = d
      if d ~= "" then
        lines[#lines + 1] = " " .. d
        hls[#hls + 1] = { #lines, 0, -1, "Directory" }
      end
    end
    local num = ("%" .. w .. "d"):format(f.n)
    local box = BOX[f.state]
    lines[#lines + 1] = "  " .. num .. " " .. box .. " " .. name
    rows[#lines] = f
    local at = 3 + #num
    hls[#hls + 1] = { #lines, 2, 2 + #num, "LineNr" }
    if HL[f.state] then
      hls[#hls + 1] = { #lines, at, at + #box, HL[f.state] }
      hls[#hls + 1] = { #lines, at + #box + 1, -1, NAME_HL[f.state] }
    end
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = " " .. S.tick_key .. " tick · enter go to file"
  lines[#lines + 1] = " q close"
  hls[#hls + 1] = { #lines - 1, 0, -1, "Comment" }
  hls[#hls + 1] = { #lines, 0, -1, "Comment" }

  vim.bo[S.buf].modifiable = true
  vim.api.nvim_buf_set_lines(S.buf, 0, -1, false, lines)
  vim.bo[S.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(S.buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    local l, from, to, group = unpack(h)
    vim.api.nvim_buf_set_extmark(S.buf, ns, l - 1, from, {
      end_col = to == -1 and #lines[l] or to,
      hl_group = group,
    })
  end
  vim.api.nvim_set_option_value(
    "statusline",
    " seen  " .. (r.name or r.rev):gsub("%%", "%%%%"),
    { win = S.win, scope = "local" }
  )
  S.rows = rows
end

local function line_of(path)
  for l, f in pairs(S.rows) do
    if f.path == path then
      return l
    end
  end
end

local function current()
  return S.rows[vim.api.nvim_win_get_cursor(S.win)[1]]
end

--- The new-side line of the first changed line in a file's diff.
local function first_change(diff)
  local line
  for l in diff:gmatch("[^\n]+") do
    if not line then
      line = tonumber(l:match("^@@ %-%S+ %+(%d+)"))
    elseif l:match("^[+-]") then
      return line
    elseif l:sub(1, 1) == " " then
      line = line + 1
    end
  end
  return line
end

--- A file name's path in the repo, as the list writes it, or nil for a
--- file outside the repo (or none). Both sides are real paths, so a symlink
--- on the way in does not hide a file in the repo.
local function rel(name)
  -- a file jj deleted has no real path of its own; its folder may still
  local real = name and name ~= "" and vim.uv.fs_realpath(name)
  if name and name ~= "" and not real then
    local dir = vim.uv.fs_realpath(vim.fs.dirname(name))
    real = dir and dir .. "/" .. vim.fs.basename(name)
  end
  local root = vim.uv.fs_realpath(S.review.root) or S.review.root
  root = root:gsub("/$", "")
  if real and real:sub(1, #root + 1) == root .. "/" then
    return real:sub(#root + 2)
  end
end

--- The path, as the list writes it, of what the main window shows now: a
--- file in the repo, or a diff that show() put up; nil for anything else.
local function main_path()
  if not valid_win(S.main) then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(S.main))
  return name:match("^seen://(.+)$") or rel(name)
end

--- Is a file shown as its diff, not as the working copy's file? So it is
--- for a file not on disk (the stack deletes it), a symlink (its change is
--- the path it stores, not its target's text), and a file the working copy
--- holds as other text than the review's top (the tick keys the top's).
local function as_diff(review, path)
  local st = vim.uv.fs_lstat(review.root .. "/" .. path)
  return not (st and st.type == "file") or review.unlike[path] == true
end

--- Read buffer b again when its file changed on disk since nvim read or
--- wrote it, as nvim's own check (checktime: the file's time and size) sees
--- it, with 'autoread' on for the check alone so nothing prompts; true when
--- it did. nvim knows what it read: no final newline, a BOM, an encoding.
--- A buffer with unsaved changes is left as it is.
local function reread(b)
  if vim.bo[b].modified then
    return false
  end
  local tick = vim.api.nvim_buf_get_changedtick(b)
  -- the buffer's own 'autoread', or nil when it follows the global value
  local had = vim.api.nvim_get_option_value("autoread", { scope = "local", buf = b })
  local ok, err = pcall(vim.api.nvim_buf_call, b, function()
    vim.cmd("setlocal autoread")
    vim.cmd("silent checktime " .. b)
    if had == nil then
      vim.cmd("set autoread<")
    else
      vim.api.nvim_set_option_value("autoread", had, { scope = "local", buf = b })
    end
  end)
  if not ok then
    notify(("%s could not be checked: %s"):format(vim.api.nvim_buf_get_name(b), err))
  end
  return vim.api.nvim_buf_get_changedtick(b) ~= tick
end

--- Does the main window show f as show() would: its diff for a file not on
--- disk, a symlink, or one the working copy holds otherwise, else the file?
local function showing(f)
  if not valid_win(S.main) then
    return false
  end
  local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(S.main))
  if as_diff(S.review, f.path) then
    return name == "seen://" .. f.path
  end
  return rel(name) == f.path
end

--- Put a file's diff in a scratch buffer.
local function fill(buf, f)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(f.diff, "\n", { trimempty = true }))
  vim.bo[buf].modifiable = false
end

--- Show a file in the main window, at its first change; true when it shows.
--- A file the stack deletes is not on disk, and what a symlink's change
--- holds is the path it stores, not its target's text: for both, the diff
--- shows instead. The window may not leave its buffer (modified, with
--- 'nohidden'): then it is false.
local function show(f)
  local path = S.review.root .. "/" .. f.path
  local shown = vim.api.nvim_win_call(main_win(), function()
    if not as_diff(S.review, f.path) then
      local ok, err = pcall(vim.cmd, "keepjumps edit " .. vim.fn.fnameescape(path))
      if not ok then
        notify(err)
        return false
      end
    else
      -- one buffer per name: a diff of this file still open elsewhere is reused
      local name, buf = "seen://" .. f.path, nil
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_name(b) == name then
          buf = b
        end
      end
      if not buf then
        buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_name(buf, name)
      end
      fill(buf, f)
      vim.bo[buf].bufhidden, vim.bo[buf].filetype = "wipe", "diff"
      local ok, err = pcall(vim.api.nvim_win_set_buf, 0, buf)
      if not ok then
        notify(err)
      end
      return ok
    end
    local l = first_change(f.diff)
    if l then
      l = math.max(1, math.min(l, vim.api.nvim_buf_line_count(0)))
      vim.api.nvim_win_set_cursor(0, { l, 0 })
      vim.cmd("normal! zz")
    end
    return true
  end)
  return shown
end

--- When the cursor moves to another line, show its file, unless the main
--- window shows it already: then that window's cursor stays where it was.
--- It runs on CursorMoved and on WinEnter: entering the sidebar, or a move
--- along the line, changes what the main window shows only after a read put
--- another file under the cursor (back_to clears S.line).
local function follow()
  if not alive() then
    return
  end
  local line = vim.api.nvim_win_get_cursor(S.win)[1]
  if line == S.line then
    return
  end
  S.line = line
  local f = S.rows[line]
  if f and not showing(f) and not show(f) then
    -- The main window kept its file: the cursor goes back to that file's
    -- row, so the tick key never ticks a file that is not on screen.
    local back = line_of(main_path() or "")
    if back then
      S.line = back
      vim.api.nvim_win_set_cursor(S.win, { back, 0 })
    end
  end
end

--- Take a new read as the sidebar's review. A file whose diff moved may
--- have changed on disk too, when jj ran in a shell: each buffer that shows
--- it is brought up to date now, so what the tick key ticks is what the
--- person can see. A file's buffer is checked (checktime; 'autoread'
--- reloads it), a diff is filled anew, and the main window, on a diff or on
--- a file jj deleted, shows the file as it is now.
local function take(r)
  local old = S.review
  S.review = r
  local main_buf = valid_win(S.main) and vim.api.nvim_win_get_buf(S.main)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_is_loaded(b) and vim.api.nvim_buf_get_name(b)
    local diff = name and name:match("^seen://(.+)$")
    local path = diff or (name and rel(name))
    local was, now = path and old.by_path[path], path and r.by_path[path]
    -- the main window shows the file as a diff and it should be the file now,
    -- or the other way round (it was deleted, or the working copy came to
    -- hold it otherwise than the top)
    local wrong_form = now and b == main_buf and (diff ~= nil) ~= as_diff(r, path)
    if now and b == main_buf and not diff and not wrong_form then
      -- the file on screen: read again when it changed on disk, 'autoread'
      -- or not, so its text is the text the tick keys. A rebase far from the
      -- stack's lines changes the file and keeps its diff, so this is asked
      -- on every read; a write of the person's own changes nothing.
      reread(b)
    elseif now and (not was or was.hash ~= now.hash or wrong_form) then
      if b == main_buf then
        -- show it anew: its new diff, or the file it is again
        show(now)
      elseif diff then
        fill(b, now)
      else
        local ok, cerr = pcall(vim.cmd, "checktime " .. b)
        if not ok then
          notify(("%s changed, and its buffer could not be checked: %s"):format(path, cerr))
        end
      end
    end
  end
end

--- After a redraw, put the cursor back on the row of f, the file it was on.
local function back_to(f)
  local l = f and line_of(f.path)
  if l then
    -- noted, so entering the sidebar later is not taken for a move
    S.line = l
    vim.api.nvim_win_set_cursor(S.win, { l, 0 })
  elseif f then
    -- f left the list, so the row under the cursor is another file's: the
    -- main window follows it now, or when the person comes back, so the
    -- tick key never ticks a file that is not on screen.
    S.line = nil
    if vim.api.nvim_get_current_win() == S.win then
      follow()
    end
  end
end

--- Read the review again from jj and the ticks file, and redraw, keeping the
--- cursor on its file.
local function refresh()
  if not alive() then
    return
  end
  local snapshot = S.snapshot
  S.snapshot = false
  local r, err = read(S.dir, S.rev, snapshot)
  if not r then
    -- once: each jj command elsewhere starts a read, and a rev that no longer
    -- resolves (its bookmark deleted) fails every one the same way
    if err ~= S.failed then
      notify(err .. " (the list is as it was)")
    end
    S.failed = err
    return
  end
  S.failed = nil
  local f = current()
  local left_out = table.concat(S.review.unreadable, "\n")
  take(r)
  render()
  back_to(f)
  if table.concat(r.unreadable, "\n") ~= left_out then
    for _, path in ipairs(r.unreadable) do
      notify(core.LEFT_OUT .. path)
    end
  end
end

--- Refresh soon, once for a burst of events (a rename writes two).
local function refresh_soon(snapshot)
  if S and S.timer then
    -- only a write snapshots the working copy: a read that a jj operation
    -- or a tick started finds the state in jj, and a snapshot of a file that
    -- keeps changing would make an operation, and so another read, on and on
    S.snapshot = S.snapshot or snapshot == true
    S.timer:stop()
    S.timer:start(30, 0, vim.schedule_wrap(refresh))
  end
end

local function toggle_tick()
  if not alive() then
    return
  end
  local f = current()
  if not f then
    return
  end
  -- The tick key ticks only the file on screen. On a row whose file the main
  -- window does not show (a redraw moved the rows under the cursor, or the
  -- person opened a file of their own), it shows that file and ticks nothing.
  if not showing(f) then
    if show(f) then
      S.line = vim.api.nvim_win_get_cursor(S.win)[1]
      notify(
        ("%s was not on screen: it is now, and %s again ticks it"):format(f.path, S.tick_key),
        vim.log.levels.INFO
      )
    end
    return
  end
  -- Unsaved changes on screen are neither the file nor its diff.
  if vim.bo[vim.api.nvim_win_get_buf(S.main)].modified then
    notify(f.path .. " has unsaved changes in the main window: write or undo them, then tick")
    return
  end
  -- The row as drawn decides tick or untick, as the person sees it; a fresh
  -- read checks it still holds. A file whose diff moved since the row was
  -- drawn is redrawn as it is now, and nothing is ticked: the person has not
  -- seen it yet.
  local r, err = read(S.dir, S.rev)
  if not r then
    notify(err)
    return
  end
  local now = r.by_path[f.path]
  if not now then
    notify(f.path .. " is no longer in the stack")
  elseif
    now.hash ~= f.hash
    or not r.unlike[f.path] ~= not S.review.unlike[f.path]
    or (not as_diff(r, f.path) and reread(vim.api.nvim_win_get_buf(S.main)))
  then
    -- its diff moved, the working copy came to hold it otherwise than the
    -- top (an edit no jj command has snapshotted), or the file on disk is
    -- newer than the text on screen: what is on screen is not what a tick
    -- would key
    notify(f.path .. " changed since the list was drawn: it shows as it is now, not ticked")
  else
    -- a tick that matches comes off; so does one on a file in conflict, which
    -- cannot match (its diff holds the markers) and cannot be ticked
    local on = not (f.tick and (f.tick.hash == f.hash or f.state == "conflict"))
    r, err = core.tick(r, { now }, on)
    if not r then
      notify(err)
      return
    end
  end
  take(r)
  render()
  back_to(f)
end

local function go_to_file()
  if not alive() then
    return
  end
  local f = current()
  if f then
    if not showing(f) and not show(f) then
      return
    end
    vim.api.nvim_set_current_win(main_win())
  end
end

--- Watch a folder: on_event(name) runs on the main loop, while the sidebar
--- is open. Returns the handle, or nil and why not.
local function watch_dir(dir, on_event)
  local h = vim.uv.new_fs_event()
  if not h then
    return nil, "no fs_event handle"
  end
  local ok, err = h:start(dir, {}, function(_, name)
    vim.schedule(function()
      if S then
        on_event(name)
      end
    end)
  end)
  if not ok then
    h:close()
    return nil, err
  end
  return h
end

--- Watch what changes the list from outside nvim: the ticks folder, so a
--- tick made elsewhere (seen mark in a shell, an agent) shows, under this
--- review's name or a new one; and the repo's operations, so a commit, a
--- rebase or a bookmark made in a shell shows, with the numbers seen mark
--- takes. Folders are watched, not files: a tick replaces the ticks file by
--- a rename, and each operation adds a head.
local function watch()
  S.watches = {}
  local dir = S.review.ticks_dir
  local h, err = core.make_dir(dir)
  if h then
    h, err = watch_dir(dir, function(name)
      if not name or name:sub(1, 1) == "." then
        return -- a temporary file or the lock
      end
      local file = S.review.ticks_file
      if file and name == vim.fs.basename(file) then
        local _, raw = core.read_ticks(file)
        if raw == S.review.ticks_raw then
          return -- the sidebar's own tick, drawn already
        end
      end
      refresh_soon()
    end)
  end
  if not h then
    notify(("cannot watch %s (%s): ticks from elsewhere show only on :Seen again"):format(dir, err))
  end
  S.watches[#S.watches + 1] = h
  local ops = S.review.store .. "/op_heads/heads"
  local oh, oerr = watch_dir(ops, function()
    refresh_soon(false)
  end)
  if not oh then
    notify(("cannot watch %s (%s): jj from elsewhere shows only on :Seen again"):format(ops, oerr))
  end
  S.watches[#S.watches + 1] = oh
end

--- jj-nvim-signs, when it is loaded, diffs against the stack's fork point
--- while the sidebar is open, so its signs cover the whole stack. Its base
--- before is kept, to give back on close; a jjsigns with no info() gets its
--- configured base back instead.
local function set_base()
  local signs = package.loaded.jjsigns
  if type(signs) == "table" and type(signs.change_base) == "function" then
    S.signs = signs
    if type(signs.info) == "function" then
      local ok, info = pcall(signs.info)
      S.base = ok and type(info) == "table" and info.base or nil
    end
    local rev = S.rev:match("^[%w_@./-]+$") and S.rev or ("(" .. S.rev .. ")")
    signs.change_base(("fork_point(trunk() | %s)"):format(rev))
  end
end

local function cleanup()
  if not S then
    return
  end
  local s = S
  S = nil
  for _, h in ipairs(s.watches or {}) do
    h:close()
  end
  if s.timer then
    s.timer:close()
  end
  pcall(vim.api.nvim_del_augroup_by_id, s.group)
  if s.signs then
    s.signs.change_base(s.base)
  end
end

--- Where the cursor starts: on the main window's file when the list has it,
--- else on the first file not yet seen, else on the first file.
local function start_line()
  local path = main_path()
  local l = path and line_of(path)
  if l then
    return l
  end
  local first
  for l = 1, vim.api.nvim_buf_line_count(S.buf) do
    local f = S.rows[l]
    if f then
      first = first or l
      if f.state ~= "seen" then
        return l
      end
    end
  end
  return first
end

--- An error in what setup() was given, blamed on the line that called it.
local function bad_option(msg)
  error("jjseen.setup: " .. msg, 3)
end

--- Set jjseen's options; each one left out keeps its default.
---
---   keys.tick  the key that ticks a file and unticks it (default "x"),
---              written as for a mapping: "<Space>", "<C-t>", "t"
---
--- A call is optional: with none, :Seen uses the defaults. Each call starts
--- from the defaults, and the next sidebar opened takes what it sets; one
--- open now keeps its keys. An option it does not know, or a value it cannot
--- use, is an error, and the options stay as they were.
function M.setup(opts)
  if opts == nil then
    opts = {}
  end
  if type(opts) ~= "table" then
    bad_option("the options must be a table, got " .. type(opts))
  end
  for name in pairs(opts) do
    if DEFAULTS[name] == nil then
      bad_option("there is no option " .. tostring(name))
    end
  end
  local keys = opts.keys
  if keys == nil then
    keys = {}
  end
  if type(keys) ~= "table" then
    bad_option("keys must be a table, got " .. type(keys))
  end
  for name, lhs in pairs(keys) do
    if DEFAULTS.keys[name] == nil then
      bad_option("there is no key keys." .. tostring(name))
    end
    if type(lhs) ~= "string" or lhs == "" then
      bad_option(('keys.%s must be a key, as "<Space>", got %s'):format(name, vim.inspect(lhs)))
    end
    -- a kept key is mapped nowait, so it fires before any key it starts
    for kept, does in pairs(KEPT) do
      if vim.startswith(vim.keycode(lhs), vim.keycode(kept)) then
        bad_option(("keys.%s cannot start with %s: %s %s"):format(name, kept, kept, does))
      end
    end
  end
  config = vim.tbl_deep_extend("force", DEFAULTS, opts)
end

--- Open the sidebar for the stack trunk()..rev of the repo at the current
--- directory, rev defaulting to @.
function M.open(rev)
  local dir = vim.fn.getcwd()
  rev = rev or "@"
  local review, err = read(dir, rev)
  if not review then
    -- an open sidebar stays, so a mistyped rev loses nothing
    notify(err, vim.log.levels.ERROR)
    return
  end
  for _, path in ipairs(review.unreadable) do
    notify(core.LEFT_OUT .. path)
  end
  M.close()
  local main = vim.api.nvim_get_current_win()
  vim.cmd("topleft " .. WIDTH .. "vnew")
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  S = { win = win, buf = buf, main = main, dir = dir, rev = rev, review = review, rows = {} }
  S.timer = vim.uv.new_timer()
  -- named here, as the map below reads it: a <Leader> in it is the leader now
  S.tick_key = vim.fn.keytrans(vim.keycode(config.keys.tick))

  local bo = vim.bo[buf]
  bo.buftype, bo.bufhidden, bo.swapfile, bo.buflisted = "nofile", "wipe", false, false
  bo.filetype = "jjseen"
  dress(win)

  local map = function(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  map(config.keys.tick, toggle_tick)
  map("<CR>", go_to_file)
  map("q", M.close)

  S.group = vim.api.nvim_create_augroup("jjseen", { clear = true })
  -- nested: the :edit in follow() fires BufRead, FileType and the rest, so
  -- the file gets its filetype and jj-nvim-signs attaches to it
  -- WinEnter too: after a read moved another file under the cursor while
  -- the person was away, coming back shows it. nvim 0.12 fires CursorMoved
  -- on entering a window as well; WinEnter keeps this from leaning on that.
  vim.api.nvim_create_autocmd({ "CursorMoved", "WinEnter" }, {
    group = S.group,
    buffer = buf,
    nested = true,
    callback = follow,
  })
  vim.api.nvim_create_autocmd("BufWipeout", { group = S.group, buffer = buf, callback = cleanup })
  -- The sidebar's window can end while its buffer lives on in another (a
  -- split of it closed first, or <C-w>T): alive() moves the sidebar there,
  -- and a redraw gives that window its statusline. With none left, the
  -- buffer is wiped, and cleanup has run.
  vim.api.nvim_create_autocmd("WinClosed", {
    group = S.group,
    callback = function(ev)
      if S and tonumber(ev.match) == S.win then
        vim.schedule(function()
          if alive() then
            render()
          end
        end)
      end
    end,
  })
  -- A file written in the repo may change its diff.
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = S.group,
    callback = function(ev)
      if S and rel(ev.file) then
        refresh_soon(true)
      end
    end,
  })

  -- What nvim holds may be older than this read: a shell edit it has not
  -- checked, a diff shown before the sidebar last closed. Taken against no
  -- earlier read, every listed file counts as moved, so each buffer that
  -- shows one is brought up to date before the tick key can tick it.
  S.review = { by_path = {}, unlike = {} }
  take(review)
  render()
  watch()
  set_base()
  local l = start_line()
  if l then
    vim.api.nvim_win_set_cursor(win, { l, 0 })
    follow()
  end
end

--- Close the sidebar. Ticks are in the ticks file, so nothing is lost.
function M.close()
  if not S then
    return
  end
  if alive() then
    -- a window to stay, when every plain window of the tab is on the sidebar
    -- (floating ones, a hover or a notice, do not count); then close every
    -- window on the sidebar, a split of it too, so none is left dead
    main_win()
    for _, w in ipairs(vim.fn.win_findbuf(S.buf)) do
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  cleanup()
end

function M.is_open()
  return alive()
end

--- :Seen - open the sidebar, or close it when it is open in this tab for the
--- same rev.
function M.toggle(rev)
  if
    M.is_open()
    and vim.api.nvim_win_get_tabpage(S.win) == vim.api.nvim_get_current_tabpage()
    and (rev == nil or rev == S.rev)
  then
    M.close()
  else
    M.open(rev)
  end
end

return M
