#!/bin/sh
# Build a jj repo with a two-commit stack over trunk, for the tests, and print
# its path. Run it with XDG_CONFIG_HOME set to a test directory: jj keeps a
# repo's config there (trunk() below), and seen keeps its ticks there.
#
#   main       README.md, docs/guide.md, lua/a.lua (a1..a20), lua/b.lua (b1..b10), old.txt
#   one        lua/a.lua: a9, a10 -> A9, A10; adds src/new.lua; deletes old.txt
#   two        README.md: a line more; lua/b.lua: b5 -> B5      <- feat/demo
#   @          empty, the review's seat (jj new feat/demo)
set -eu

repo=$1
rm -rf "$repo"
mkdir -p "$repo"
cd "$repo"

jj git init . >/dev/null 2>&1
jj config set --repo 'revset-aliases."trunk()"' main

mkdir -p docs lua src
printf '# demo\n\nA repo for the tests of seen.\n' >README.md
printf 'guide %s\n' 1 2 3 4 5 >docs/guide.md
seq 1 20 | sed 's/^/a/' >lua/a.lua
seq 1 10 | sed 's/^/b/' >lua/b.lua
echo old >old.txt
jj commit -m trunk >/dev/null 2>&1
jj bookmark create main -r @- >/dev/null 2>&1

sed -i 's/^a9$/A9/; s/^a10$/A10/' lua/a.lua
printf 'new 1\nnew 2\n' >src/new.lua
rm old.txt
jj commit -m one >/dev/null 2>&1

echo 'One line more.' >>README.md
sed -i 's/^b5$/B5/' lua/b.lua
jj commit -m two >/dev/null 2>&1
jj bookmark create feat/demo -r @- >/dev/null 2>&1

echo "$repo"
