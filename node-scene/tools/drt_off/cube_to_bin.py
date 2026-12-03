#!/usr/bin/env python3
"""NODE DRT v3 - NodeDRT_inverse.cube -> NodeDRT_inverse.bin

The plugin reads the inverse LUT as raw little-endian float32, never as text:
a text parser goes through the C locale, and in a French (or German...) macOS
the decimal point is a comma, so '0.123' would not read. Layout:
  8 bytes  b'NDRTINV1'
  int32    N (LUT_3D_SIZE)
  float32  N*N*N*3 values, red fastest - the cube's own order.
Usage: cube_to_bin.py in.cube out.bin
"""
import struct, sys
src, dst = sys.argv[1], sys.argv[2]
n = None; vals = []
for line in open(src):
    s = line.strip()
    if not s or s[0] == '#' or s.startswith(('TITLE', 'DOMAIN')): continue
    if s.startswith('LUT_3D_SIZE'): n = int(s.split()[1]); continue
    vals.extend(float(x) for x in s.split()[:3])
assert n and len(vals) == n * n * n * 3, (n, len(vals))
with open(dst, 'wb') as f:
    f.write(b'NDRTINV1'); f.write(struct.pack('<i', n)); f.write(struct.pack('<%df' % len(vals), *vals))
print('%s: %d^3' % (dst, n))
