#!/usr/bin/env bash
# Fetches a chromedriver matching the locally installed Chrome into .tools/.
# Not committed, not installed system-wide: .tools/ is git-ignored.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/.tools"
mkdir -p "$DEST"

CHROME_FULL="$(google-chrome --version | grep -oE '[0-9]+(\.[0-9]+){3}')"
CHROME_BUILD="${CHROME_FULL%.*}"   # e.g. 152.0.7977
echo "local Chrome: $CHROME_FULL (build $CHROME_BUILD)"

URL="$(curl -fsSL https://googlechromelabs.github.io/chrome-for-testing/known-good-versions-with-downloads.json \
  | python3 -c "
import json,sys
d=json.load(sys.stdin)
c=[v for v in d['versions'] if v['version'].startswith('$CHROME_BUILD.')]
if not c: sys.exit('no chromedriver published for build $CHROME_BUILD')
u=[x['url'] for x in c[-1]['downloads'].get('chromedriver',[]) if x['platform']=='linux64']
if not u: sys.exit('no linux64 chromedriver asset')
print(u[0])
")"

curl -fsSL -o "$DEST/chromedriver.zip" "$URL"
unzip -o -j "$DEST/chromedriver.zip" '*/chromedriver' -d "$DEST"
rm "$DEST/chromedriver.zip"
chmod +x "$DEST/chromedriver"
"$DEST/chromedriver" --version
