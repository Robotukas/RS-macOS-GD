#!/bin/zsh
# Manage the GDHub strip helper's LaunchAgent (docs/plans/omega-plan.md, O7h). The helper draws the on-screen strip of a held TrackPad Shifter, from the engine's
# zones-only feed, whether the GDHub window is open or the app is quit. It is a client of the engine (no Mach service of its own), never takes the controller, and
# has no window but the strip's non-activating panel. launchd runs `GDHub.app/Contents/Helpers/GDHub Strip --strip`: a signed copy of the app's executable that the
# build makes, NOT the app's own file, because LaunchServices identifies a running app by its executable file, so a helper running Contents/MacOS/GDHub would take the
# double-click on GDHub.app (measured with a probe on 2026-12-09).
#
# Usage: scripts/strip-agent.sh install|uninstall|restart|status|log|bootout_wait|bootstrap_retry
#   install     copy the plist from /Applications/GDHub.app, bootout (waiting), bootstrap, status
#   uninstall   bootout (waiting) and remove the plist
#   restart     kickstart -k
#   status      launchd state; exit 0 only if running
#   log         live stream of the helper's log lines (category strip)
# `scripts/engine-agent.sh install|uninstall` run these for the strip too; scripts/build-xcode.sh boots the helper out BEFORE it replaces the app bundle
# (KeepAlive would start it again from a half-copied bundle).
# ROLLBACK: an older build has no Contents/Helpers/GDHub Strip (and no `--strip`): its agent would fail to start again every 5 s (and the full app window would open
# from an older helper path): run `scripts/strip-agent.sh uninstall` (boots it out and removes its plist) BEFORE installing an older build.
L=com.rsugd.gdhub.strip
DST=~/Library/LaunchAgents/$L.plist
SRC=/Applications/GDHub.app/Contents/Resources/$L.plist
U=$(id -u)
T=gui/$U/$L

# Boots the job out and returns only once launchd no longer knows it (bootout itself returns early). The helper has nothing to give back: 3 s, then kill -9.
bootout_wait() {
  launchctl bootout $T 2>/dev/null
  local i
  for i in {1..30}; do
    launchctl print $T >/dev/null 2>&1 || return 0
    sleep 0.1
  done
  print -u2 "warning: strip helper still loaded 3 s after bootout: killing it"
  pkill -9 -f '/Applications/GDHub.app/Contents/Helpers/GDHub Strip --strip'
  for i in {1..10}; do
    launchctl print $T >/dev/null 2>&1 || return 0
    sleep 0.1
  done
  return 1
}

# bootstrap; rc 5 or 37 retries (a bootout may still be finishing); rc 5 with the job loaded counts as loaded.
bootstrap_retry() {
  local n rc err
  for n in 0 1 2 3; do
    err=$(launchctl bootstrap gui/$U $DST 2>&1); rc=$?
    (( rc == 0 )) && return 0
    if (( rc == 5 )) && launchctl print $T >/dev/null 2>&1; then return 0; fi
    (( rc == 5 || rc == 37 )) || { print -u2 "bootstrap failed (rc $rc): $err"; return $rc }
    sleep 0.2
  done
  print -u2 "bootstrap failed after retries (rc $rc): $err"
  return $rc
}

# status [-q]: see the header. -q prints nothing.
status() {
  local quiet=0; [[ ${1:-} == -q ]] && quiet=1
  local out; out=$(launchctl print $T 2>/dev/null) || { (( quiet )) || print "strip helper: not loaded"; return 1 }
  local state pid last runs
  state=$(print -r -- $out | awk -F' = ' '/^\tstate = /{print $2; exit}')
  pid=$(print -r -- $out | awk -F' = ' '/^\tpid = /{print $2; exit}')
  last=$(print -r -- $out | awk -F' = ' '/^\tlast exit code = /{print $2; exit}')
  runs=$(print -r -- $out | awk -F' = ' '/^\truns = /{print $2; exit}')
  if (( ! quiet )); then
    print "strip helper: state = $state"; print "pid = ${pid:--}"; print "last exit code = ${last:--}"; print "runs = ${runs:--}"
  fi
  [[ $state == running ]]
}

case ${1:-} in
  install)
    plutil -lint "$SRC" >/dev/null || { print -u2 "missing or invalid $SRC (install the app first)"; exit 1 }
    mkdir -p ~/Library/LaunchAgents && cp "$SRC" "$DST" || exit 1
    bootout_wait || { print -u2 "could not unload the running strip helper"; exit 1 }
    bootstrap_retry || exit 1
    sleep 0.5
    status; exit $? ;;
  uninstall)
    bootout_wait; rc=$?
    rm -f "$DST"
    print "strip helper uninstalled"
    exit $rc ;;
  restart)
    launchctl kickstart -k $T || exit 1
    sleep 0.5
    status; exit $? ;;
  status) status ;;
  log)
    exec /usr/bin/log stream --style compact --level info --predicate 'process == "GDHub Strip" AND subsystem == "com.interlinked.gdhub" AND category == "strip"' ;;
  bootout_wait) bootout_wait ;;
  bootstrap_retry) bootstrap_retry ;;
  *) sed -n '2,16p' "$0"; exit 2 ;;
esac
