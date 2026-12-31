#!/usr/bin/env bash
# KO_REPO=/path/to/deployment/repo tools/live-windows.sh kobo
# Needs an open book, KOReader's SSH server and its HTTP inspector. Takes about
# ten minutes. Don't touch the reader meanwhile. Results go to standard output.
set -euo pipefail
cd "$(dirname "$0")"
bundle() {
    echo 'local Activity = (function()'
    cat ../batterylog/activity.lua
    echo 'end)()'
    echo 'return (function(...)'
    cat live-windows.lua
    echo "end)(Activity, '$1', ${2:-false})"
}
if [[ "${1:-}" == --bundle ]]; then bundle "$2" "${3:-false}"; exit; fi
source "${KO_REPO:?Set KO_REPO to the deployment repo}/tools/device.sh"
resolve_device "${1:-kobo}"
[[ "$TYPE" == kobo ]] || exit 1
bundle /tmp/bl-live.out | ssh_to "$ADDR" 'rm -f /tmp/bl-live.out; cat > /tmp/bl-live.lua'
reply="$(curl -sS -m 15 "http://$ADDR:8080/koreader/globals/dofile/'%2Ftmp%2Fbl-live.lua'")"
echo "$reply" >&2
[[ "$reply" == *started* ]] || exit 1
for _ in $(seq 90); do
    sleep 10
    if ssh_to "$ADDR" 'grep -q "^end" /tmp/bl-live.out'; then
        ssh_to "$ADDR" 'cat /tmp/bl-live.out; rm -f /tmp/bl-live.out /tmp/bl-live.lua'
        exit
    fi
done
echo 'No result after fifteen minutes' >&2
exit 1
