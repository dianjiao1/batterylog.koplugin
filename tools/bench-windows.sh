#!/usr/bin/env bash
# Stream the benchmark to a separate LuaJIT process. No files on the reader.
set -euo pipefail
cd "$(dirname "$0")"
: "${KO_REPO:?Set KO_REPO to the folder containing tools/device.sh and devices.conf}"
[[ ${ROUNDS:-16} =~ ^[0-9]+$ ]] || exit 1
source "$KO_REPO/tools/device.sh"
resolve_device "${1:-kobo}"
[[ "$TYPE" == kobo ]] || exit 1
ko_paths "$TYPE"
{
    echo 'package.preload.activity = function()'
    cat ../batterylog/activity.lua
    echo 'end'
    cat bench-windows.lua
} | ssh_to "$ADDR" "cd '$KO' && LD_LIBRARY_PATH=libs ./luajit - ${ROUNDS:-16}"
