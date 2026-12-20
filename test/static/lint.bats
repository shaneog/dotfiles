#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load '../helpers/common'

@test "every zsh file parses" {
  local f
  for f in "$REPO"/config/zsh/.zshenv "$REPO"/config/zsh/.zprofile \
           "$REPO"/config/zsh/.zshrc "$REPO"/config/zsh/.zlogin \
           "$REPO"/config/zsh/lib/*.zsh; do
    run "$ZSH_BIN" -n "$f"
    [ "$status" -eq 0 ] || { echo "parse failed: $f"; echo "$output"; return 1; }
  done
}

@test "every test shell that reads .zshrc is started one level down" {
  # run_login_shell says why. This is for the tests that build their own
  # environment: -f shells are exempt, since they read no startup file. A test
  # that needs a first-level shell says SHLVL=0 and puts a stand-in launchctl
  # on PATH.
  local offenders
  offenders="$(awk '
    { line = line $0 }
    /\\$/ { sub(/\\$/, " ", line); next }
    {
      if (line ~ /env -i / && line ~ /ZSH_BIN"? -[a-eg-z]*i[a-eg-z]* / && line !~ /SHLVL=/)
        print FILENAME ": " line
      line = ""
    }
  ' "$REPO"/test/helpers/*.bash "$REPO"/test/*/*.bats)"
  [ -z "$offenders" ] || {
    echo "interactive shells started with env -i and no SHLVL:"
    echo "$offenders"
    return 1
  }
}

@test "every autoloaded function parses" {
  local f
  for f in "$REPO"/config/zsh/autoload/*; do
    run "$ZSH_BIN" -n "$f"
    [ "$status" -eq 0 ] || { echo "parse failed: $f"; echo "$output"; return 1; }
  done
}

@test "every zsh plugin the shell reads is a formula the Brewfile installs" {
  # The plugins are read from Homebrew's share directory, each behind a guard
  # on its file. That guard is what keeps a shell starting without one, and it
  # is also what would hide a plugin nothing installs: no error, no feature.
  local formula count=0 missing=""
  while read -r formula; do
    count=$((count + 1))
    grep -qx "brew '$formula'" "$REPO/Brewfile" || missing="$missing $formula"
  done < <(grep -rhoE '\$HOMEBREW_PREFIX/share/zsh-[a-z-]+' "$REPO/config/zsh" | sed 's|.*/||' | sort -u)
  [ "$count" -ge 4 ] || { echo "only found $count plugins, the search did not work"; return 1; }
  [ -z "$missing" ] || { echo "read by the shell and not in the Brewfile:$missing"; return 1; }
}

@test "bash scripts parse and pass shellcheck" {
  local f
  for f in "$REPO"/script/* "$REPO"/test/vm/*; do
    [ -f "$f" ] || continue
    case "$f" in *.terminal) continue ;; esac
    run bash -n "$f"
    [ "$status" -eq 0 ] || { echo "parse failed: $f"; echo "$output"; return 1; }
    run shellcheck --severity=warning "$f"
    [ "$status" -eq 0 ] || { echo "shellcheck: $f"; echo "$output"; return 1; }
  done
}

@test "karabiner config is valid json" {
  run jq empty "$REPO/config/karabiner/karabiner.json"
  [ "$status" -eq 0 ]
}

@test "starship config is valid toml" {
  run python3 -c "import tomllib,sys; tomllib.load(open(sys.argv[1],'rb'))" \
    "$REPO/config/starship.toml"
  [ "$status" -eq 0 ]
}

@test "mise leaves a new release alone for a week, as its config asks" {
  # mise is asked, because a setting whose name it does not know is one it
  # reads past, and its own default of a day would then stand.
  command -v mise >/dev/null || skip_unless_ci "mise is not installed"
  run env -i HOME="$BATS_TEST_TMPDIR" PATH="$PATH" \
    MISE_GLOBAL_CONFIG_FILE="$REPO/config/mise/config.toml" mise settings get minimum_release_age
  assert_equal "$output" "7d"
}

@test "git config parses and keeps signing wired up" {
  run git config --file "$REPO/config/git/config" --list
  [ "$status" -eq 0 ]
  run git config --file "$REPO/config/git/config" --get gpg.ssh.allowedSignersFile
  [ "$status" -eq 0 ]
  run git config --file "$REPO/config/git/config" --get commit.gpgsign
  assert_equal "$output" "true"
}

@test "a tag made with this git config is signed, as a commit is" {
  command -v ssh-keygen >/dev/null 2>&1 || skip_unless_ci "ssh-keygen is not installed"
  local home="$BATS_TEST_TMPDIR/home" repo="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$home" "$repo"
  ssh-keygen -q -t ed25519 -N '' -f "$home/key"
  # Our config as the global one. The signing program is swapped for
  # ssh-keygen and a throwaway key, since 1Password is not there to ask.
  git_ours() {
    env -i HOME="$home" PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 \
      GIT_CONFIG_GLOBAL="$REPO/config/git/config" \
      git -C "$repo" -c gpg.ssh.program=ssh-keygen -c user.signingkey="$home/key.pub" \
          -c user.name=tester -c user.email=tester@example.com "$@"
  }
  git_ours init -q
  git_ours commit -q --allow-empty -m "one"
  run git_ours tag -m "a release" v1
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  assert_contains "$(git_ours cat-file -p v1)" "BEGIN SSH SIGNATURE" "the tag object"

  # The way out the config comment promises.
  run git_ours tag --no-sign light
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  assert_equal "$(git_ours cat-file -t light)" "commit" "what a --no-sign tag points at"
}

# A repository with this repo's git config as the global one, and a fresh
# private key staged in it: the one secret that can be made on the spot, so
# that no test file has to hold something a scanner would stop.
hook_repo() {
  git -c hook.probe.event=pre-commit -c hook.probe.command=true hook list pre-commit 2>/dev/null \
    | grep -qx probe || { skip_unless_ci "this git is older than 2.54 and reads no hook from its config"; return; }
  command -v gitleaks >/dev/null || { skip_unless_ci "gitleaks is not installed"; return; }
  command -v ssh-keygen >/dev/null || { skip_unless_ci "ssh-keygen is not installed"; return; }
  HOOK_HOME="$BATS_TEST_TMPDIR/home"
  HOOK_REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$HOOK_HOME" "$HOOK_REPO"
  git_hooked init -q
  echo "nothing to see" > "$HOOK_REPO/notes"
  git_hooked add notes
  git_hooked commit -q -m "one"
  ssh-keygen -q -t ed25519 -N '' -f "$HOOK_REPO/deploy-key"
  git_hooked add deploy-key
}

git_hooked() {
  env -i HOME="$HOOK_HOME" PATH="${HOOK_PATH:-$PATH}" GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL="$REPO/config/git/config" \
    git -C "$HOOK_REPO" -c commit.gpgsign=false -c commit.template= \
        -c user.name=tester -c user.email=tester@example.com "$@"
}

@test "a staged secret stops the commit, in a repository that has no hook of its own" {
  hook_repo
  [ "$(git_hooked rev-list --count HEAD)" = 1 ] || { echo "a clean commit was not made"; return 1; }

  run git_hooked commit -m "two"
  [ "$status" -ne 0 ] || { echo "the commit went through: $output"; return 1; }
  assert_contains "$output" "deploy-key" "what the refusal names"
  # gitleaks cuts a long line short, so the start of the key's body is what a
  # refusal that was not redacted would show.
  refute_contains "$output" "$(sed -n 2p "$HOOK_REPO/deploy-key" | cut -c1-40)" "the refusal"
  assert_equal "$(git_hooked rev-list --count HEAD)" "1" "the number of commits"

  # A repository's own hook still runs beside it, which a hooks directory in
  # core.hooksPath would have stopped.
  printf '#!/bin/sh\necho the repository hook ran\n' > "$HOOK_REPO/.git/hooks/pre-commit"
  chmod +x "$HOOK_REPO/.git/hooks/pre-commit"
  run git_hooked commit -m "two"
  [ "$status" -ne 0 ] || { echo "the commit went through: $output"; return 1; }
  assert_contains "$output" "the repository hook ran"
}

@test "the ways past the secret scan are the ones the config promises" {
  hook_repo
  run git_hooked commit -q --no-verify -m "two"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  git_hooked reset -q --soft HEAD~1

  git_hooked config hook.gitleaks.enabled false
  run git_hooked commit -q -m "two"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  assert_equal "$(git_hooked rev-list --count HEAD)" "2" "the number of commits"
}

@test "without gitleaks a commit goes ahead, and says nothing scanned it" {
  hook_repo
  # A PATH holding git alone: the hook's own shell is the one git was built
  # with, and gitleaks cannot be hidden from a PATH that has its directory.
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  ln -s "$(command -v git)" "$bin/git"
  HOOK_PATH="$bin" run git_hooked commit -m "two"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  assert_contains "$output" "gitleaks is not installed, so nothing scanned this commit"
  assert_equal "$(git_hooked rev-list --count HEAD)" "2" "the number of commits"
}

@test "a merge conflict shows only the lines that differ" {
  local repo="$BATS_TEST_TMPDIR/conflict"
  mkdir -p "$repo"
  # Our config as the global one. Signing is off because 1Password is not there
  # to ask, and merge.ff because a conflict needs a real merge to happen in.
  git_ours() {
    env -i HOME="$BATS_TEST_TMPDIR" PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 \
      GIT_CONFIG_GLOBAL="$REPO/config/git/config" \
      git -C "$repo" -c commit.gpgsign=false -c merge.ff=false \
          -c user.name=tester -c user.email=tester@example.com "$@"
  }
  git_ours init -q -b main
  printf 'first\nlast\n' > "$repo/file"
  git_ours add file
  git_ours commit -q -m "base"
  # Both sides add the same line and then a different one.
  git_ours checkout -q -b theirs
  printf 'first\nshared\ntheirs\nlast\n' > "$repo/file"
  git_ours commit -q -am "theirs"
  git_ours checkout -q main
  printf 'first\nshared\nours\nlast\n' > "$repo/file"
  git_ours commit -q -am "ours"

  run git_ours merge theirs
  [ "$status" -ne 0 ] || { echo "expected a conflict: $output"; return 1; }
  cat "$repo/file"
  assert_equal "$(sed -n 1,3p "$repo/file" | tr '\n' ' ')" "first shared <<<<<<< HEAD " \
    "the line both sides added, above the conflict"
  assert_equal "$(grep -c '^shared$' "$repo/file")" "1" "copies of the line both sides added"
  # Still a three-way conflict: the common ancestor keeps its marker.
  assert_contains "$(cat "$repo/file")" "|||||||"
}

@test "allowed signers file is well formed" {
  # principal, then options/keytype, then the key material
  run grep -cE '^[^#].* (ssh-ed25519|ssh-rsa|ecdsa-) ' "$REPO/config/git/allowed_signers"
  [ "$status" -eq 0 ]
  [ "$output" -ge 1 ]
}

@test "tmux config loads without error" {
  # The config bootstraps TPM by cloning it, so hand it a throwaway HOME with a
  # stub already in place. Otherwise this "static" test clones plugins over
  # the network -- into this repo, since ~/.config/tmux is a link into it.
  local home="$BATS_TEST_TMPDIR/home"
  mkdir -p "$home/.config/tmux/plugins/tpm"
  printf '#!/bin/sh\nexit 0\n' > "$home/.config/tmux/plugins/tpm/tpm"
  chmod +x "$home/.config/tmux/plugins/tpm/tpm"

  run env HOME="$home" tmux -L dotfiles-test -f "$REPO/config/tmux/tmux.conf" \
    new-session -d -s probe
  [ "$status" -eq 0 ] || echo "$output"
  tmux -L dotfiles-test kill-server 2>/dev/null || true
  [ "$status" -eq 0 ]

  # and nothing was fetched
  [ "$(ls "$home/.config/tmux/plugins")" = "tpm" ] \
    || { echo "the config fetched plugins during a static test"; return 1; }
}

# Homebrew reads its own file, so this needs Homebrew.
# bats test_tags=macos
@test "Brewfile is parseable and declares the test tooling" {
  run brew bundle list --file "$REPO/Brewfile"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qx bats-core
  echo "$output" | grep -qx shellcheck
}

# Homebrew again.
# bats test_tags=macos
@test "the opt-in Brewfile is parseable" {
  run brew bundle list --cask --file "$REPO/Brewfile.desk"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  echo "$output" | grep -qx elgato-stream-deck || { echo "$output"; return 1; }
}

@test "script/macos only touches known domains" {
  # nvram and pam are pseudo-domains: settings that are not a `defaults write`
  # but belong in the same table, so apply, --check and the tests stay one list.
  local known="NSGlobalDomain com.apple.desktopservices com.apple.dock com.apple.finder com.apple.print.PrintingPrefs com.apple.Terminal nvram pam"
  local d
  # the settings table
  for d in $(grep -oE '^[[:space:]]+"[A-Za-z][A-Za-z0-9.]*\|' "$REPO/script/macos" \
               | tr -d '"|[:blank:]' | sort -u); do
    echo "$known" | grep -qw "$d" || { echo "unknown domain in the table: $d"; return 1; }
  done
  # and anything written outside it
  for d in $(grep -oE '^[[:space:]]*defaults write [A-Za-z0-9.-]+' "$REPO/script/macos" \
               | awk '{print $3}' | sort -u); do
    echo "$known" | grep -qw "$d" || { echo "unknown domain written directly: $d"; return 1; }
  done
}

@test "every settings table entry is well formed" {
  # A typo'd row would otherwise do nothing at all, quietly.
  local line type when count=0
  while IFS= read -r line; do
    count=$((count + 1))
    [ "$(echo "$line" | awk -F'|' '{print NF}')" -eq 6 ] \
      || { echo "expected 6 fields: $line"; return 1; }
    type="$(echo "$line" | cut -d'|' -f3)"
    case "$type" in
      -bool|-int|-float|-string|-array) ;;
      # -line: a literal line in a config file, which the pam pseudo-domain uses.
      -line) ;;
      *) echo "unknown type '$type' in: $line"; return 1 ;;
    esac
    when="$(echo "$line" | cut -d'|' -f5)"
    case "$when" in
      now|relaunch|logout|reboot) ;;
      *) echo "unknown 'when' value '$when' in: $line"; return 1 ;;
    esac
  done < <(grep -E '^[[:space:]]+"[^"]*(\|[^"]*){5}"$' "$REPO/script/macos" \
             | sed 's/^[[:space:]]*"//; s/"$//')
  [ "$count" -ge 20 ] || { echo "only found $count settings, the table did not parse"; return 1; }
}

@test "workflows ask for no more than they need" {
  command -v yq >/dev/null || skip_unless_ci "yq is not installed"
  # The repository default is a write token, so a workflow that says nothing gets
  # one. Neither of these writes to the repo.
  local wf
  for wf in "$REPO"/.github/workflows/*.yml; do
    run yq -e '.permissions.contents == "read"' "$wf"
    [ "$status" -eq 0 ] || { echo "$(basename "$wf") does not restrict its token"; return 1; }
    run yq -e '.permissions | keys | length == 1' "$wf"
    [ "$status" -eq 0 ] || { echo "$(basename "$wf") grants more than contents"; return 1; }
  done
}

@test "every action a workflow uses is named by its commit" {
  # A tag is a name its owner can move, and a workflow that names one runs
  # whatever the tag points at that day, with this repository's token. A hash
  # names one commit for good. The release beside it is what Dependabot reads.
  local used theirs bad
  used="$(grep -rnE '^[[:space:]]*(- )?uses:' "$REPO/.github" --include='*.yml')"
  theirs="$(printf '%s\n' "$used" | grep -vE 'uses: \./' || true)"
  [ -n "$theirs" ] || { echo "found no action to check, which is a broken test"; return 1; }
  bad="$(printf '%s\n' "$theirs" \
    | grep -vE 'uses: [A-Za-z0-9._/-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$' || true)"
  [ -z "$bad" ] || { printf 'named by something that can be moved:\n%s\n' "$bad"; return 1; }
}

@test "github workflows are valid yaml and run the whole suite" {
  command -v yq >/dev/null || skip_unless_ci "yq is not installed"
  local wf="$REPO/.github/workflows/test.yml"
  run yq -e '.jobs | keys' "$wf"
  [ "$status" -eq 0 ]
  # every tier is actually wired up in CI
  local tier
  for tier in static unit integration; do
    grep -q "bats.*test/$tier" "$wf" || { echo "CI never runs test/$tier"; return 1; }
  done
}

@test "the macOS jobs run every test, and only the Linux job leaves any out" {
  command -v yq >/dev/null || skip_unless_ci "yq is not installed"
  # A tag takes a test away from Linux and from nowhere else. If a macOS job
  # filtered on it too, the tagged tests would run nowhere and every job would
  # still be green.
  local wf="$REPO/.github/workflows/test.yml" macos linux tier
  macos="$(yq -r '.jobs[] | select(.["runs-on"] | test("macos")) | .steps[] | .run // ""' "$wf")"
  linux="$(yq -r '.jobs[] | select(.["runs-on"] | test("ubuntu")) | .steps[] | .run // ""' "$wf")"
  for tier in static unit integration; do
    printf '%s\n' "$macos" | grep -q "bats .*test/$tier" \
      || { echo "no macOS job runs test/$tier"; return 1; }
  done
  refute_contains "$macos" "filter-tags" "what the macOS jobs run"
  assert_contains "$linux" "--filter-tags '!macos'" "what the Linux job runs"
}

@test "every mutation row is checked on a pull request: on Linux, or on a Mac where it needs one" {
  command -v yq >/dev/null || skip_unless_ci "yq is not installed"
  # Linux reports a row whose tests all need a Mac as not checked. If no macOS
  # job were asked for those rows they would be checked nowhere, and every job
  # would still be green.
  local wf="$REPO/.github/workflows/test.yml" macos linux
  macos="$(yq -r '.jobs[] | select(.["runs-on"] | test("macos")) | .steps[] | .run // ""' "$wf")"
  linux="$(yq -r '.jobs[] | select(.["runs-on"] | test("ubuntu")) | .steps[] | .run // ""' "$wf")"
  printf '%s\n' "$linux" | grep -qx 'script/mutate' \
    || { echo "no Linux job runs every row it can"; return 1; }
  printf '%s\n' "$macos" | grep -q "^script/mutate .*'--needs-a-mac'" \
    || { echo "no macOS job runs the rows that need a Mac"; return 1; }
  # The weekly run is the one that still watches every row fail on macOS.
  printf '%s\n' "$macos" | grep -q "^script/mutate .*github.event_name != 'schedule' &&" \
    || { echo "no run checks every row on a Mac"; return 1; }
}

@test "runners get their tools from the Brewfile, through one shared step" {
  command -v yq >/dev/null || skip_unless_ci "yq is not installed"
  # A list typed into a workflow is a second copy of the Brewfile, and the one
  # that goes stale: a job passes because it was never given what a test needs.
  local wf jobs uses
  for wf in "$REPO"/.github/workflows/*.yml; do
    # The Linux job cannot run the macOS step, and installs by hand what its
    # distribution lacks.
    run yq -r '.jobs[] | select(.["runs-on"] | test("macos")) | .steps[] | .run // ""' "$wf"
    refute_contains "$output" "brew install" "a macOS job in $(basename "$wf")"
  done
  wf="$REPO/.github/workflows/test.yml"
  jobs="$(yq -r '.jobs[] | select(.["runs-on"] | test("macos")) | .name' "$wf" | grep -c .)"
  uses="$(yq -r '.jobs[] | select(.["runs-on"] | test("macos")) | .steps[] | .uses // ""' "$wf" \
    | grep -c '^\./\.github/actions/tools$')"
  [ "$jobs" -ge 3 ] || { echo "only found $jobs macOS jobs, the search did not work"; return 1; }
  assert_equal "$uses" "$jobs" "macOS jobs in test.yml that use the shared step"
  grep -q 'brew bundle install --file Brewfile' "$REPO/.github/actions/tools/action.yml" \
    || { echo "the shared step no longer installs from the Brewfile"; return 1; }
}

@test "installing from the Brewfile shows Homebrew's own output" {
  # Regression: `brew bundle` names every entry it is about to install, then
  # installs them all with one `brew install` and prints nothing of it until
  # the last is in. On a new machine, with the apps to download, that was many
  # minutes of a still terminal after a list ending at the fonts. It was taken
  # for a hang and cancelled. --verbose is what passes the output through.
  #
  # Read from the scripts: running the install needs Homebrew, and bootstrap
  # finds the real one ahead of any stand-in. test/unit/update.bats checks what
  # script/update asks of brew.
  local script installs
  for script in bootstrap update; do
    installs="$(grep -E '^[^#]*brew bundle' "$REPO/script/$script" \
      | grep -oE 'brew bundle[^|&;]*' | grep -v '^brew bundle check' || true)"
    [ -n "$installs" ] || { echo "found no brew bundle install in script/$script"; return 1; }
    if printf '%s\n' "$installs" | grep -qv -e '--verbose'; then
      echo "script/$script installs from the Brewfile without --verbose:"
      printf '%s\n' "$installs" | grep -v -e '--verbose'
      return 1
    fi
  done
}

@test "no stray runtime state is lurking under config/" {
  # The directories here are linked into ~/.config, so the tools they configure
  # write their state here. Anything new must be a deliberate decision: track
  # it, ignore it, or name it in .git/info/exclude, which is never published.
  # Left alone, an allowlisted directory can silently accumulate state that a
  # broad `git add` would then publish.
  local stray
  stray="$(cd "$REPO" && git ls-files --others --exclude-standard -- config/)"
  [ -z "$stray" ] || { echo "untracked and unignored under config/:"; echo "$stray"; return 1; }
}

@test "a config entry nobody has added shows as untracked" {
  # Regression: a blanket config/* rule ignored it instead. script/setup links
  # only what git tracks, so a new tool's config that nobody had `git add`ed was
  # never linked, and nothing said so.
  local path
  for path in config/some-new-tool config/some-new-tool/settings.toml config/some-new-file.toml; do
    run git -C "$REPO" check-ignore -q --no-index "$path"
    [ "$status" -eq 1 ] || { echo "$path is ignored (check-ignore exit $status)"; return 1; }
  done
}

@test "what tools write inside the clone cannot be added by accident" {
  # --no-index asks about the rules alone, whatever the index holds.
  local path
  for path in \
    ssh/id_ed25519 ssh/id_ed25519.pub ssh/known_hosts ssh/config-local ssh/config \
    config/gh/hosts.yml config/homebrew/trust.json config/homebrew/trust.json.lock \
    config/karabiner/automatic_backups/karabiner_20260101.json \
    config/tmux/plugins/tpm/tpm config/zsh/.zcompdump config/zsh/.zcmpdump-host \
    config/zsh/lib/git.zsh.zwc config/zsh/.zshrc.zwc.old
  do
    git -C "$REPO" check-ignore -q --no-index "$path" \
      || { echo "$path is not ignored"; return 1; }
  done
  # ...and the rules that do that do not reach what is ours.
  for path in $(git -C "$REPO" ls-files -- ssh config); do
    run git -C "$REPO" check-ignore -q --no-index "$path"
    [ "$status" -eq 1 ] || { echo "$path is tracked and ignored"; return 1; }
  done
}

@test "no secrets in the history" {
  command -v gitleaks >/dev/null || skip_unless_ci "gitleaks is not installed"
  # Ubuntu's package is from before the subcommand this uses.
  gitleaks git --help >/dev/null 2>&1 || skip_unless_ci "this gitleaks has no git subcommand"
  # A custom format.pretty stops gitleaks finding commit boundaries: it reports
  # "0 commits scanned" and then "no leaks found", which reads exactly like a
  # pass. This repo no longer sets one, but the caller's own config might, so
  # neutralise it rather than trusting the environment -- and fail below if
  # nothing was actually scanned.
  run env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=format.pretty GIT_CONFIG_VALUE_0=medium \
    gitleaks git --no-banner --redact --exit-code 1 "$REPO"
  echo "$output"
  [ "$status" -eq 0 ] || { echo "gitleaks found something in the history"; return 1; }
  # a scan that scanned nothing is not a pass
  echo "$output" | grep -qE "[1-9][0-9]* commits scanned" \
    || { echo "gitleaks scanned no commits, so this proved nothing"; return 1; }
}

@test "BSD-only invocations name the BSD binary" {
  # This repo is macOS-only, but a shell with GNU coreutils earlier on PATH --
  # which a managed setup may well arrange -- turns `stat -f` into a filesystem
  # query, makes `sed -i ''` read its expression as a filename, and refuses
  # `df -g`. They fail quietly enough to be mistaken for something else, so the
  # flags that only BSD accepts must name the BSD binary explicitly.
  local offenders
  offenders="$(grep -rnE "(^|[^/n])\bsed -i ''|(^|[^/])\bstat -f |(^|[^/])\bdf -g " \
    "$REPO/test" "$REPO/script" "$REPO/config" 2>/dev/null \
    | grep -v "usr/bin/" | grep -v "lint.bats" || true)"
  [ -z "$offenders" ] || { echo "unpinned BSD invocations:"; echo "$offenders"; return 1; }
}

@test "no test asserts with a bare negated command" {
  # Regression: `! grep -q attach-session "$LOG"` passed while the log held
  # exactly that. Bash exempts a !-negated command from errexit, so a failed one
  # is ignored unless it happens to be the test's last line -- and then it breaks
  # the moment a line is added below it. refute_contains fails from anywhere.
  local offenders
  offenders="$(grep -rn '^[[:space:]]*! ' "$REPO"/test/*/*.bats 2>/dev/null \
    | grep -v 'lint.bats' || true)"
  [ -z "$offenders" ] \
    || { echo "negated assertions are inert unless last; use refute_contains:";
         echo "$offenders"; return 1; }
}

@test "every git config key is one git or the pager actually reads" {
  # git silently ignores a key it does not recognise, so a typo or a since-renamed
  # variable is indistinguishable from a working setting. Regression: format.pretty
  # was set here for years, making a non-standard format the default for every
  # `git log` -- which is how gitleaks came to scan zero commits and report no
  # leaks found.
  #
  # Checked against `git help --config`, i.e. git's own list for the installed
  # version, so a variable renamed upstream shows up on the next brew upgrade.
  local known="$BATS_TEST_TMPDIR/known"
  git help --config > "$known" 2>/dev/null && [ -s "$known" ] \
    || skip "this git cannot list its config variables"

  local offenders
  offenders="$(awk '
    # Pass 1: git s own list. Entries with a <placeholder> become patterns.
    NR == FNR {
      key = tolower($1)
      if (key ~ /^hook\./) reads_hooks = 1
      if (key ~ /[<*]/) {
        gsub(/\./, "\\.", key); gsub(/<[^>]*>/, "[^.]+", key); gsub(/\*/, "[^.]+", key)
        pat[++np] = "^" key "$"
      } else known[key] = 1
      next
    }

    # Read elsewhere than git, verified against the reader own documentation:
    # color.diff-highlight.* is read by diff-so-fancy.
    function allowed(k) {
      return k ~ /^color\.diff-highlight\./
    }

    # Pass 2: our config.
    {
      line = $0
      sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line)
      if (line == "" || line ~ /^[#;]/) next

      if (line ~ /^\[[A-Za-z0-9.-]+([ \t]+"[^"]*")?\][ \t]*$/) {
        sec = line; sub(/^\[/, "", sec); sub(/\][ \t]*$/, "", sec)
        if (match(sec, /"[^"]*"/)) {
          subsec = substr(sec, RSTART + 1, RLENGTH - 2)
          base = substr(sec, 1, RSTART - 1); sub(/[ \t]+$/, "", base)
          sec = base "." subsec
        }
        section = tolower(sec)
        next
      }

      if (match(line, /^[A-Za-z][A-Za-z0-9-]*[ \t]*=/)) {
        k = substr(line, 1, RLENGTH); sub(/[ \t]*=$/, "", k)
        full = section "." tolower(k)
        if (full in known || allowed(full)) next
        # A git from before 2.54 lists no hook.* key, and the commit hook
        # tests below say NOT CHECKED there; they do not pass.
        if (full ~ /^hook\./ && !reads_hooks) next
        for (i = 1; i <= np; i++) if (full ~ pat[i]) next
        print "  line " FNR ": " full
      }
    }
  ' "$known" "$REPO/config/git/config")"

  [ -z "$offenders" ] || {
    echo "git does not recognise these keys, so they do nothing:"
    echo "$offenders"; return 1; }
}

@test "the sudo PAM change targets Apple's include, not /etc/pam.d/sudo" {
  # Two reasons this matters more than most one-line defaults. A malformed
  # /etc/pam.d/sudo takes sudo with it, and an OS update overwrites that file
  # anyway -- sudo_local exists precisely to be included from it and survive.
  # The unit tests override the path so they can run without touching the
  # machine, which leaves the default itself asserted only here.
  grep -qE 'PAM_SUDO_LOCAL:-/etc/pam\.d/sudo_local"?\}' "$REPO/script/macos" \
    || { echo "script/macos does not default to /etc/pam.d/sudo_local:";
         grep -n "PAM_SUDO_LOCAL" "$REPO/script/macos"; return 1; }
  # The PAM module must not be loaded out of Homebrew's prefix. /opt/homebrew is
  # group-writable, and a module in sudo's stack runs as root, so a writable one
  # is a passwordless path to root -- worse than the sudoers entry this avoids.
  grep -qE 'PAM_REATTACH_DEST:-/usr/local/lib/pam/' "$REPO/script/macos" \
    || { echo "the PAM module copy is not defaulting to a root-owned path:";
         grep -n "PAM_REATTACH_DEST" "$REPO/script/macos"; return 1; }
  grep -nE 'PAM_REATTACH_DEST:-.*(opt/homebrew|brew --prefix|HOMEBREW_PREFIX)' "$REPO/script/macos" \
    && { echo "loads the PAM module from Homebrew's prefix"; return 1; }

  # And nothing anywhere may write the file Apple owns.
  local offenders
  offenders="$(grep -rnE "tee +/etc/pam\.d/sudo($|[^_])" "$REPO/script" "$REPO/config" 2>/dev/null || true)"
  [ -z "$offenders" ] || { echo "writes /etc/pam.d/sudo directly:"; echo "$offenders"; return 1; }
}

@test "every mutation row has its five fields" {
  # The manifest is tab separated and the sed expressions are full of
  # punctuation, so a tab inside one silently shifts every field after it: the
  # filter becomes nonsense and the row reports BROKEN rather than what it meant
  # to test. Cheaper to say so here than to read it out of a mutation run.
  local bad
  bad="$(awk -F'\t' '!/^#/ && NF > 0 && NF != 5 { print "  " NR ": " NF " fields" }' \
    "$REPO/test/mutations.tsv")"
  [ -z "$bad" ] || { echo "malformed rows in test/mutations.tsv:"; echo "$bad"; return 1; }
}
