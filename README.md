# seen

Mark the files of a jj change as seen while you review it, the way a pull
request's "Viewed" box does, and see which ones changed since.

- `seen list` - the change's files, numbered: seen, changed, or not yet
- `seen mark <n|path|glob>...` / `seen unmark ...` - tick or untick
- `seen tui` - the same list, live; move and tick with keys

State is a plain file per change under `~/.config/seen/`, outside the repo
under review, so a person and agents share it: one ticks in the TUI, the
other with the CLI, and each sees the other's marks.

A tick holds while the file's own diff from trunk is what it was: a
rebase or a squash keeps it, an edit to the file shows it as changed.
