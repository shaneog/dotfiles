#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load '../helpers/common'

setup() {
  FAKE_HOME="$(mktemp -d)"
  guard_home "$FAKE_HOME"
}

teardown() {
  if [ -n "${FAKE_HOME:-}" ] && guard_home "$FAKE_HOME"; then
    rm -rf "$FAKE_HOME"
  fi
  return 0
}

run_setup() {
  ( cd "${CLONE:-$REPO}" && HOME="$FAKE_HOME" ./script/setup ) >/dev/null 2>&1
}

# A small clone of its own for a test to run setup from, where the test needs
# files in the clone that git does not track. script/setup works on whichever
# clone it is run from, and it moves such files, so the real one is not a
# test's to seed. The script is copied as it is on disk now.
make_clone() {
  CLONE="$FAKE_HOME/.dotfiles"
  mkdir -p "$CLONE/script" "$CLONE/config/zsh" "$CLONE/config/nvim" "$CLONE/ssh"
  cp "$REPO/script/setup" "$CLONE/script/setup"
  echo "# ours" > "$CLONE/config/zsh/.zshenv"
  echo "-- ours" > "$CLONE/config/nvim/init.lua"
  echo "# ours" > "$CLONE/config/starship.toml"
  echo "# ours" > "$CLONE/ssh/dotfiles.conf"
  echo "# ours" > "$CLONE/Brewfile"
  git -C "$CLONE" init -q
  git -C "$CLONE" add -A
}

# The home an earlier script/setup left behind: ~/.config and ~/.ssh as links
# to the clone's whole directories, and so other tools' files inside the clone.
make_whole_directory_home() {
  make_clone
  ln -s "$CLONE/config" "$FAKE_HOME/.config"
  ln -s "$CLONE/ssh" "$FAKE_HOME/.ssh"
  ln -s "$FAKE_HOME/.config/zsh/.zshenv" "$FAKE_HOME/.zshenv"
  mkdir -p "$FAKE_HOME/.config/some-other-tool"
  echo "keep me" > "$FAKE_HOME/.config/some-other-tool/state"
  echo "hidden" > "$FAKE_HOME/.config/.hidden-state"
  echo "example.com ssh-ed25519 AAAA" > "$FAKE_HOME/.ssh/known_hosts"
  echo "Host local" > "$FAKE_HOME/.ssh/config-local"
}

mode_of() { ls -ld "$1" | cut -c1-10; }

# Normalised snapshot of the home directory, and of the two directories setup
# links into: name plus symlink target.
snapshot() {
  local f
  for f in "$FAKE_HOME"/.* "$FAKE_HOME"/* "$FAKE_HOME"/.config/* "$FAKE_HOME"/.ssh/*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    case "${f##*/}" in .|..) continue ;; esac
    if [ -L "$f" ]; then echo "${f#"$FAKE_HOME"/} -> $(readlink "$f")"
    elif [ -d "$f" ]; then echo "${f#"$FAKE_HOME"/} (dir)"
    else echo "${f#"$FAKE_HOME"/} (file)"; fi
  done | sort
}

@test "never creates the four externally managed shell files" {
  run_setup
  local f
  for f in .profile .bashrc .zprofile .zshrc; do
    [ ! -e "$FAKE_HOME/$f" ] || { echo "setup created $f"; return 1; }
  done
}

@test "leaves pre-existing managed shell files untouched" {
  local f
  for f in .profile .bashrc .zprofile .zshrc; do
    echo "MANAGED CONTENT $f" > "$FAKE_HOME/$f"
  done
  run_setup
  for f in .profile .bashrc .zprofile .zshrc; do
    [ "$(cat "$FAKE_HOME/$f")" = "MANAGED CONTENT $f" ] \
      || { echo "setup modified $f"; return 1; }
  done
}

@test "links .zshenv into the repo" {
  run_setup
  [ -L "$FAKE_HOME/.zshenv" ]
  [ "$FAKE_HOME/.zshenv" -ef "$REPO/config/zsh/.zshenv" ]
}

@test "backs up a real .zshenv instead of clobbering it" {
  echo "PRE-EXISTING" > "$FAKE_HOME/.zshenv"
  run_setup
  [ -L "$FAKE_HOME/.zshenv" ]
  run cat "$FAKE_HOME"/.zshenv.bak.*
  assert_equal "$output" "PRE-EXISTING"
}

@test "is idempotent" {
  run_setup
  local first; first="$(snapshot)"
  run_setup
  local second; second="$(snapshot)"
  [ "$first" = "$second" ] || { diff <(echo "$first") <(echo "$second"); return 1; }
}

@test "links each entry git tracks under config, inside a real ~/.config" {
  run_setup
  [ -d "$FAKE_HOME/.config" ]
  [ ! -L "$FAKE_HOME/.config" ] || { echo "~/.config is a link"; return 1; }
  local entry
  for entry in gh ghostty git homebrew karabiner mise nvim starship.toml tmux zsh; do
    [ -L "$FAKE_HOME/.config/$entry" ] || { echo "$entry is not linked"; return 1; }
    [ "$FAKE_HOME/.config/$entry" -ef "$REPO/config/$entry" ] \
      || { echo "$entry points somewhere else"; return 1; }
  done
  [ "$FAKE_HOME/.Brewfile" -ef "$REPO/Brewfile" ]
}

@test "what another tool writes under ~/.config stays out of the clone" {
  # Regression: ~/.config was a link to the clone's config directory, so every
  # tool's state landed in a public repo's working tree, and went with the
  # clone when the clone was deleted.
  make_clone
  run_setup
  mkdir -p "$FAKE_HOME/.config/some-other-tool"
  echo "state" > "$FAKE_HOME/.config/some-other-tool/state"
  assert_equal "$(ls -A "$CLONE/config" | tr '\n' ' ')" "nvim starship.toml zsh " \
    "the clone's config directory"
}

@test "links the three things it names, and nothing else at the top of the clone" {
  # Regression: setup linked every top-level entry that a skip pattern did not
  # name, so a file added to the repo turned up in home as ~/.<name> until
  # somebody remembered the pattern.
  make_clone
  mkdir -p "$CLONE/test" "$CLONE/some-new-directory"
  echo "# ours" > "$CLONE/test/a.bats"
  echo "# ours" > "$CLONE/some-new-directory/file"
  echo "# ours" > "$CLONE/Makefile"
  echo "# ours" > "$CLONE/some-new-file"
  git -C "$CLONE" add -A
  run_setup
  # .dotfiles is the clone itself, which make_clone keeps in the home.
  assert_equal "$(ls -A "$FAKE_HOME" | LC_ALL=C sort | tr '\n' ' ')" \
    ".Brewfile .config .dotfiles .ssh .zshenv " "what setup left in the home"
}

@test "does not link what git does not track" {
  # A directory somebody is still working on, or one a tool left behind.
  make_clone
  mkdir -p "$CLONE/config/not-added-yet"
  run_setup
  [ ! -e "$FAKE_HOME/.config/not-added-yet" ] \
    || { echo "an untracked directory was linked"; return 1; }
  [ -d "$CLONE/config/not-added-yet" ] || { echo "it was moved out of the clone"; return 1; }
}

@test "leaves other tools' files under ~/.config where they are" {
  # Any machine that has been used already has files under ~/.config.
  mkdir -p "$FAKE_HOME/.config/some-other-tool"
  echo "keep me" > "$FAKE_HOME/.config/some-other-tool/state"
  run_setup
  assert_equal "$(cat "$FAKE_HOME/.config/some-other-tool/state")" "keep me"
  [ "$FAKE_HOME/.config/zsh" -ef "$REPO/config/zsh" ]
  run ls -d "$FAKE_HOME"/.config.bak.*
  [ "$status" -ne 0 ] || { echo "~/.config was moved aside: $output"; return 1; }
}

@test "moves aside an entry of the same name instead of deleting it" {
  mkdir -p "$FAKE_HOME/.config/nvim"
  echo "keep me" > "$FAKE_HOME/.config/nvim/init.lua"
  run_setup
  [ "$FAKE_HOME/.config/nvim" -ef "$REPO/config/nvim" ]
  local rescued
  rescued="$(cat "$FAKE_HOME"/.config/nvim.bak.*/init.lua 2>/dev/null)"
  [ "$rescued" = "keep me" ] || { echo "pre-existing content was destroyed"; return 1; }
}

@test "moves aside a file standing where ~/.config belongs" {
  echo "keep me" > "$FAKE_HOME/.config"
  run_setup
  [ "$FAKE_HOME/.config/zsh" -ef "$REPO/config/zsh" ]
  assert_equal "$(cat "$FAKE_HOME"/.config.bak.*)" "keep me"
}

@test "creates ~/.ssh private to its owner, with our config linked" {
  run_setup
  [ ! -L "$FAKE_HOME/.ssh" ] || { echo "~/.ssh is a link"; return 1; }
  assert_equal "$(mode_of "$FAKE_HOME/.ssh")" "drwx------" "the mode of ~/.ssh"
  [ -L "$FAKE_HOME/.ssh/dotfiles.conf" ]
  [ "$FAKE_HOME/.ssh/dotfiles.conf" -ef "$REPO/ssh/dotfiles.conf" ]
}

@test "a new ~/.ssh/config is the machine's own file, and reads ours" {
  run_setup
  [ ! -L "$FAKE_HOME/.ssh/config" ] || { echo "~/.ssh/config is a link"; return 1; }
  assert_equal "$(cat "$FAKE_HOME/.ssh/config")" "Include ~/.ssh/dotfiles.conf"
  assert_equal "$(mode_of "$FAKE_HOME/.ssh/config")" "-rw-------" "the mode of ~/.ssh/config"
}

@test "an existing ~/.ssh/config keeps its lines and mode, and reads ours first" {
  # What another tool manages there -- a corporate setup's hosts, say -- stays
  # where it is. The Include goes above it: a line under a Host or Match would
  # apply only to that block's hosts.
  mkdir -p "$FAKE_HOME/.ssh"
  printf 'Host managed.example\n  User someone\n' > "$FAKE_HOME/.ssh/config"
  chmod 644 "$FAKE_HOME/.ssh/config"
  run_setup
  run_setup
  assert_equal "$(head -1 "$FAKE_HOME/.ssh/config")" "Include ~/.ssh/dotfiles.conf"
  assert_equal "$(grep -c '^Include ~/.ssh/dotfiles.conf$' "$FAKE_HOME/.ssh/config")" "1" \
    "Include lines after two runs"
  assert_contains "$(cat "$FAKE_HOME/.ssh/config")" "$(printf 'Host managed.example\n  User someone')"
  assert_equal "$(mode_of "$FAKE_HOME/.ssh/config")" "-rw-r--r--" "the mode of ~/.ssh/config"
  assert_equal "$(cat "$FAKE_HOME"/.ssh/config.bak.*)" "$(printf 'Host managed.example\n  User someone')"
}

@test "what another tool writes to ~/.ssh/config never reaches the clone" {
  # The reason the file is the machine's own: a link into the clone hands every
  # later writer -- a managed setup, an installer adding its Include -- a way
  # into a public repo.
  make_clone
  run_setup
  printf 'Host internal.example\n  User someone\n' >> "$FAKE_HOME/.ssh/config"
  assert_equal "$(cat "$CLONE/ssh/dotfiles.conf")" "# ours" "the clone's ssh config"
  assert_equal "$(git -C "$CLONE" diff --name-only -- ssh; git -C "$CLONE" ls-files --others -- ssh)" "" \
    "what changed or appeared under the clone's ssh/"
}

@test "an Include below a Host line is reported, and the file left as it is" {
  mkdir -p "$FAKE_HOME/.ssh"
  printf 'Host managed.example\n  User someone\nInclude ~/.ssh/dotfiles.conf\n' > "$FAKE_HOME/.ssh/config"
  local before; before="$(cat "$FAKE_HOME/.ssh/config")"
  run --separate-stderr bash -c 'cd "$1" && HOME="$2" ./script/setup' _ "$REPO" "$FAKE_HOME"
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  assert_contains "$stderr" "applies only to those hosts"
  assert_equal "$(cat "$FAKE_HOME/.ssh/config")" "$before"
}

@test "a ~/.ssh/config linked into the clone by an earlier setup becomes a file" {
  make_clone
  mkdir -p "$FAKE_HOME/.ssh"
  # As earlier versions made it: to the clone's resolved path, and now dangling,
  # since the file it named has been renamed.
  ln -s "$(cd "$CLONE" && pwd -P)/ssh/config" "$FAKE_HOME/.ssh/config"
  run_setup
  [ ! -L "$FAKE_HOME/.ssh/config" ] || { echo "~/.ssh/config is still a link"; return 1; }
  assert_equal "$(cat "$FAKE_HOME/.ssh/config")" "Include ~/.ssh/dotfiles.conf"
  [ ! -e "$CLONE/ssh/config" ] || { echo "setup wrote through the link into the clone"; return 1; }
  run ls -d "$FAKE_HOME"/.ssh/config.bak.*
  [ "$status" -ne 0 ] || { echo "kept a copy of a link that held nothing: $output"; return 1; }
}

@test "a ~/.ssh/config linked anywhere else is moved aside" {
  mkdir -p "$FAKE_HOME/.ssh"
  echo "Host theirs" > "$FAKE_HOME/theirs"
  ln -s "$FAKE_HOME/theirs" "$FAKE_HOME/.ssh/config"
  run_setup
  [ ! -L "$FAKE_HOME/.ssh/config" ] || { echo "~/.ssh/config is still a link"; return 1; }
  [ "$(cat "$FAKE_HOME"/.ssh/config.bak.*)" = "Host theirs" ] || { echo "the link was not kept"; return 1; }
  assert_equal "$(cat "$FAKE_HOME/theirs")" "Host theirs" "what the link pointed at"
}

@test "a config-local with settings in it is reported, since nothing reads it" {
  mkdir -p "$FAKE_HOME/.ssh"
  printf '# a comment\nHost local\n' > "$FAKE_HOME/.ssh/config-local"
  run --separate-stderr bash -c 'cd "$1" && HOME="$2" ./script/setup' _ "$REPO" "$FAKE_HOME"
  assert_contains "$stderr" "config-local is no longer read"
  assert_equal "$(cat "$FAKE_HOME/.ssh/config-local")" "$(printf '# a comment\nHost local')"
}

@test "a config-local with nothing in it but comments is not reported" {
  mkdir -p "$FAKE_HOME/.ssh"
  echo "# Machine specific SSH config file" > "$FAKE_HOME/.ssh/config-local"
  run --separate-stderr bash -c 'cd "$1" && HOME="$2" ./script/setup' _ "$REPO" "$FAKE_HOME"
  refute_contains "$stderr" "config-local"
}

# ------------------------------------------------- from the whole-directory layout

@test "a home linked to the clone's whole directories gets its files back" {
  make_whole_directory_home
  run_setup

  [ ! -L "$FAKE_HOME/.config" ] || { echo "~/.config is still a link"; return 1; }
  [ ! -L "$FAKE_HOME/.ssh" ]    || { echo "~/.ssh is still a link"; return 1; }

  # Other tools' files: same path from home, no longer inside the clone.
  assert_equal "$(cat "$FAKE_HOME/.config/some-other-tool/state")" "keep me"
  assert_equal "$(cat "$FAKE_HOME/.config/.hidden-state")" "hidden"
  assert_equal "$(cat "$FAKE_HOME/.ssh/known_hosts")" "example.com ssh-ed25519 AAAA"
  assert_equal "$(cat "$FAKE_HOME/.ssh/config-local")" "Host local"
  assert_equal "$(ls -A "$CLONE/config" | tr '\n' ' ')" "nvim starship.toml zsh " \
    "the clone's config directory"
  assert_equal "$(ls -A "$CLONE/ssh")" "dotfiles.conf" "the clone's ssh directory"
  [ ! -L "$FAKE_HOME/.config/some-other-tool" ] \
    || { echo "another tool's directory was linked into the clone"; return 1; }

  # Ours: still in the clone, and reached through a link each.
  local entry
  for entry in .config/nvim .config/starship.toml .config/zsh .ssh/dotfiles.conf; do
    [ -L "$FAKE_HOME/$entry" ] || { echo "$entry is not a link"; return 1; }
    [ "$FAKE_HOME/$entry" -ef "$CLONE/${entry#.}" ] \
      || { echo "$entry points somewhere else"; return 1; }
  done
  [ "$FAKE_HOME/.zshenv" -ef "$CLONE/config/zsh/.zshenv" ]

  assert_equal "$(mode_of "$FAKE_HOME/.ssh")" "drwx------" "the mode of ~/.ssh"
  run ls -d "$FAKE_HOME"/.*.migrating "$FAKE_HOME"/.*.bak.*
  [ "$status" -ne 0 ] || { echo "left behind: $output"; return 1; }
}

@test "an interrupted move out of the clone is picked up where it stopped" {
  make_whole_directory_home
  # One entry had already been moved when the earlier run died.
  mkdir -p "$FAKE_HOME/.config.migrating"
  mv "$CLONE/config/some-other-tool" "$FAKE_HOME/.config.migrating/some-other-tool"
  run_setup
  assert_equal "$(cat "$FAKE_HOME/.config/some-other-tool/state")" "keep me"
  assert_equal "$(cat "$FAKE_HOME/.config/.hidden-state")" "hidden"
  [ ! -e "$FAKE_HOME/.config.migrating" ]
}

@test "an ssh key that had been kept in the clone moves out with everything else" {
  # A key is the worst thing to leave inside a clone of a public repo.
  make_whole_directory_home
  printf 'PRIVATE KEY\n' > "$FAKE_HOME/.ssh/id_ed25519"
  run_setup
  assert_equal "$(cat "$FAKE_HOME/.ssh/id_ed25519")" "PRIVATE KEY"
  [ ! -e "$CLONE/ssh/id_ed25519" ] || { echo "the key is still in the clone"; return 1; }
  [ "$FAKE_HOME/.ssh/dotfiles.conf" -ef "$CLONE/ssh/dotfiles.conf" ]
}
