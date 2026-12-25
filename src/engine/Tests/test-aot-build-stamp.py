#!/usr/bin/env python3
"""Saved translations belong to one build: another build must not run them, even when nobody raised AOT_EMITTER_EPOCH.
   test-aot-build-stamp.py [ENGINE_RUN IMAGE]"""
import os, pathlib, re, struct, subprocess, sys, tempfile
here = pathlib.Path(__file__).resolve().parent.parent
run, image = map(pathlib.Path, sys.argv[1:3]) if len(sys.argv) > 2 else (here/'.build/release/engine-run', here/'.build/images/t_sanity')

def uuid_at(data):                       # offset of the 16 bytes of LC_UUID in a thin 64-bit Mach-O file
    count, at = struct.unpack_from('<I', data, 16)[0], 32
    for _ in range(count):
        kind, size = struct.unpack_from('<II', data, at)
        if kind == 0x1b: return at + 8
        at += size
    sys.exit('no LC_UUID')

with tempfile.TemporaryDirectory() as work:
    work = pathlib.Path(work); cache = work/'x.aot'; rights = work/'rights.plist'; other = work/'engine-run'
    rights.write_bytes(subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', run], capture_output=True, check=True).stdout)
    data = bytearray(run.read_bytes()); at = uuid_at(data); data[at] ^= 0xff
    other.write_bytes(data); other.chmod(0o755)
    subprocess.run(['codesign', '-f', '-s', '-', '--entitlements', rights, other], check=True, capture_output=True)

    def key(program):                    # the key in the header of the file after a run of this program
        subprocess.run([program, image], env={**os.environ, 'LC_HVDBT_AOT_CACHE': str(cache), 'ENGINE_ALARM': '60'}, capture_output=True, timeout=70) # its exit code belongs to the image
        return cache.read_bytes()[:32].hex(' ') if cache.exists() else sys.exit('no file with translations was written')
    first, again, second = key(run), key(run), key(other)
print(first, again, second, sep='\n')
if first != again: sys.exit('FAIL [aot-build-stamp]: the same build does not take its own file')
if first == second: sys.exit('FAIL [aot-build-stamp]: another build takes the file')
print('PASS [aot-build-stamp]')
