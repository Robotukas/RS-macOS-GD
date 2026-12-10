#!/bin/zsh
# Stream GDHub dext / sysextd / kernelmanagerd / kernel logs. Add "--load" to include amfid and syspolicyd
# (load/signature failures). Usage: scripts/dext-log.sh [--load]
# K1 keys probe (docs/plans/omega-keys-driver-plan.md, removed after K1):
#   scripts/dext-log.sh --probe [--load]          stream only the probe: its processes, every "GDHubKeysProbe:" line, and any line from
#                                                 sysextd, kernelmanagerd, the kernel, ReportCrash, ... that mentions KeysProbe
#   scripts/dext-log.sh --probe-last [DURATION]   same filter from the log store, newest 10m by default (log show --info --debug)
PRED='process == "com.interlinked.gdhub.VirtualHID" OR process BEGINSWITH "com.interlinked.gdhub.KeysProbe" OR process == "sysextd" OR process == "kernelmanagerd" OR (sender == "kernel" AND (eventMessage CONTAINS "DK:" OR eventMessage CONTAINS[c] "gdhub")) OR subsystem == "com.interlinked.gdhub"'
PROBE_PRED='process BEGINSWITH "com.interlinked.gdhub.KeysProbe" OR eventMessage CONTAINS "GDHubKeysProbe:" OR eventMessage CONTAINS[c] "KeysProbe"'
MODE=stream; LAST=10m; PROBE=0; LOAD=0
while (( $# )); do
  case $1 in
    --load) LOAD=1 ;;
    --probe) PROBE=1 ;;
    --probe-last) PROBE=1; MODE=show; if [[ -n ${2:-} && $2 != --* ]]; then LAST=$2; shift; fi ;;
    *) echo "usage: scripts/dext-log.sh [--load] | --probe [--load] | --probe-last [DURATION] [--load]"; exit 64 ;;
  esac
  shift
done
(( PROBE )) && PRED=$PROBE_PRED
(( LOAD )) && PRED="$PRED OR process == \"amfid\" OR process == \"syspolicyd\""
if [[ $MODE == show ]]; then
  exec /usr/bin/log show --style compact --info --debug --last "$LAST" --predicate "$PRED"
fi
exec /usr/bin/log stream --style compact --level debug --predicate "$PRED"
