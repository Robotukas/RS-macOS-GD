#!/bin/zsh
# Stream GDHub dext / sysextd / kernelmanagerd / kernel logs. Add "--load" to include amfid and syspolicyd
# (load/signature failures). Usage: scripts/dext-log.sh [--load]
# The driver has two processes (docs/plans/omega-keys-driver-plan.md, K1b): `com.interlinked.gdhub.VirtualHID` (pad, keyboard, mouse, the Envision's
# tap) and `com.interlinked.gdhub.VirtualHID.keys` (the receiver-keys driver: its root, its user client and the two USB interface services). The
# default filter shows both: it matches the process name by prefix.
#   scripts/dext-log.sh --keys [--load]           stream only the keys process, every "GDHubKeys:" line, and any line from sysextd, kernelmanagerd,
#                                                 the kernel, ReportCrash, ... that mentions the keys process or the receiver-keys classes
#   scripts/dext-log.sh --keys-last [DURATION]    same filter from the log store, newest 10m by default (log show --info --debug)
PRED='process BEGINSWITH "com.interlinked.gdhub.VirtualHID" OR process == "sysextd" OR process == "kernelmanagerd" OR (sender == "kernel" AND (eventMessage CONTAINS "DK:" OR eventMessage CONTAINS[c] "gdhub")) OR subsystem == "com.interlinked.gdhub"'
KEYS_PRED='process == "com.interlinked.gdhub.VirtualHID.keys" OR eventMessage CONTAINS "GDHubKeys:" OR eventMessage CONTAINS "VirtualHID.keys" OR eventMessage CONTAINS "GDHubReceiverKeys" OR eventMessage CONTAINS "GDHubKeysRoot"'
MODE=stream; LAST=10m; KEYS=0; LOAD=0
while (( $# )); do
  case $1 in
    --load) LOAD=1 ;;
    --keys) KEYS=1 ;;
    --keys-last) KEYS=1; MODE=show; if [[ -n ${2:-} && $2 != --* ]]; then LAST=$2; shift; fi ;;
    *) echo "usage: scripts/dext-log.sh [--load] | --keys [--load] | --keys-last [DURATION] [--load]"; exit 64 ;;
  esac
  shift
done
(( KEYS )) && PRED=$KEYS_PRED
(( LOAD )) && PRED="$PRED OR process == \"amfid\" OR process == \"syspolicyd\""
if [[ $MODE == show ]]; then
  exec /usr/bin/log show --style compact --info --debug --last "$LAST" --predicate "$PRED"
fi
exec /usr/bin/log stream --style compact --level debug --predicate "$PRED"
