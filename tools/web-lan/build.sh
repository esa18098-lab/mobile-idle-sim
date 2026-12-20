#!/usr/bin/env bash
# Builds the Wi-Fi play folder: the web export plus the Windows server.
# Usage: GODOT=/path/to/godot tools/web-lan/build.sh [out_dir]
# Needs the Godot 4.7.2 "web_nothreads_release" export template installed.
set -euo pipefail
cd "$(dirname "$0")/../.."
GODOT="${GODOT:-godot}"
OUT="${1:-build/Mobile Idle Sim (web)}"
rm -rf build/web "$OUT" && mkdir -p build/web "$OUT/game"
"$GODOT" --headless --path . --export-release "Web" build/web/index.html
# Full screen when added to the iPhone Home Screen.
python3 - <<'PY'
p = 'build/web/index.html'; s = open(p).read()
s = s.replace('<head>', '<head>\n<meta name="apple-mobile-web-app-capable" content="yes">\n<meta name="mobile-web-app-capable" content="yes">\n<meta name="apple-mobile-web-app-status-bar-style" content="black">\n<meta name="apple-mobile-web-app-title" content="Idle Sim">', 1)
open(p, 'w').write(s)
PY
# The engine ships gzipped (10 MB instead of 40); serve.ps1 sends it with Content-Encoding: gzip.
gzip -9 -c build/web/index.wasm > "$OUT/game/index.wasm.gz"
cp build/web/index.{html,js,pck,png,icon.png,apple-touch-icon.png,audio.worklet.js,audio.position.worklet.js} "$OUT/game/"
for f in serve.ps1 "Start game server.bat" README.txt; do sed 's/$/\r/' "tools/web-lan/$f" > "$OUT/$f"; done
echo "Built $OUT"
