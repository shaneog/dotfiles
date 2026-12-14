bats_require_minimum_version 1.5.0

load '../helpers/common'

# without-touch-id moves sudo_local aside, runs a command, and has to put it
# back however the command ends. Each failure here leaves the machine quietly
# worse: Touch ID off for good, or a background loop refreshing the sudo ticket
# for as long as the shell lives.

setup() {
  PAM="$BATS_TEST_TMPDIR/sudo_local"
  printf 'auth       sufficient     pam_tid.so\n' > "$PAM"
  LOG="$BATS_TEST_TMPDIR/sudo.log"; : > "$LOG"
  STUBS="$BATS_TEST_TMPDIR/stubs"; mkdir -p "$STUBS"
  # sudo has to run what it is given, or the moves never happen and the restore
  # cannot be observed. -v is the keepalive: a ticket that is valid until
  # teardown, so a keepalive the function failed to stop still ends. Left
  # running, it holds bats' output open and the run never finishes.
  cat > "$STUBS/sudo" <<'EOF'
#!/bin/sh
printf 'sudo %s\n' "$*" >> "$LOG"
[ "$1" = -n ] && shift
[ "$1" = -v ] && exec test ! -e "$LOG.done"
exec "$@"
EOF
  chmod +x "$STUBS/sudo"
}

teardown() {
  : > "$LOG.done"
}

without_touch_id() {
  env -i HOME="$BATS_TEST_TMPDIR" PATH="$STUBS:/usr/bin:/bin" LOG="$LOG" \
      PAM_SUDO_LOCAL="$PAM" WITHOUT_TOUCH_ID_KEEPALIVE=0.2 \
      "$ZSH_BIN" -fc "fpath=($REPO/config/zsh/autoload \$fpath)
                      autoload -Uz without-touch-id
                      without-touch-id \"\$@\"" _ "$@"
}

@test "without-touch-id: sudo_local is gone while the command runs, and back after" {
  run without_touch_id sh -c '[ -e "$1" ] && echo during=present || echo during=absent' _ "$PAM"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  assert_contains "$output" "during=absent" "the command's view of sudo_local"
  grep -q pam_tid "$PAM" || { echo "not restored, or restored empty"; return 1; }
  [ ! -e "$PAM.without-touch-id" ] || { echo "the copy was left behind"; return 1; }
  # Without a prompt: Touch ID is off at this point, so a plain sudo would ask
  # for the password, at the end of a run nobody may be watching.
  grep -q "^sudo -n mv .*without-touch-id .*sudo_local$" "$LOG" \
    || { echo "the restore was not sudo -n:"; cat "$LOG"; return 1; }
}

@test "without-touch-id: the command's exit status comes back, and Touch ID with it" {
  run without_touch_id sh -c 'exit 3'
  [ "$status" -eq 3 ] || { echo "exit was $status, wanted 3"; return 1; }
  grep -q pam_tid "$PAM" || { echo "a failing command left Touch ID off"; return 1; }
}

@test "without-touch-id: an interrupt still puts Touch ID back" {
  # The command signals the shell running the function, as a Ctrl-C would.
  run without_touch_id sh -c 'kill -INT $PPID; sleep 1'
  [ "$status" -eq 130 ] || { echo "exit was $status, wanted 130"; return 1; }
  grep -q pam_tid "$PAM" || { echo "an interrupt left Touch ID off"; return 1; }
}

@test "without-touch-id: the keepalive runs during the command and stops after" {
  # A keepalive that outlives the function keeps the sudo ticket fresh for as
  # long as the shell does. Regression: the trap that stops it read the
  # function's locals after they had gone, so it killed nothing.
  run without_touch_id sleep 1
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local during after
  during="$(grep -c -- '-n -v' "$LOG")"
  sleep 1
  after="$(grep -c -- '-n -v' "$LOG")"
  [ "$during" -ge 1 ] || { echo "the keepalive never ran"; return 1; }
  [ "$after" -eq "$during" ] \
    || { echo "the keepalive kept going after the function: $during then $after"; return 1; }
}

@test "without-touch-id: with no Touch ID line it runs the command and nothing else" {
  printf '# nothing enabled\n' > "$PAM"
  run without_touch_id echo ran
  assert_equal "$output" "ran" "the output"
  [ ! -s "$LOG" ] || { echo "sudo was called with nothing to turn off:"; cat "$LOG"; return 1; }
}

@test "without-touch-id: a copy left by a killed run is not overwritten" {
  # Which of the two files is current is then a guess.
  printf 'auth sufficient pam_tid.so # older\n' > "$PAM.without-touch-id"
  run without_touch_id echo ran
  [ "$status" -eq 1 ] || { echo "exit was $status, wanted 1: $output"; return 1; }
  refute_contains "$output" "ran" "the output"
  grep -q older "$PAM.without-touch-id" || { echo "the earlier copy was replaced"; return 1; }
}

@test "without-touch-id: a sudo_local recreated meanwhile is kept" {
  # script/macos run in the middle, say. Restoring over it would throw away the
  # newer file.
  run without_touch_id sh -c 'echo newer > "$1"' _ "$PAM"
  grep -q newer "$PAM" || { echo "the recreated file was overwritten"; return 1; }
  [ -e "$PAM.without-touch-id" ] || { echo "the old copy was not left for a person"; return 1; }
  assert_contains "$output" "was recreated while this ran" "the warning"
}
