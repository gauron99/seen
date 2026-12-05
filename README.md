# seen

> **Prototype.** seen is a prototype, and much of its code was written with
> AI assistance. It may change in ways that break how you use it.

Tick the files of a jj stack as seen while you review it, the way a pull
request's "Viewed" box does, and see which ones changed since the tick.

Two faces over one Lua core:

- `seen`, a command for people and agents;
- `jjseen`, a Neovim sidebar: the stack's files on the left, the file on the
  right.

Both read and write the same ticks, so a tick made in one shows in the other.
It speaks jj only: revisions, bookmarks, change ids, `trunk()`.

## What it reviews

The stack is `trunk()..REV`: what REV adds over trunk, REV defaulting to `@`.
It looks down from REV only, so sit on the top of the stack (`jj new
<bookmark>`) or name it (`-r <bookmark>`). A repo with no remote has `trunk()`
at `root()`; set `revset-aliases."trunk()"` to name your trunk.

Its files are what REV holds over `fork_point(trunk() | REV)`. So a stack
that merges trunk back in (`jj new <stack> main`, as a pull request branch
that merges main) lists its own changes, not trunk's. When trunk and the
stack fork at more than one commit, as when each merged the other, there is
no one fork point, and seen fails with jj's error.

A review is named by the first bookmark met walking down the stack from REV:
the topmost one, when several commits carry one. So sitting on `jj new
item/x`, the review is `item/x`, and stays `item/x` when you edit there: the
ticks stay, and the files you edited show changed. Only a stack with no
bookmark is named by the change id of its topmost commit that is not empty,
never by an empty `@`, which `jj new` makes afresh each time. When one commit
carries several bookmarks, the one `-r` names wins, else the first by name.
A remote's bookmark counts by its name: with only `item/x@origin` on the
stack, as after `jj git fetch`, the review is `item/x`.

A stack with no bookmark is named by its top's change id, so a squash or an
abandon of that commit starts a new review, and its ticks seem gone: they stay
in the old review's file. A bookmark keeps the name through both.

## When a tick holds

A tick is keyed by the file's own diff over the stack: the sha256 of

    jj diff --git --context 3 --color never \
      --from 'fork_point(trunk() | REV)' --to REV FILE

with its `index` lines dropped (kept for a binary file) and each hunk header
cut to `@@`. On a linear stack that diff is the one of `-r 'trunk()..REV'`.
So a tick holds through a reword, a squash, and a rebase onto a trunk that
changed other files, or lines of the same file more than three away from the
stack's own (closer ones are in the diff's context), and a merge of such a
trunk into the stack. An edit to the file's own lines shows it as
**changed**. A file the stack leaves in conflict shows **conflict**, and
cannot be ticked until it is resolved. A renamed file is a new path with no
tick. A file whose path holds a newline splits jj's diff header and cannot be
read: it is left out of the list, and named.

## The command

    seen [list] [-R repo] [-r rev] [--json]
    seen mark   [-R repo] [-r rev] [--by who] <n|path|glob>...
    seen unmark [-R repo] [-r rev] <n|path|glob>...

```
$ seen
feat/demo · 2 commits · 2/5 seen · 1 changed
1  seen      README.md
2            old.txt
3  seen      lua/a.lua
4  changed   lua/b.lua
5            src/new.lua
$ seen mark 2 'lua/*.lua'
ticked old.txt
ticked lua/a.lua
ticked lua/b.lua
```

- `list` (or no command) lists the stack's files, numbered by folder, then by
  name, each `seen`, `changed`, `conflict` or blank. `--json` prints the same
  as JSON: the review's name, its counts and the ticks file, and each file's
  number, path, state, hash and tick.
- `mark` ticks files as seen: numbers and paths as `list` prints them, or
  quoted globs (`'lua/*.lua'`, `'**/*_test.go'`). It prints each path it
  ticks. An argument that matches no file, or names a file in conflict, fails
  the command, which names it and ticks nothing. Marking a changed file ticks
  its new diff. An argument of digits is always a number: name a file called
  `3` by a glob, `'[3]'`. A number is read against the stack as it is when
  `mark` runs: if the stack gained or lost a file since you listed it, the
  numbers have moved. An agent, or anyone ticking while the stack changes,
  should name files by path.
- `unmark` takes ticks off, the same way, and prints `unticked` for each
  path, or `not ticked` for a file that had no tick.
- `-R` (`--repository`) names the repo (default: the current directory),
  `-r` (`--revision`) the top of the stack (default: `@`), and `--by` who
  ticks (default: `$USER`). After `--`, every argument is a file, even one
  that starts with `-`. With `--json`, `unreadable` names any file left out.

`bin/seen` runs the Lua with `nvim -l`, so it needs `nvim` (0.10 or newer)
and `jj` (0.47; its templates and `jj util exec` are recent) on your `PATH`,
and nothing more. The tests run on nvim 0.12.6 and jj 0.47.1. Link it onto
your `PATH`:

    ln -s ~/repos/gauron/seen/bin/seen ~/.local/bin/seen

### As `jj seen`

Add the alias to your jj config (`jj config edit --user`); jj takes aliases
from config files only, not from `--config`:

```toml
[aliases]
seen = ["util", "exec", "--", "seen"]
```

## The sidebar

Put this repo on Neovim's runtimepath, as with lazy.nvim:

```lua
{ dir = "~/repos/gauron/seen" }
```

`:Seen [rev]` opens the sidebar on the left for the repo at Neovim's current
directory, or closes it. It lists the files by folder, with the numbers `seen
mark` takes, under a header with the review's name, its commit count and
`N/M seen · K changed`. A file shows `✓` when seen, `~` when changed, `!` in
conflict.

| key   | does                         |
|-------|------------------------------|
| x     | tick the file, or untick it  |
| enter | go to the file               |
| q     | close                        |

A setup call is optional: with none, the sidebar works as above. To tick
with another key than `x`, call it in your config:

```lua
require("jjseen").setup({ keys = { tick = "<Space>" } })
```

The key is written as for a mapping (`"<Space>"`, `"<C-t>"`, `"t"`), and
cannot be `enter` or `q`, nor start with one. The next sidebar opened takes
it, and its hint line and its messages name it; one open now keeps its key.
Each call starts from the defaults, and an option setup does not know is an
error.

Moving the cursor shows the file in the main window, at its first change. A
file the stack deletes, a symlink, and a file the working copy holds as other
text than the stack's top (as with `:Seen <bookmark>` while `@` holds an
edit) show as their diff: what you read is what you tick. Sitting on the top
of the stack (`jj new <bookmark>`), you read the files themselves. The tick
key ticks only the file the main window shows: on a row whose file it does
not show, it shows that file and ticks nothing.

The sidebar redraws when the ticks file changes, so a `seen mark` from a shell
or an agent shows at once; when jj changes the repo, so a commit, a rebase or
a bookmark made in a shell shows, and its numbers stay the ones `seen mark`
takes; and when you write a file in the repo. Closing it
loses no tick; reopening puts the cursor on the main window's file when the
list has it, else on the first file not yet seen.

## Where ticks are kept

Under `$XDG_CONFIG_HOME/seen` (`~/.config/seen`): a folder per repo, a plain
text file per review, a line per ticked file:

    <sha256>  <commit id>  <path>  <who>  <when>

The fields are split by tabs. The commit id is the stack's top when the file
was ticked; who is `$USER` or `--by`; when is UTC, as `2026-11-30T19:53:45Z`.
The folder is named by the repo's folder and a hash of its whole path, as
`seen-3f2a9c1b0d4e5a6b`, and each file's first line names the repo's path. The
file is named by the review, with `/` written as `%2F`. Workspaces of one repo
share their reviews.

Only `lua/jjseen/core.lua` writes the file, whole: it writes a new file beside
it and renames it over. It holds a lock on a file beside it (`flock`) while it
reads, changes and writes, so the sidebar and any number of `seen mark` runs
can tick at once and none loses another's tick. The kernel lets the lock go
when its holder exits, so a writer that dies leaves none behind; if a writer
hangs, the others give up after two seconds and name the lock it holds. The
lock needs Neovim built with LuaJIT, as its usual builds are; without it, the
writes go unlocked.

## Code

- `lua/jjseen/core.lua` - the stack's files, the hash a tick is keyed by, the ticks file
- `lua/jjseen/cli.lua` - the `seen` command, run by `bin/seen`
- `lua/jjseen/init.lua` - the sidebar, and `setup()`
- `plugin/jjseen.lua` - `:Seen`

`make check` runs stylua and the tests. The tests build a real jj repo in a
temporary folder (`tests/fixture.sh`); the sidebar's run in a headless nvim
that the test drives with keys over RPC.
