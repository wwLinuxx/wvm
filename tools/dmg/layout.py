#!/usr/bin/env python3
"""layout.py VOLUME BACKGROUND : write VOLUME/.DS_Store, which tells Finder the size of the window, its background picture
and the places of WVM.app and Applications. VOLUME is the mounted, writable DMG; BACKGROUND is a path in it."""
import ctypes, plistlib, struct, sys

volume, background = sys.argv[1], sys.argv[2]
WIDTH, HEIGHT = 660, 420

def alias(path):
    """What Finder keeps to find the picture again: an alias record of macOS."""
    core = ctypes.CDLL('/System/Library/Frameworks/CoreServices.framework/CoreServices')
    core.GetAliasSize.restype = ctypes.c_long; core.GetAliasSize.argtypes = [ctypes.c_void_p]
    handle, folder = ctypes.c_void_p(), ctypes.c_ubyte()
    status = core.FSNewAliasFromPath(None, path.encode(), ctypes.c_uint32(0), ctypes.byref(handle), ctypes.byref(folder))
    if status or not handle.value: sys.exit(f'cannot make an alias of {path}: error {status}')
    return ctypes.string_at(ctypes.cast(handle, ctypes.POINTER(ctypes.c_void_p))[0], core.GetAliasSize(handle))

def blob(data): return b'blob' + struct.pack('>I', len(data)) + data
def plist(**values): return blob(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))
def place(x, y): return blob(struct.pack('>IIII', x, y, 0xffffffff, 0xffff0000))

records = [
    ('.', b'bwsp', plist(ContainerShowSidebar=False, ShowPathbar=False, ShowSidebar=False, ShowStatusBar=False, ShowTabView=False, ShowToolbar=False,
                         SidebarWidth=0, WindowBounds='{{%d, %d}, {%d, %d}}' % (240, 180, WIDTH, HEIGHT + 28))),
    ('.', b'icvl', b'type' + b'icnv'),
    ('.', b'icvp', plist(viewOptionsVersion=1, backgroundType=2, backgroundImageAlias=alias(f'{volume}/{background}'), backgroundColorRed=1.0, backgroundColorGreen=1.0, backgroundColorBlue=1.0,
                         iconSize=128.0, textSize=13.0, gridSpacing=100.0, gridOffsetX=0.0, gridOffsetY=0.0, labelOnBottom=True, arrangeBy='none', showIconPreview=False, showItemInfo=False)),
    ('.', b'vSrn', b'long' + struct.pack('>I', 1)),
    ('Applications', b'Iloc', place(490, 210)),
    ('WVM.app', b'Iloc', place(170, 210)),
]

# The file is a store of blocks (sizes are powers of two) with one leaf of a B-tree in it.
leaf = struct.pack('>II', 0, len(records)) + b''.join(struct.pack('>I', len(name)) + name.encode('utf-16-be') + code + value for name, code, value in records)
bits = max(12, len(leaf).bit_length())
ROOT, TREE, LEAF = (0x800, 11), (0x20, 5), (1 << bits, bits)              # block: offset, log2 of its size
address = lambda block: block[0] | block[1]
offsets = [address(ROOT), address(TREE), address(LEAF)] + [0] * 253
free = {n: [] for n in range(32)}
at, end = 0, 1 << 31
used = sorted([(0, 32)] + [(block[0], 1 << block[1]) for block in (ROOT, TREE, LEAF)])
def give(start, stop):
    while start < stop:
        size = (start & -start).bit_length() - 1 if start else 31
        while start + (1 << size) > stop: size -= 1
        free[size].append(start); start += 1 << size
for start, size in used: give(at, start); at = start + size
give(at, end)
root = struct.pack('>II', 3, 0) + struct.pack('>256I', *offsets) + struct.pack('>I', 1) + b'\x04DSDB' + struct.pack('>I', 1)
root += b''.join(struct.pack('>I', len(free[n])) + b''.join(struct.pack('>I', o) for o in free[n]) for n in range(32))
data = bytearray((1 << bits) * 2)
def put(offset, content): data[offset:offset + len(content)] = content
put(0, b'Bud1' + struct.pack('>III', ROOT[0], 1 << ROOT[1], ROOT[0]) + struct.pack('>IIII', 0x100c, 0x87, 0x200b, 0))
put(ROOT[0], root)
put(TREE[0], struct.pack('>IIIII', 2, 0, len(records), 1, 0x1000))
put(LEAF[0], leaf)
assert len(root) <= 1 << ROOT[1] and len(leaf) <= 1 << LEAF[1]
with open(f'{volume}/.DS_Store', 'wb') as file: file.write(struct.pack('>I', 1) + data)
