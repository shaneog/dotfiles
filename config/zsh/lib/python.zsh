#!/usr/bin/env zsh

# uv installs nothing published in the last week, for the reason lib/node.zsh
# gives for npm: a poisoned release is usually withdrawn within days. That
# covers `uvx` and `uv tool install` as well as a project's own dependencies.
#
# A variable and not ~/.config/uv/uv.toml: script/setup would move aside a
# uv.toml that something else had put there, and with it whatever index that
# file named.
#
# When the week is in the way, for one command: `uv add --exclude-newer 0d ...`.
export UV_EXCLUDE_NEWER="7 days"
