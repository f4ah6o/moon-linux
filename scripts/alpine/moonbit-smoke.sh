#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
if [ ! -d scripts/alpine/node_modules/unkernel ]; then
  echo "Run ./scripts/alpine/setup.sh first." >&2
  exit 1
fi
build_dir="_build/alpine-smoke"
moon build --target js --target-dir "$build_dir" cmd/alpine
exec node --import ./scripts/alpine/bridge.mjs "$build_dir/js/debug/build/cmd/alpine/alpine.js"
