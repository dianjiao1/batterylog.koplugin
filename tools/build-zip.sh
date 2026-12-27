#!/usr/bin/env bash
# Make the zip people install: tools/build-zip.sh [commit or tag, default HEAD]
# Writes dist/batterylog.koplugin.zip, from what is committed. .gitattributes
# lists what is left out.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
git archive --format=zip --prefix=batterylog.koplugin/ -o dist/batterylog.koplugin.zip "${1:-HEAD}"
echo "Made dist/batterylog.koplugin.zip"
