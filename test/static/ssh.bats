bats_require_minimum_version 1.5.0

load '../helpers/common'

setup() {
  SSH_HOME="$(mktemp -d)"
  guard_home "$SSH_HOME"
  mkdir -p "$SSH_HOME/.ssh"
  ABOVE=""; BELOW=""
}

teardown() {
  if [ -n "${SSH_HOME:-}" ] && guard_home "$SSH_HOME"; then
    rm -rf "$SSH_HOME"
  fi
  return 0
}

# ~/.ssh/config as script/setup leaves it: the machine's own file, reading ours
# through an Include at its top. $ABOVE is what this machine puts before that
# line, to override ours; $BELOW is what another tool adds after it.
machine_config() {
  printf '%s\nInclude %s\n%s\n' "$ABOVE" "$REPO/ssh/dotfiles.conf" "$BELOW" > "$SSH_HOME/.ssh/config"
}

# Effective config for a host, as ssh itself resolves it (no network involved).
# SSH_CONNECTION is cleared because the config now branches on it, and these
# tests would otherwise report different answers when run over ssh.
effective() {
  machine_config
  env -u SSH_CONNECTION HOME="$SSH_HOME" ssh -G -F "$SSH_HOME/.ssh/config" "$1" 2>/dev/null
}

# The same, as it resolves inside an inbound ssh session.
effective_in_ssh() {
  machine_config
  SSH_CONNECTION="1.2.3.4 22 5.6.7.8 22" HOME="$SSH_HOME" \
    ssh -G -F "$SSH_HOME/.ssh/config" "$1" 2>/dev/null
}

@test "config parses and resolves" {
  run effective example.com
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "^host example.com"
}

@test "the intended keepalive settings are the effective ones" {
  run effective example.com
  echo "$output" | grep -qx "serveraliveinterval 30"
  echo "$output" | grep -qx "serveralivecountmax 10"
  echo "$output" | grep -qx "tcpkeepalive no"
}

@test "no keyword is set twice within one block" {
  # Per block, not per file: IdentityAgent is deliberately set once for inbound
  # ssh sessions and once for everything else, and ssh keeps the first match.
  local dupes
  dupes="$(awk '
    /^[[:space:]]*(#|$)/            { next }
    /^[[:space:]]*Include[[:space:]]/ { next }
    /^[[:space:]]*(Host|Match)[[:space:]]/ { block = $0; next }
    { k = tolower($1); if (seen[block "\t" k]++) print (block == "" ? "top level" : block) " -> " k }
  ' "$REPO/ssh/dotfiles.conf")"
  [ -z "$dupes" ] || { echo "duplicated keywords: $dupes"; return 1; }
}

@test "a line above the Include overrides ours, not merely appends" {
  # accept-new is used because ssh normalises "no" to "false" in -G output.
  ABOVE="StrictHostKeyChecking accept-new"
  run effective example.com
  echo "$output" | grep -qx "stricthostkeychecking accept-new"
}

@test "the shipped default applies with nothing above the Include" {
  run effective example.com
  echo "$output" | grep -qx "stricthostkeychecking ask"
}

@test "a line above the Include overrides a Host * setting too" {
  ABOVE="Compression no"
  run effective example.com
  echo "$output" | grep -qx "compression no"
}

@test "a host another tool adds below the Include keeps its own lines, and gets ours" {
  # What a managed setup writes: a block for its own host, naming its key.
  # IdentityFile adds to a list, so the block's key is still offered; ours win
  # for any keyword both set.
  BELOW="$(printf 'Host managed.example\n  User someone\n  IdentityFile ~/.ssh/managed.pub')"
  run effective managed.example
  echo "$output" | grep -qx "user someone" \
    || { echo "the block's own User was lost: $(echo "$output" | grep '^user ')"; return 1; }
  echo "$output" | grep -qx "identityfile ~/.ssh/managed.pub" \
    || { echo "the block's key is not offered: $(echo "$output" | grep '^identityfile ')"; return 1; }
  echo "$output" | grep -qi "^identityagent .*1password.*agent.sock" \
    || { echo "the block's host lost 1Password's agent: $(echo "$output" | grep -i identityagent)"; return 1; }
}

@test "authentication goes through 1Password's agent, not keys on disk" {
  run effective example.com
  echo "$output" | grep -qi "^identityagent .*1password.*agent.sock" \
    || { echo "no 1Password agent configured: $(echo "$output" | grep -i identityagent)"; return 1; }
  # Setting IdentitiesOnly would restrict auth to IdentityFile entries, of which
  # there are none, so it must stay off for agent keys to be offered.
  echo "$output" | grep -qx "identitiesonly no"
}

@test "the shared-connection socket is kept where only its owner can put one" {
  # ssh talks to whatever is listening at ControlPath, so the path has to be in
  # a directory nobody else can create a socket in. /tmp is not one.
  run effective example.com
  local path; path="$(echo "$output" | sed -n 's/^controlpath //p')"
  [ -n "$path" ] || { echo "no ControlPath in effect"; return 1; }
  case "$path" in
    */.ssh/cm-*) ;;
    *) echo "the socket would be created at $path"; return 1 ;;
  esac
}

@test "an inbound ssh session defers to the forwarded agent" {
  # IdentityAgent overrides SSH_AUTH_SOCK, so a Host * path would send onward
  # hops to 1Password's socket and block on an approval nobody can give. The
  # literal string means "read the environment", which is what lib/1password.zsh
  # deliberately leaves alone in the same situation.
  run effective_in_ssh example.com
  echo "$output" | grep -qx "identityagent SSH_AUTH_SOCK" \
    || { echo "an inbound session would not use the forwarded agent: $(echo "$output" | grep -i identityagent)"; return 1; }
}

@test "a local session still uses 1Password's agent directly" {
  run effective example.com
  echo "$output" | grep -qi "^identityagent .*1password.*agent.sock" \
    || { echo "local sessions lost the 1Password agent: $(echo "$output" | grep -i identityagent)"; return 1; }
}

@test "a line above the Include can still redirect the agent" {
  ABOVE='IdentityAgent /tmp/some-other-agent.sock'
  run effective example.com
  echo "$output" | grep -qx "identityagent /tmp/some-other-agent.sock"
}
