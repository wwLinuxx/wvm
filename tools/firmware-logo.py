#!/usr/bin/env python3
"""Put the WVM logo into the UEFI firmware, in place of the TianoCore one. Windows shows it as well while it starts.

  firmware-logo.py FIRMWARE.fd[.bz2] LOGO.bmp OUT.fd

The program that draws the picture (LogoDxe) is copied to the free end of its volume with the new picture in its resources, and the
old copy becomes a pad file. All other programs stay where they are; only two texts of BdsDxe change, see TEXTS.
"""
import bz2, lzma, struct, sys, uuid

LOGO = uuid.UUID('F74D20EE-37E7-48FC-97F7-9B1047749C69').bytes_le
LZMA = uuid.UUID('EE4E5898-3914-4259-9D6E-DC7BD79403CF').bytes_le
TEXTS = [ # old, new, encoding
    # "BdsDxe: loading Boot0001 ..." and "starting ..." on top of the logo at every start. What fails to start is still reported.
    ('%a: %a %s "%s" from %s\n', '', 'utf-16le'),
    ('%a: No bootable option or device was found.\n%a: Press any key to enter the Boot Manager Menu.\n',
     'No system found. Put an ISO in the CD drive and restart the VM.\nAny key opens the boot menu.\n', 'ascii'),
]
u16 = lambda d, o: struct.unpack_from('<H', d, o)[0]
u32 = lambda d, o: struct.unpack_from('<I', d, o)[0]
u24 = lambda d, o: int.from_bytes(d[o:o + 3], 'little')
up = lambda n, to: (n + to - 1) & -to


def need(right, text):
    if not right: sys.exit('firmware-logo: ' + text)


def pixels(bmp):
    """Rows from the top, blue-green-red, on black."""
    start, width, height, bits = u32(bmp, 10), *struct.unpack_from('<ii', bmp, 18), u16(bmp, 28)
    need(bmp[:2] == b'BM' and bits in (24, 32), 'the logo must be a BMP with 24 or 32 bits')
    step, line, rows = bits // 8, up(width * bits // 8, 4), []
    for y in range(abs(height)):
        row = bmp[start + (y if height < 0 else height - 1 - y) * line:][:width * step]
        rows.append(row if step == 3 else bytes(row[i + c] * row[i + 3] // 255 for i in range(0, len(row), 4) for c in range(3)))
    return width, abs(height), b''.join(rows)


def file_header(header, size):
    """The 24 bytes in front of a file, with its size and checksum."""
    h = bytearray(header); h[20:23] = size.to_bytes(3, 'little'); h[16] = 0
    h[16] = -(sum(h) - h[17] - h[23]) & 255
    return bytes(h)


def new_program(pe, picture):
    """LogoDxe with another picture. Its sections lie in the file as in memory; the resources come before the last one, .reloc."""
    width, height, bgr = picture
    head = u32(pe, 60); optional = head + 24; table = optional + u16(pe, head + 20)
    sections = [table + 40 * i for i in range(u16(pe, head + 6))]
    names = [pe[s:s + 8].rstrip(b'\0') for s in sections]
    need(names[-2:] == [b'.rsrc', b'.reloc'] and all(u32(pe, s + 12) == u32(pe, s + 20) for s in sections), 'LogoDxe looks different from what is known')
    res, rel = sections[-2:]
    start, end, align = u32(pe, res + 12), u32(pe, rel + 12), u32(pe, optional + 32)
    entry = pe.index(LOGO, start) - 16 # address, size, code page, 0
    need(u32(pe, entry) == entry + 16, 'the resources of LogoDxe look different from what is known')
    image = struct.pack('<II', 12, 0) + struct.pack('<BHH', 0x16, width, height) + bgr + b'\0' # a 24 bit image, end of images
    package = (len(image) + 4).to_bytes(3, 'little') + b'\x06' + image + b'\x04\0\0\xdf'
    package = LOGO + struct.pack('<I', len(package) + 20) + package
    out = bytearray(pe[:entry + 16]) + package
    out += b'\0' * (up(len(out), align) - len(out)); at = len(out); grown = at - end
    out += pe[end:end + u32(pe, rel + 16)]
    struct.pack_into('<I', out, entry + 4, len(package))
    struct.pack_into('<II', out, res + 8, at - start, start); struct.pack_into('<I', out, res + 16, at - start)
    struct.pack_into('<I', out, rel + 12, at); struct.pack_into('<I', out, rel + 20, at)
    struct.pack_into('<I', out, optional + 8, u32(pe, optional + 8) + grown) # initialized data
    struct.pack_into('<I', out, optional + 56, up(len(out), align)) # size of the image
    struct.pack_into('<I', out, optional + 112 + 8 * 2 + 4, at - start); struct.pack_into('<I', out, optional + 112 + 8 * 5, at)
    return bytes(out)


def with_logo(volumes, picture):
    old = volumes.find(LOGO); need(old > 0 and volumes[old + 18] == 7, 'LogoDxe is missing')
    size = u24(volumes, old + 20); file = volumes[old:old + size]
    # the volume around it, and where its files end
    base = [b for b in starts(volumes) if b < old < b + u32(volumes, b + 32)][-1]
    length, extra = u32(volumes, base + 32), u16(volumes, base + 52)
    at = base + (up(extra + u32(volumes, base + extra + 16), 8) if extra else u16(volumes, base + 48))
    while volumes[at:at + 24] != b'\xff' * 24:
        step = u24(volumes, at + 20); need(step >= 24, 'a file of the volume is damaged')
        at = base + up(at - base + step, 8)
    need(not volumes[at:base + length].strip(b'\xff'), 'the end of the volume is not free')
    # the sections of the file: only the program changes
    new, p = b'', 24
    while p < size:
        n = u24(file, p); need(n >= 4, 'LogoDxe is damaged')
        body = file[p + 4:p + n]
        if file[p + 3] == 0x10: body = new_program(body, picture)
        new += b'\0' * (up(len(new), 4) - len(new)) + (len(body) + 4).to_bytes(3, 'little') + file[p + 3:p + 4] + body
        p = up(p + n, 4)
    need(at + 24 + len(new) <= base + length and len(new) < 1 << 24, 'the logo is too large')
    out = bytearray(volumes)
    out[at:at + 24 + len(new)] = file_header(file[:24], 24 + len(new)) + new
    pad = bytearray(file[:24]); pad[:16] = b'\xff' * 16; pad[18] = 0xf0
    out[old:old + 24] = file_header(pad, size)
    return bytes(out)


def with_texts(volumes):
    """The texts of TEXTS, each in the place of the old one."""
    for old, new, code in TEXTS:
        old, new = (old + '\0').encode(code), new.encode(code); at = volumes.find(old)
        need(at > 0 and volumes.find(old, at + 1) < 0, 'a text of BdsDxe looks different from what is known')
        need(len(new) < len(old), 'a new text is too long')
        volumes = volumes[:at] + new.ljust(len(old), b'\0') + volumes[at + len(old):]
    return volumes


def starts(data):
    """Where volumes begin: "_FVH" and a header whose 16 bit numbers add up to 0. The letters alone are also in programs."""
    p = data.find(b'_FVH')
    while p >= 0:
        b = p - 40
        if b >= 0 and u16(data, b + 48) in range(56, 512, 2) and sum(struct.unpack_from('<%dH' % (u16(data, b + 48) // 2), data, b)) & 0xffff == 0: yield b
        p = data.find(b'_FVH', p + 1)


def main(source, logo, target):
    firmware = open(source, 'rb').read()
    if source.endswith('.bz2'): firmware = bz2.decompress(firmware)
    section = firmware.find(LZMA) - 4; need(section > 0, 'no packed volume in the firmware')
    size, skip = u24(firmware, section), u16(firmware, section + 20)
    packed = firmware[section + skip:section + size]
    volumes = lzma.decompress(packed, format=lzma.FORMAT_ALONE)
    changed = with_texts(with_logo(volumes, pixels(open(logo, 'rb').read())))
    props = packed[0]
    again = bytearray(lzma.compress(changed, format=lzma.FORMAT_ALONE, filters=[{
        'id': lzma.FILTER_LZMA1, 'preset': 9, 'dict_size': u32(packed, 1), 'lc': props % 9, 'lp': props // 9 % 5, 'pb': props // 45}]))
    again[5:13] = len(changed).to_bytes(8, 'little') # the firmware wants to know the size in advance
    # the one file of the outer volume that holds the packed section
    file = section - 24; end = u32(firmware, 32); old = u24(firmware, file + 20)
    need(firmware[40:44] == b'_FVH' and firmware[file + 18] == 0x0b and file + old == section + size, 'the firmware looks different from what is known')
    need(not firmware[file + old:end].strip(b'\xff'), 'something follows the packed volume')
    need(file + 24 + skip + len(again) <= end, 'the new volume does not fit')
    body = (skip + len(again)).to_bytes(3, 'little') + firmware[section + 3:section + skip] + again
    out = firmware[:file] + file_header(firmware[file:section], 24 + len(body)) + body
    out += b'\xff' * (end - len(out)) + firmware[end:]
    need(len(out) == len(firmware) and lzma.decompress(bytes(again), format=lzma.FORMAT_ALONE) == changed, 'the result is wrong')
    open(target, 'wb').write(out)


if __name__ == '__main__':
    if len(sys.argv) != 4: sys.exit(__doc__)
    main(*sys.argv[1:])
