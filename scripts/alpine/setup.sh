#!/bin/sh
set -eu
cd "$(dirname "$0")"
if ! command -v npm >/dev/null 2>&1 ||
   ! node -e 'if (Number(process.versions.node.split(".")[0]) < 24 || typeof WebAssembly.Suspending !== "function") process.exit(1)'
then
  echo "Alpine smoke test requires Node.js 24+ with JSPI and npm." >&2
  exit 1
fi
npm ci --ignore-scripts --no-audit --no-fund
exec node smoke.mjs --setup
