#!/usr/bin/env bash
# KO_REPO=/path/to/deployment/repo tools/bench-input.sh kobo
set -euo pipefail
bundle() {
    cd "$(dirname "$0")/.."
    for module in bench-input live-input; do
        echo "local ${module//-/_}=(function()"
        cat "tools/$module.lua"
        echo 'end)()'
    done
    echo 'local candidate=function()'
    cat main.lua
    echo 'end'
}
if [[ "${1:-}" == --bundle-live ]]; then
    bundle
    echo 'return live_input(bench_input, candidate)'
else
    source "${KO_REPO:?Set KO_REPO to the deployment repo}/tools/device.sh"
    resolve_device "${1:-kobo}"
    [[ "$TYPE" == kobo ]] || exit 1
    ko_paths "$TYPE"
    { bundle; echo 'bench_input(candidate)'; } | ssh_to "$ADDR" "cd '$KO' && LD_LIBRARY_PATH=libs ./luajit -"
fi
