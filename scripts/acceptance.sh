#!/bin/bash
# Event-level acceptance tests: drives the real app with synthesized key/mouse events, menus and sheets,
# then checks the dumped editor state and the bytes on disk.
# Usage: scripts/acceptance.sh [path/to/Hexomen.app]
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build.noindex/dd/Build/Products/Debug/Hexomen.app}/Contents/MacOS/Hexomen"
WORK="$(mktemp -d /tmp/hexomen-accept.XXXXXX)"
python3 "$ROOT/scripts/make-fixtures.py" "$WORK" >/dev/null
PASS=0; FAIL=0
run() { # run <file> <script> ; leaves state in $WORK/state.txt
  rm -f "$WORK/state.txt"
  timeout 60 "$APP" -openFile "$1" -script "$2" -dumpState "$WORK/state.txt" -quitAfterCapture -uiTestHeadless >"$WORK/app.log" 2>&1
}
expect() { # expect <name> <grep-pattern> [file]
  local f="${3:-$WORK/state.txt}"
  if grep -qE -- "$2" "$f" 2>/dev/null; then PASS=$((PASS+1)); echo "  ok   $1"
  else FAIL=$((FAIL+1)); echo "  FAIL $1 (wanted /$2/)"; sed 's/^/       /' "$f" 2>/dev/null | head -12; fi
}
fresh() { rm -f "$WORK/t-$1"; cp "$WORK/$1" "$WORK/t-$1"; echo "$WORK/t-$1"; }

echo "Keyboard: nibble typing, undo, arrows"
F=$(fresh paste.bin); run "$F" "key:cmd+up;keys:ab;key:cmd+z"
expect "two digits commit one byte; ⌘Z undoes it" "^bytes=00 11 22 33"
F=$(fresh paste.bin); run "$F" "key:cmd+up;keys:ab"
expect "typed AB at offset 0" "^bytes=AB 11 22 33"
expect "caret advanced" "^caret=1"
F=$(fresh paste.bin); run "$F" "key:cmd+up;keys:a;key:escape"
expect "Esc abandons pending nibble" "^bytes=00 11 22 33"
F=$(fresh paste.bin); run "$F" "key:cmd+up;keys:a;key:right;keys:b"
expect "navigation cancels pending nibble" "^bytes=00 11 22 33"
F=$(fresh paste.bin); run "$F" "key:cmd+up;key:opt+right;keys:f"
expect "⌥→ moves by nibble; one digit edits low nibble" "^bytes=0F 11 22 33"
F=$(fresh sixteen.bin); run "$F" "key:cmd+up;key:shift+right;key:shift+right;key:shift+right"
expect "shift+arrows extend selection" "^selection=0\.\.<3"
F=$(fresh seventeen.bin); run "$F" "key:cmd+up;key:down;key:down"
expect "down arrow past last full row goes to EOF/last row" "^caret=(16|17)"
F=$(fresh sixteen.bin); run "$F" "key:cmd+down"
expect "⌘↓ goes to EOF (16-byte file has empty EOF row)" "^caret=16"

echo "Text pane"
F=$(fresh paste.bin); run "$F" "key:cmd+up;key:tab;keys:Hi"
expect "Tab switches to text pane, typing encodes chars" "^bytes=48 69 22 33"
expect "accessibility announces pane" "text pane"

echo "Mouse"
F=$(fresh sixteen.bin); run "$F" "click:5"
expect "click selects caret at byte 5" "^caret=5"
F=$(fresh sixteen.bin); run "$F" "click:2;shiftclick:6"
expect "shift-click extends" "^selection=2\.\.<7"
F=$(fresh calib-a.bin); run "$F" "drag:0F-10"
expect "drag across rows selects 0x0F..0x10 (2 bytes)" "^selection=15\.\.<17"
F=$(fresh calib-a.bin); run "$F" "drag:30-2E"
expect "backwards drag" "^selection=46\.\.<49"

echo "Clipboard (Paste Insert ⌘V / Paste Write ⌘B)"
F=$(fresh paste.bin); run "$F" "pasteInsert:AA BB;undo;click:1;wait:0.2;pasteInsert:AA BB"
expect "paste insert at caret 1" "^bytes=00 AA BB 11 22 33"
F=$(fresh paste.bin); run "$F" "click:1;pasteWrite:AA BB"
expect "paste write at caret 1" "^bytes=00 AA BB 33"
F=$(fresh sixteen.bin); run "$F" "click:1;shiftclick:2;key:cmd+c;click:8;key:cmd+v"
expect "⌘C then ⌘V inserts raw bytes" "^bytes=00 01 02 03 04 05 06 07 01 02 08"
F=$(fresh sixteen.bin); run "$F" "click:1;shiftclick:2;key:cmd+c;click:8;key:cmd+b"
expect "⌘B overwrites" "^bytes=00 01 02 03 04 05 06 07 01 02 0A"
F=$(fresh sixteen.bin); run "$F" "click:1;shiftclick:2;key:cmd+x"
expect "⌘X cuts" "^length=14"

echo "Dialogs"
F=$(fresh calib-a.bin); run "$F" "key:cmd+l;wait:0.3;field:offset=25F;button:formOK"
expect "⌘L Go To 0x25F" "^caret=607$"
F=$(fresh calib-a.bin); run "$F" "key:cmd+e;wait:0.3;field:start=25F;popup:mode=0;field:endOrLength=25F;button:formOK"
expect "⌘E Select Block start=end=25F selects one byte" "^selection=607\.\.<608"
F=$(fresh calib-a.bin); run "$F" "key:cmd+e;wait:0.3;field:start=10;popup:mode=1;field:endOrLength=20;button:formOK"
expect "Select Block start+length" "^selection=16\.\.<48"
F=$(fresh calib-a.bin); run "$F" "click:10;key:cmd+l;wait:0.3;field:offset=+0x10;button:formOK"
expect "Go To relative delta" "^caret=32$"
F=$(fresh calib-a.bin); run "$F" "key:cmd+l;wait:0.3;field:offset=-1;popup:origin=2;button:formOK"
expect "Go To from EOF" "^caret=1048575"
F=$(fresh sixteen.bin); run "$F" "click:2;shiftclick:6;key:cmd+shift+f;wait:0.3;field:pattern=DE AD;button:formOK"
expect "Fill selection DE AD truncates" "^bytes=00 01 DE AD DE AD DE 07"
F=$(fresh paste.bin); run "$F" "click:1;key:ctrl+cmd+i;wait:0.3;field:count=3;field:pattern=EE;button:formOK"
expect "Insert Bytes" "^bytes=00 EE EE EE 11 22 33"

echo "Insert Bytes with sizes, Select Block by size"
python3 -c "open('$WORK/k512.bin','wb').write(bytes((i*7)&255 for i in range(512*1024)))"
F=$(fresh k512.bin); run "$F" "click:10;key:ctrl+cmd+i;wait:0.3;field:count=512;popup:unit=1;popup:where=2;button:formOK;wait:0.5"
expect "insert 512 KB at the end of a 512 KB file → 1 MB" "^length=1048576$"
F=$(fresh k512.bin); run "$F" "click:10;key:ctrl+cmd+i;wait:0.3;popup:how=1;field:count=1;popup:unit=2;popup:where=2;button:formOK;wait:0.5"
expect "grow the file to a total size of 1 MB" "^length=1048576$"
F=$(fresh k512.bin); run "$F" "click:10;key:ctrl+cmd+i;wait:0.3;button:presetDouble;button:formOK;wait:0.5"
expect "preset: double the file size" "^length=1048576$"
F=$(fresh k512.bin); run "$F" "click:10;key:ctrl+cmd+i;wait:0.3;field:count=4;popup:unit=1;popup:where=1;field:pattern=FF;button:formOK;wait:0.5"
expect "insert 4 KB of FF at the start" "^bytes=FF FF FF FF"
expect "…and the file grew by 4 KB" "^length=528384$"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+e;wait:0.3;field:start=0;popup:mode=1;field:endOrLength=128;popup:valueUnit=1;button:formOK"
expect "Select Block: start 0, length 128 KB" "^selection=0\.\.<131072$"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+e;wait:0.3;field:start=0;popup:mode=1;field:endOrLength=128k;button:formOK"
expect "Select Block: length typed as 128k" "^selection=0\.\.<131072$"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+e;wait:0.3;button:presetFirst64K;button:formOK"
expect "Select Block preset: first 64 KB" "^selection=0\.\.<65536$"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+e;wait:0.3;field:start=64k;popup:mode=1;field:endOrLength=1;popup:valueUnit=2;button:formOK"
expect "Select Block past EOF is rejected (nothing selected)" "^selection=16\.\.<16$"

echo "Delete Block by size"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+shift+e;wait:0.3;field:start=0;field:endOrLength=128;popup:valueUnit=1;button:formOK;wait:0.5"
expect "delete the first 128 KB of a 512 KB file → 384 KB" "^length=393216$"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+shift+e;wait:0.3;field:start=0;field:endOrLength=128k;button:formOK;wait:0.5;key:cmd+z"
expect "⌘Z restores the deleted 128 KB in one step" "^length=524288$"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+shift+e;wait:0.3;field:start=1;field:endOrLength=3;button:formOK;wait:0.5"
expect "delete 3 bytes at offset 1: later bytes move up" "^bytes=00 1C 23 2A"
F=$(fresh k512.bin); run "$F" "click:10;key:cmd+shift+e;wait:0.3;button:presetWhole;button:formOK;wait:0.5"
expect "delete the whole file" "^length=0$"
F=$(fresh k512.bin); run "$F" "key:cmd+shift+l;click:10;key:cmd+shift+e;wait:0.3"
expect "Delete Block is refused while the file size is locked" "^length=524288$"

echo "Fixed size and read-only"
F=$(fresh paste.bin); run "$F" "key:cmd+shift+l;click:1;shiftclick:2;pasteInsert:AA"
expect "fixed-size rejects length change" "^bytes=00 11 22 33"
F=$(fresh paste.bin); run "$F" "key:cmd+shift+l;click:1;shiftclick:2;pasteWrite:AA"
expect "fixed-size allows equal-length write" "^bytes=00 AA 22 33"
F=$(fresh paste.bin); chmod 444 "$F"; run "$F" "keys:ff"
expect "read-only file opens read-only" "^readOnly=true"
expect "read-only blocks typing" "^bytes=00 11 22 33"

echo "Search"
F=$(fresh demo.bin); run "$F" "key:cmd+f;wait:0.3;tab:0;field:findText=hello;button:findAllButton;wait:0.8"
expect "Find All text, any case (4 x Hello)" "^searchResults=4"
F=$(fresh demo.bin); run "$F" "key:cmd+f;wait:0.3;tab:1;field:findHex=EF BE AD DE;button:findButton;wait:0.5"
expect "⌘F hex finds EF BE AD DE at 0x201" "^selection=513\.\.<517"
F=$(fresh demo.bin); run "$F" "key:cmd+f;wait:0.3;tab:2;field:findInteger=3735928559;popup:findIntWidth=2;button:findSigned;button:findButton;wait:0.5"
expect "integer search UInt32 LE 0xDEADBEEF" "^selection=513\.\.<517"
F=$(fresh demo.bin); run "$F" "key:cmd+f;wait:0.3;tab:2;field:findInteger=3735928559;popup:findIntWidth=2;button:findButton;wait:0.3;key:escape"
expect "signed Int32 out-of-range is rejected before searching" "^selection=0\.\.<0"
F=$(fresh demo.bin); run "$F" "key:cmd+f;wait:0.3;tab:3;field:findFloat=3.14159;popup:findFloatType=1;button:findButton;wait:0.5"
expect "float64 search 3.14159" "^selection=529\.\.<537"
F=$(fresh demo.bin); run "$F" "key:cmd+f;wait:0.3;tab:1;field:findHex=48 65;button:findButton;wait:0.5;key:cmd+g;key:cmd+g;key:cmd+shift+g"
expect "⌘G, ⌘G, ⇧⌘G: matches 0 → 277 → 336 → 277" "^selection=277\.\.<279$"
F=$(fresh replace.bin); run "$F" "key:cmd+opt+f;wait:0.3;tab:1;field:findHex=AA AA;field:replaceHex=AA AA AA;button:replaceAllButton;wait:0.8"
expect "Replace All AA AA -> AA AA AA" "^length=4"
F=$(fresh replace.bin); run "$F" "key:cmd+opt+f;wait:0.3;tab:1;field:findHex=AA AA;field:replaceHex=AA AA AA;button:replaceAllButton;wait:0.8;key:cmd+z"
expect "Replace All is one undo step" "^length=3"

echo "Save"
F=$(fresh paste.bin); run "$F" "click:0;keys:ff;key:cmd+s;wait:0.8"
expect "⌘S saves in place" "^dirty=false"
expect "bytes on disk" "ff11 2233" <(xxd "$F")
F=$(fresh paste.bin); run "$F" "click:0;keys:ee;saveTo:$WORK/copy.bin;wait:0.8"
expect "save a copy keeps document URL and dirty" "^dirty=true"
expect "copy bytes on disk" "ee11 2233" <(xxd "$WORK/copy.bin")
expect "original untouched" "0011 2233" <(xxd "$F")

echo "Edge files"
for f in empty one sixteen seventeen; do F=$(fresh $f.bin); run "$F" "key:cmd+down;key:cmd+up;key:cmd+down"; expect "$f.bin opens and navigates" "^length="; done
F=$(fresh inspector.bin); run "$F" "click:0"
expect "inspector fixture opens" "^bytes=34 12 FF 00 00 80 E5 8E 26"

echo "Rendering through AppKit (regression: grid painted over on screen)"
F=$(fresh demo.bin); run "$F" "wait:0.5;cacheShot:$WORK/render"
python3 - "$WORK/render-content.png" > "$WORK/render.txt" <<'PY'
import sys, zlib, struct
# Count distinct pixel values in the PNG without third-party modules.
d=open(sys.argv[1],'rb').read(); pos=8; w=h=0; idat=b''
while pos < len(d):
    n=struct.unpack('>I',d[pos:pos+4])[0]; t=d[pos+4:pos+8]; c=d[pos+8:pos+8+n]; pos+=12+n
    if t==b'IHDR': w,h=struct.unpack('>II',c[:8])
    if t==b'IDAT': idat+=c
raw=zlib.decompress(idat); stride=w*4+1
vals=set(raw[r*stride+1:(r+1)*stride:4] [i] for r in range(0,h,7) for i in range(0,w,5))
print("distinct=%d" % len(vals))
PY
expect "window content renders grid text (many distinct pixel values)" "distinct=([4-9][0-9]|[1-9][0-9][0-9])" "$WORK/render.txt"

echo "Drag and drop"
F=$(fresh demo.bin); cp "$WORK/sixteen.bin" "$WORK/dropme.bin"; run "$F" "drop:$WORK/dropme.bin;wait:1"
expect "dropping a file onto the window opens it" "^documents=.*dropme.bin"

echo "Inspector"
F=$(fresh inspector.bin); run "$F" "click:0"
expect "UInt16 LE of 34 12 = 4660 (0x1234)" "UInt16=4660 "
F=$(fresh inspector.bin); run "$F" "click:3"
expect "Int24 LE of 00 00 80 = -8388608" "Int24=-8388608 "
F=$(fresh inspector.bin); run "$F" "click:6"
expect "ULEB128 of E5 8E 26 = 624485" "ULEB128=624485 "
F=$(fresh leb-truncated.bin); run "$F" "click:0"
expect "isolated 80 at EOF: ULEB128 invalid" "ULEB128=Invalid"

echo "Analysis"
F=$(fresh crc.bin); run "$F" "key:cmd+shift+k;wait:0.4;button:formOK;wait:0.8"
expect "Checksum sheet: CRC-32/ISO-HDLC = CBF43926" "checksum=CRC-32/ISO-HDLC=CBF43926"
F=$(fresh crc.bin); run "$F" "checksums;wait:0.5"
expect "CRC-32C = E3069283" "checksum=CRC-32C/ISCSI.*=E3069283"
expect "CRC-16/CCITT-FALSE = 29B1" "checksum=CRC-16/CCITT-FALSE.*=29B1"
F=$(fresh sixteen.bin); run "$F" "key:cmd+shift+t;wait:0.8"
expect "Statistics: 16 bytes, 16 distinct" "statsSummary=Document: 16 bytes, 16 distinct"
F=$(fresh calib-a.bin); run "$F" "compareWith:$WORK/calib-b.bin;wait:1.5"
expect "compare 1 MiB calibration BINs: 2 ranges" "^compareRows=2$"
expect "first range 0x120 length 2" "^diff=288,2,288,2,changed$"
expect "second range 0xFFF00 length 1" "^diff=1048320,1,1048320,1,changed$"
python3 - "$WORK" <<'PY'
import sys, random
d=sys.argv[1]; r=random.Random(5)
a=bytearray(r.getrandbits(8) for _ in range(64*1024)); b=bytearray(a)
b[0x40:0x44]=b'\xDE\xAD\xBE\xEF'; b[0x120:0x120]=b'INSERTED-24-BYTES-HERE!!'; del b[0x2000:0x2040]; b[0x8000]^=0xFF
open(d+'/cmp-a.bin','wb').write(a); open(d+'/cmp-b.bin','wb').write(b)
PY
F=$(fresh cmp-a.bin); run "$F" "compareWith:$WORK/cmp-b.bin;wait:1.5;compareNext;wait:0.3"
expect "smart compare: insertion + deletion + 2 changes = exactly 4 differences" "^compareRows=4$"
expect "smart compare: 24 inserted bytes" "^diff=288,0,288,24,inserted$"
expect "smart compare: 64 deleted bytes re-aligned" "^diff=8168,64,8192,0,deleted$"
expect "smart compare: change after both shifts found at the right offsets" "^diff=32808,1,32768,1,changed$"
expect "compare window navigates to difference 2 of 4" "compareIndex=2 compareMode=Smart"
F=$(fresh cmp-a.bin); run "$F" "compareWithPositional:$WORK/cmp-b.bin;wait:1.5"
expect "positional mode still available (insertion shifts everything)" "^compareRows=([5-9][0-9]|[1-9][0-9][0-9]+)$"
F=$(fresh calib-a.bin); run "$F" "click:500;keys:00;compareWith:$WORK/calib-a.bin;wait:1.5"
expect "compare includes unsaved edits" "^compareRows=1$"

echo "Addressed formats and snapshots"
rm -f "$WORK/state.txt"; timeout 60 "$APP" -importHex "$WORK/fixture.hex" -dumpState "$WORK/state.txt" -quitAfterCapture -uiTestHeadless >"$WORK/app.log" 2>&1
expect "Intel HEX import: two segments with a folded gap" "^segments=10000:2,10010:1$"
expect "three visual rows (data, gap, data)" "^rowCount=3$"
expect "imported documents are fixed size" "^fixed=true"
rm -f "$WORK/state.txt"; timeout 60 "$APP" -openSnapshot "$WORK/snapshot.core" -dumpState "$WORK/state.txt" -quitAfterCapture -uiTestHeadless >"$WORK/app.log" 2>&1
expect "Mach-O core snapshot: two regions" "^segments=100000000:256,100010000:512$"
expect "snapshots are read-only" "^readOnly=true"

echo "Printing"
F=$(fresh calib-a.bin); run "$F" "select:0-FFF;printPDF:$WORK/print.pdf;wait:0.5"
python3 - "$WORK/print.pdf" > "$WORK/pages.txt" <<'PY'
import re,sys
d=open(sys.argv[1],'rb').read()
print("pages=%d" % len(re.findall(rb'/Type\s*/Page[^s]', d)))
PY
expect "selection (4096 bytes) prints on multiple pages with headings" "pages=[2-9]" "$WORK/pages.txt"

if [ "${SPARSE:-1}" = "1" ]; then
echo "Sparse file > 4 GiB"
python3 - "$WORK/sparse.bin" <<'PY'
import sys
with open(sys.argv[1],'wb') as f:
    f.seek(0x100000010); f.write(b'\x5A'); f.truncate(0x140000000)
PY
run "$WORK/sparse.bin" "key:cmd+l;wait:0.3;field:offset=100000010;button:formOK;wait:0.3"
expect "Go To 0x100000010 shows the exact byte" "^caretByte=5A"
run "$WORK/sparse.bin" "key:cmd+l;wait:0.3;field:offset=100000010;button:formOK;wait:0.3;key:left"
expect "previous moves one byte" "^caret=4294967311$"
run "$WORK/sparse.bin" "key:cmd+l;wait:0.3;field:offset=100000010;button:formOK;wait:0.3;key:right"
expect "next moves one byte" "^caret=4294967313$"
run "$WORK/sparse.bin" "key:cmd+l;wait:0.3;field:offset=100000010;button:formOK;wait:0.3;keys:a5;key:cmd+s;wait:8"
expect "edit + save at 0x100000010" "^dirty=false"
python3 - "$WORK/sparse.bin" > "$WORK/sparse.txt" <<'PY'
import sys
f=open(sys.argv[1],'rb'); f.seek(0x10); a=f.read(1); f.seek(0x100000010); b=f.read(1)
import os
print("at10=%02X at100000010=%02X size=%X" % (a[0], b[0], os.path.getsize(sys.argv[1])))
PY
expect "offset 0x10 unchanged, byte written, size kept" "at10=00 at100000010=A5 size=140000000" "$WORK/sparse.txt"
fi

"$ROOT/scripts/unregister-build-apps.sh"
echo
echo "PASS=$PASS FAIL=$FAIL  (work dir: $WORK)"
[ $FAIL -eq 0 ]
