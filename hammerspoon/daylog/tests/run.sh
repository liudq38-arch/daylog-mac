#!/bin/bash
# Runs the daylog Lua tests inside Hammerspoon and prints the result.
# Uses quiet mode so the whole report comes back as one reply. If the hs CLI
# is wedged (hang / "already recursing"), restarts Hammerspoon once and retries.
# Exit 0 only when the last line is "ALL PASS (N)".
cmd='return dofile(os.getenv("HOME").."/.hammerspoon/daylog/tests/run.lua")'
run() { timeout 30 hs -q -t 20 -c "$cmd" 2>&1; }

out=$(run); rc=$?
if [ $rc -ne 0 ] || ! printf '%s\n' "$out" | tail -1 | grep -qE '^(ALL PASS|FAILED)'; then
  echo "[run.sh] hs CLI did not answer cleanly (rc=$rc); restarting Hammerspoon and retrying" >&2
  pkill -x hs 2>/dev/null
  osascript -e 'quit app "Hammerspoon"' >/dev/null 2>&1; sleep 2
  open -a Hammerspoon; sleep 7
  out=$(run); rc=$?
fi
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -q '^ALL PASS'
