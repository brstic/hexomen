#!/usr/bin/env python3
"""Generates Hexomen acceptance fixtures deterministically.

Usage: python3 scripts/make-fixtures.py [output-dir] [--sparse]
"""
import os, sys, struct, random

out = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith('-') else os.path.join(os.path.dirname(__file__), '..', 'Fixtures')
os.makedirs(out, exist_ok=True)
def w(name, data):
    with open(os.path.join(out, name), 'wb') as f: f.write(data)

w('paste.bin', bytes([0x00, 0x11, 0x22, 0x33]))
w('empty.bin', b'')
w('one.bin', b'\x41')
w('sixteen.bin', bytes(range(16)))
w('seventeen.bin', bytes(range(17)))
w('inspector.bin', bytes([0x34, 0x12, 0xFF, 0x00, 0x00, 0x80, 0xE5, 0x8E, 0x26]))
w('leb-truncated.bin', bytes([0x80]))
w('crc.bin', b'123456789')
w('replace.bin', bytes([0xAA, 0xAA, 0xAA]))
demo = bytearray()
demo += b'Hexomen demo file\x00\x01\x02\x03' + bytes(range(256)) + b'Hello, world! The quick brown fox jumps over the lazy dog.\n' * 4
demo += struct.pack('<IHHQd', 0xDEADBEEF, 0x1234, 0xFFFF, 1700000000, 3.14159)
w('demo.bin', bytes(demo))
w('fixture.hex', b':020000040001F9\n:02000000AABB99\n:01001000CC23\n:00000001FF\n')

# Two 1 MiB calibration BINs differing at 0x120, 0x121 and 0xFFF00.
rnd = random.Random(1234)
a = bytearray(rnd.getrandbits(8) for _ in range(1 << 20))
b = bytearray(a)
for off in (0x120, 0x121, 0xFFF00): b[off] ^= 0xFF
w('calib-a.bin', bytes(a)); w('calib-b.bin', bytes(b))

# Synthetic Mach-O core snapshot with two regions and a hole.
def core(regions):
    cmd = 72
    hdr = 32 + cmd * len(regions)
    data_off = (hdr + 4095) // 4096 * 4096
    o = struct.pack('<IiiIIIII', 0xFEEDFACF, 0x0100000C, 0, 4, len(regions), cmd * len(regions), 0, 0)
    payload = []
    for i, (addr, data) in enumerate(regions):
        name = ('REGION%d' % i).encode().ljust(16, b'\0')
        o += struct.pack('<II', 0x19, cmd) + name + struct.pack('<QQQQIIII', addr, len(data), data_off, len(data), 3, 3, 0, 0)
        payload.append((data_off, data)); data_off += len(data)
    o = bytearray(o)
    for off, data in payload:
        o += b'\0' * (off - len(o)); o += data
    return bytes(o)
w('snapshot.core', core([(0x100000000, b'TEXT' * 64), (0x100010000, bytes(range(256)) * 2)]))

if '--sparse' in sys.argv:
    p = os.path.join(out, 'sparse-5g.bin')
    with open(p, 'wb') as f:
        f.seek(0x100000010); f.write(b'\x5A'); f.truncate(0x140000000)
print('fixtures written to', os.path.abspath(out))
