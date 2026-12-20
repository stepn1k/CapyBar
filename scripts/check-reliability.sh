#!/bin/bash
# Checks on a real Mac that CapyBar keeps macOS's "Allow in the Menu Bar" switches right
# after the events that touch them. Reads CapyBar's own log lines (unified log, subsystem
# app.capybar.CapyBar); `quit` also quits and reopens CapyBar, nothing else is changed.
#
#   scripts/check-reliability.sh agent          restart MenuBarAgent, expect a recheck and no stall
#   scripts/check-reliability.sh quit           quit CapyBar, expect every switch back on, reopen it
#   scripts/check-reliability.sh relaunch <ID>  quit and reopen a hidden app (what an update does)
#   scripts/check-reliability.sh report [MIN]   what CapyBar did in the last MIN minutes (default 30):
#                                               run it after waking the Mac, a restart or a user switch
#
# Exit codes: 0 pass, 1 fail, 2 the log shows nothing either way (see the message).
# It reads only the [event=…] markers in CapyBar's log lines (LogEvent in
# Sources/CapyBarCore/Log.swift); the sentences around them may change.
#
# Needs CapyBar running from /Applications with at least one app hidden.
# `agent` makes the whole menu bar redraw once.
set -euo pipefail

SUBSYSTEM="app.capybar.CapyBar"
PREDICATE="subsystem == \"$SUBSYSTEM\" AND process == \"CapyBar\""

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
unknown() { echo "NO EVIDENCE: $*"; exit 2; }

capybar_running() { pgrep -xq CapyBar; }

# CapyBar's log lines since a given time ("YYYY-MM-DD HH:MM:SS").
log_since() {
  log show --style compact --info --start "$1" --predicate "$PREDICATE" 2>/dev/null | grep -v '^Timestamp' || true
}

now() { date '+%Y-%m-%d %H:%M:%S'; }

# Waits up to $2 seconds for a line matching $3 in the log since $1.
wait_for_line() {
  local since="$1" timeout="$2" pattern="$3" waited=0
  while (( waited < timeout )); do
    if log_since "$since" | grep -Eq "$pattern"; then return 0; fi
    sleep 1
    waited=$((waited + 1))
  done
  return 1
}

check_agent() {
  capybar_running || fail "CapyBar is not running"
  local before since
  before="$(pgrep -x MenuBarAgent || true)"
  [[ -n "$before" ]] || fail "MenuBarAgent is not running"
  since="$(now)"
  echo "Restarting MenuBarAgent (pid $before); launchd starts it again…"
  killall MenuBarAgent
  local waited=0
  until pgrep -xq MenuBarAgent; do
    sleep 1
    waited=$((waited + 1))
    (( waited < 20 )) || fail "MenuBarAgent did not come back"
  done
  echo "MenuBarAgent is back (pid $(pgrep -x MenuBarAgent))"
  if ! wait_for_line "$since" 5 "\[event=agent\.restarted\]"; then
    fail "CapyBar did not notice the restart"
  fi
  pass "CapyBar noticed the restart"
  if log_since "$since" | grep -Eq "\[event=reconcile\.skipped trigger=agentRestarted\]"; then
    echo "Nothing is hidden, so there was nothing to check. Hide an app and try again."
    exit 0
  fi
  # Rechecks at 1 s and 3 s, then the stall check 1.5 s after the last one.
  if ! wait_for_line "$since" 10 "\[event=reconcile\.done trigger=agentRestarted\]"; then
    fail "no recheck within 10 s. Log:"$'\n'"$(log_since "$since")"
  fi
  sleep 6
  if log_since "$since" | grep -Eq "\[event=menubar\.stalled\]"; then
    fail "switched-off icons stayed in the menu bar: the panel offers Restart Menu Bar"
  fi
  if log_since "$since" | grep -Eq "\[event=switches\.failed "; then
    fail "reading or writing the list failed:"$'\n'"$(log_since "$since" | grep -E "\[event=switches\.failed ")"
  fi
  pass "the list was checked again and the hidden icons stayed hidden"
}

check_quit() {
  capybar_running || fail "CapyBar is not running"
  local since
  since="$(now)"
  echo "Quitting CapyBar…"
  osascript -e 'tell application id "app.capybar.CapyBar" to quit' >/dev/null 2>&1 || true
  local waited=0
  while capybar_running; do
    sleep 1
    waited=$((waited + 1))
    if log_since "$since" | grep -Eq "\[event=menubar\.not-shown "; then
      fail "icons didn't come back after the restore: CapyBar's alert offers Restart Menu Bar"
    fi
    (( waited < 10 )) || fail "CapyBar did not quit"
  done
  if log_since "$since" | grep -Eq "\[event=switches\.restored n=[0-9]+ complete=true\]"; then
    pass "every switch CapyBar turned off is back on"
  elif log_since "$since" | grep -Eq "\[event=switches\.restored n=[0-9]+ complete=false\]"; then
    fail "some switches stayed off (no access to the list?). Log:"$'\n'"$(log_since "$since")"
  else
    unknown "no restore was logged. Log:"$'\n'"$(log_since "$since")"
  fi
  # Records of entries MenuBarAgent no longer lists stay on purpose, as "gone", and
  # entries switched back on whose icons weren't seen yet, as "released".
  local record
  record="$(defaults read "$SUBSYSTEM" switchedOffEntries 2>/dev/null || true)"
  if grep -Eq '= *"?(off|turningOff|turningOn)"?;' <<<"$record"; then
    fail "CapyBar's record still lists switches:"$'\n'"$record"
  fi
  pass "CapyBar's record lists no switch still off"
  since="$(now)"
  echo "Opening CapyBar again…"
  open -b "$SUBSYSTEM"
  if ! wait_for_line "$since" 10 "\[event=reconcile\.done trigger=launch\]"; then
    fail "CapyBar did not check the list at launch"
  fi
  pass "the launch check ran; hidden icons are switched off again"
}

check_relaunch() {
  local id="${1:-}"
  [[ -n "$id" ]] || fail "pass the bundle ID of a hidden, running app, like com.getdropbox.dropbox"
  capybar_running || fail "CapyBar is not running"
  local hidden
  hidden="$(defaults read "$SUBSYSTEM" hiddenBundleIDs 2>/dev/null || true)"
  grep -q "\"\\?$id\"\\?" <<<"$hidden" || fail "$id is not hidden in CapyBar"
  local path
  path="$(mdfind "kMDItemCFBundleIdentifier == '$id'" | head -1)"
  [[ -n "$path" ]] || fail "can't find the app for $id"
  local since
  since="$(now)"
  echo "Quitting $id…"
  osascript -e "tell application id \"$id\" to quit" >/dev/null 2>&1 || true
  sleep 3
  echo "Opening $path again…"
  open "$path"
  sleep 5
  local failures
  failures="$(log_since "$since" | grep -E "\[event=(switches\.failed|switches\.let-go|menubar\.stalled)[] ]" || true)"
  [[ -z "$failures" ]] || fail "CapyBar lost track of the switch after the relaunch:"$'\n'"$failures"
  echo "Now look at the menu bar: $id's icon should not be there."
  # The switch lives in the list and survives the relaunch, so there is usually nothing
  # to write and nothing to log; only the menu bar can tell.
  unknown "no failure, no let-go and no stall after the relaunch; only the menu bar can tell"
}

report() {
  local minutes="${1:-30}"
  local since
  since="$(date -v-"${minutes}"M '+%Y-%m-%d %H:%M:%S')"
  local lines
  lines="$(log_since "$since")"
  if [[ -z "$lines" ]]; then
    echo "No CapyBar log lines in the last $minutes minutes."
    capybar_running || echo "CapyBar is not running."
    exit 0
  fi
  echo "$lines" | grep -E "\[event=(agent|switches|reconcile|menubar)\." || true
  echo
  local checks failed stalled
  checks="$(grep -Ec "\[event=reconcile\.done " <<<"$lines" || true)"
  failed="$(grep -Ec "\[event=switches\.failed " <<<"$lines" || true)"
  stalled="$(grep -Ec "\[event=menubar\.stalled\]" <<<"$lines" || true)"
  echo "Checks: $checks, failed reads or writes: $failed, stalls: $stalled"
  (( failed == 0 )) || fail "reading or writing the list failed at least once; icons may have stayed visible"
  (( stalled == 0 )) || fail "the menu bar stopped updating at least once"
  pass "every event that touched the list was checked"
}

case "${1:-}" in
  agent) check_agent ;;
  quit) check_quit ;;
  relaunch) check_relaunch "${2:-}" ;;
  report) report "${2:-30}" ;;
  *) sed -n '2,18p' "$0"; exit 1 ;;
esac
