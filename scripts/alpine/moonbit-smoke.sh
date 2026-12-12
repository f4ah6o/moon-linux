#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
if [ ! -d scripts/alpine/node_modules/unkernel ]; then
  echo "Run ./scripts/alpine/setup.sh first." >&2
  exit 1
fi
build_dir="_build/alpine-smoke"
moon build --target js --target-dir "$build_dir" cmd/alpine
alpine_js="$build_dir/js/debug/build/f4ah6o/moon-linux/cmd/alpine/alpine.js"
[ -f "$alpine_js" ] || alpine_js="$build_dir/js/debug/build/cmd/alpine/alpine.js"
exec node --import ./scripts/alpine/bridge.mjs "$alpine_js"
