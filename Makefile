.PHONY: check lint test test-cli test-sidebar

# Everything a change must pass.
check: lint test

lint:
	stylua --check lua plugin tests
	sh -n bin/seen
	sh -n tests/fixture.sh

test: test-cli test-sidebar

# The seen command on a real jj repo the test builds: list, mark, unmark,
# the ticks file, and a tick across a reword, rebases and a squash.
test-cli:
	nvim --clean -l tests/test_cli.lua

# The :Seen sidebar in a real nvim, driven by keys over RPC.
test-sidebar:
	nvim --clean -l tests/test_sidebar.lua

mainpush:
	jj bookmark set main --to @ && jj git push --bookmark main
