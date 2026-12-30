#!/usr/bin/env bash
# Syntax-check every Lua file and run the tests. Needs LuaJIT and SQLite.
set -euo pipefail
cd "$(dirname "$0")/.."
for f in *.lua batterylog/*.lua tests/*.lua tools/*.lua; do luajit -bl "$f" >/dev/null; done
luajit tests/run.lua
