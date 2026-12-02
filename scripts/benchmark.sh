#!/bin/bash
# Release benchmark: 8 GiB sparse file (display/click/scroll/memory) and a 1 GiB populated file (scan).
set -euo pipefail
cd "$(dirname "$0")/.."
W="${BENCH_DIR:-$(mktemp -d /tmp/hexomen-bench.XXXXXX)}"
python3 -c "f=open('$W/sparse-8g.bin','wb'); f.seek(0x100000010); f.write(b'\x5A'); f.truncate(8<<30)"
[ -f "$W/populated-1g.bin" ] || head -c 1073741824 /dev/urandom > "$W/populated-1g.bin"
BIN=build.noindex/dd/Build/Products/Release/Hexomen.app/Contents/MacOS/Hexomen
for i in 1 2 3; do
  "$BIN" -benchmarkFile "$W/sparse-8g.bin" $([ $i = 3 ] && echo "-benchmarkScan $W/populated-1g.bin") -benchmarkOut "$W/run$i.txt" >/dev/null 2>&1
  echo "== run $i"; cat "$W/run$i.txt"
done
