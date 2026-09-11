#!/usr/bin/env bash
# Fetches the drift web worker and the matching WASM SQLite build into web/.
#
# Both versions are READ FROM pubspec.lock rather than hardcoded, because the
# two assets must match the *resolved* packages, not a version someone typed
# here months ago. drift_worker.js must match `drift`; sqlite3.wasm must match
# `sqlite3` — they come from two different repos and are versioned separately.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/web"

read_locked() {  # $1 = package name -> its resolved version
  python3 - "$ROOT/pubspec.lock" "$1" <<'PY'
import re, sys
txt = open(sys.argv[1]).read()
m = re.search(r'^  ' + re.escape(sys.argv[2]) + r':\n(?:.*\n)*?    version: "([^"]+)"', txt, re.M)
if not m:
    sys.exit(f'{sys.argv[2]} not found in pubspec.lock')
print(m.group(1))
PY
}

DRIFT_VERSION="$(read_locked drift)"
SQLITE3_VERSION="$(read_locked sqlite3)"
echo "drift $DRIFT_VERSION / sqlite3 $SQLITE3_VERSION (from pubspec.lock)"

curl -fsSL -o "$DEST/drift_worker.js" \
  "https://github.com/simolus3/drift/releases/download/drift-${DRIFT_VERSION}/drift_worker.js"
curl -fsSL -o "$DEST/sqlite3.wasm" \
  "https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-${SQLITE3_VERSION}/sqlite3.wasm"

echo "✅ drift web assets fetched into $DEST"
