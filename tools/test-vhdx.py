#!/usr/bin/env python3
"""Does a VHDX survive a power cut? Run it after every change in src/qemu/block/vhdx*.

  tools/test-vhdx.py [SEEDS [FIRST [FILE.vhdx]]]     about 5 s for each seed; 20 seeds if not given. FILE: goes on with a copy of it

Each seed creates a small disk and lets qemu-io write, flush and discard at random places, many requests at once, while test-vhdx.c
writes down what reaches the file. Discards begin and end anywhere, also over writes that still run, and the place is written again at once. Then the power is cut 40 times: everything before the last barrier that was done is in the file, and
of the rest any part. In what is left, all that was flushed must be there, and nothing may appear that was not written. An own reader,
made after Microsoft's specification, replays the log; QEMU must see the same, both read-only and after a repair. In every third seed
one write, flush or change of the size fails.
"""
import json, os, pathlib, random, re, select, shutil, struct, subprocess, sys, tempfile, time

root = pathlib.Path(__file__).resolve().parent.parent
qemu = pathlib.Path(os.environ.get('WVM_BUILD', root / '.build')) / 'qemu'
WRITE, SIZE, HOLE, BARRIER, FAILED = range(1, 6)
K, MB = 4096, 1 << 20


def now():
    return time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)


# --- a reader of VHDX files that shares nothing with QEMU

CRC = []
for i in range(256):
    for _ in range(8):
        i = (i >> 1) ^ (0x82F63B78 if i & 1 else 0)
    CRC.append(i)


def checksum_ok(data, at):
    c = 0xffffffff
    for x in data[:at] + bytes(4) + data[at + 4:]:
        c = (c >> 8) ^ CRC[(c ^ x) & 255]
    return struct.unpack_from('<I', data, at)[0] == c ^ 0xffffffff


def replay(log, guid, file_size):
    """The sectors that the log has for the file: {offset: 4 KB}. Active is the sequence whose newest entry has the highest number."""
    def entry(at):
        signature, _, length, tail, number, count, _, its_guid, flushed, last = struct.unpack_from('<4sIIIQII16sQQ', log, at)
        if signature == b'loge' and its_guid == guid and number and 0 < length <= len(log) and length % K == tail % K == 0 and tail < len(log):
            data = (log + log)[at:at + length]
            if checksum_ok(data, 4):
                return dict(at=at, length=length, tail=tail, number=number, count=count, flushed=flushed, last=last, data=data)

    best = []
    for start in range(0, len(log), K):
        found, at = [], start
        while (e := entry(at)) and (not found or e['number'] == found[-1]['number'] + 1) and sum(x['length'] for x in found) < len(log):
            found.append(e)
            at = (at + e['length']) % len(log)
        places = [e['at'] for e in found]
        if found and found[-1]['tail'] in places and (not best or found[-1]['number'] > best[-1]['number']):
            best = found[places.index(found[-1]['tail']):]
    assert best, 'the header names a log that has no complete entry'
    sectors = {}
    assert file_size >= best[-1]['flushed'], 'the file is shorter than its log says'
    for e in best:
        file_size, at = max(file_size, e['last']), (64 + 32 * e['count'] + K - 1) // K * K
        for i in range(e['count']):
            signature, trailing, leading, offset, number = struct.unpack_from('<4s4s8sQQ', e['data'], 64 + 32 * i)
            sector = e['data'][at:at + K]
            assert (signature, sector[:4], number, offset % K) == (b'desc', b'data', e['number'], 0), 'bad descriptor in the log'
            sectors[offset] = leading + sector[8:4092] + trailing
            at += K
    return sectors, file_size


def read_vhdx(image):
    """The places of the blocks {block: offset in the file}, and the size of a block."""
    heads = [h for h in (image[at:at + K] for at in (65536, 131072)) if h[:4] == b'head' and checksum_ok(h, 4)]
    assert heads, 'no valid header'
    head = max(heads, key=lambda h: struct.unpack_from('<Q', h, 8)[0])
    guid, (log_length, log_offset) = head[48:64], struct.unpack_from('<IQ', head, 68)
    sectors, size = replay(bytes(image[log_offset:log_offset + log_length]), guid, len(image)) if guid != bytes(16) else ({}, len(image))
    regions = {bytes(image[at:at + 4]).hex(): struct.unpack_from('<QI', image, at + 16) for at in (196624, 196656)}
    (table, length), (metadata, _) = regions['6677c22d'], regions['06a27c8b']
    items = {bytes(image[at:at + 4]).hex(): metadata + struct.unpack_from('<I', image, at + 16)[0] for at in range(metadata + 32, metadata + 32 + 5 * 32, 32)}
    block_size, = struct.unpack_from('<I', image, items['3767a1ca'])
    disk_size, = struct.unpack_from('<Q', image, items['2442a52f'])
    entries = bytearray(image[table:table + length])
    for offset, sector in sectors.items():
        assert table <= offset < table + length, 'the log changes something else than the table of blocks'
        entries[offset - table:offset - table + K] = sector
    ratio, places, used = (1 << 23) * 512 // block_size, {}, set()
    for block in range((disk_size + block_size - 1) // block_size):
        entry, = struct.unpack_from('<Q', entries, (block + block // ratio) * 8)
        if entry & 7 == 6:
            offset = entry >> 20 << 20
            assert offset not in used and offset + block_size <= size, f'block {block} is at a wrong place'
            places[block] = offset
            used.add(offset)
    return places, block_size


# --- the guest

class Guest:
    """qemu-io with one disk. Every request on `writes` has its range in 4 KB, its pattern, and the times when it was sent and done."""

    def __init__(self, disk, log, library, fail):
        more = {'IOLOG_FAIL': str(fail)} if fail else {}
        self.fail, self.text, self.running, self.writes, self.flushes, self.pauses = fail, '', {}, [], [], []
        self.process = subprocess.Popen([qemu / 'qemu-io', '-f', 'vhdx', '-d', 'unmap', '-t', 'writeback', disk], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                        env={**os.environ, 'IOLOG_FILE': str(disk), 'IOLOG_OUT': str(log), 'DYLD_INSERT_LIBRARIES': str(library), **more})
        os.set_blocking(self.process.stdout.fileno(), False)
        self.prompt()

    def read(self, wait):
        if not select.select([self.process.stdout], [], [], wait)[0]:
            return
        data = os.read(self.process.stdout.fileno(), 1 << 16).decode()
        assert data, 'qemu-io ended: ' + self.text[-300:]
        self.text += data
        while m := re.search(r'(wrote|discard) \d+/(\d+) bytes at offset (\d+)\n.*\n', self.text):
            self.text = self.text[:m.start()] + self.text[m.end():]
            if write := self.running.pop((int(m[3]), int(m[2])), None):
                write['done'] = now()
        assert self.fail or not re.search('error|failed', self.text), self.text[-300:]

    def prompt(self):
        until = time.monotonic() + 30 # stands still while the Mac sleeps
        while 'qemu-io> ' not in self.text:
            assert time.monotonic() < until, 'qemu-io hangs'
            self.read(1)

    def say(self, command):
        self.read(0)
        self.text = self.text.replace('qemu-io> ', '')
        self.process.stdin.write(command.encode() + b'\n')
        self.process.stdin.flush()
        self.prompt()

    def busy(self, first, end):
        return any(w['first'] < end and first < w['end'] for w in self.running.values())

    def write(self, first, count, pattern):
        if not self.busy(first, first + count):
            w = dict(first=first, end=first + count, pattern=pattern, sent=now(), done=None)
            self.writes.append(w)
            self.running[first * K, count * K] = w
            self.say(f'aio_write -P {pattern} {first * K} {count * K}')

    def discard(self, at, length):
        """In sectors of 512 bytes. It may meet writes to the same place that still run. Only the 4 KB pieces that are whole in it may change."""
        w = dict(first=(at + 7) // 8, end=(at + length) // 8, pattern=None, sent=now(), done=None)
        self.writes.append(w)
        self.say(f'discard {at * 512} {length * 512}')
        w['done'] = now()

    def flush(self):
        sent = now()
        self.say('flush')
        self.flushes.append((sent, now()))

    def wait(self):
        self.say('aio_flush')
        self.running.clear() # what is still in it has failed

    def end(self, clean):
        if clean:
            self.process.stdin.write(b'quit\n')
            self.process.stdin.close()
            assert self.process.wait(30) == 0 or self.fail, 'qemu-io did not end well'
        else:
            self.process.kill()
            self.process.wait()

    def pause(self, seconds):
        begin = now()
        time.sleep(seconds)
        if seconds > 2 and not self.fail:
            self.pauses.append((begin, now()))

    def allowed(self, when, before, only_qemu):
        """What may be in each 4 KB after a power cut: the last content that was flushed, or anything that was sent later. When only QEMU
        died, what was written before a pause is there as well, without a flush: QEMU may keep a change to itself for one second."""
        flushed = max((sent for sent, done in self.flushes + (self.pauses if only_qemu else []) if done <= when), default=0)
        result = {n: {byte} for n, byte in enumerate(before[::K]) if byte}
        for w in self.writes:
            if w['sent'] > when:
                break
            sure = w['done'] and w['done'] <= flushed
            for n in range(w['first'], w['end']):
                if w['pattern'] is None: # a discard is only a hint
                    result[n] = result.get(n, {0}) | {0}
                else:
                    result[n] = {w['pattern']} if sure else result.get(n, {0}) | {w['pattern']}
        return result


def work(guest, rnd, megabytes):
    hot, discards = [rnd.randrange(megabytes) for _ in range(rnd.choice([6, 20, 60]))], rnd.choice([.05, .3])
    guest.write(rnd.randrange(megabytes * 256 - 16), 16, rnd.randrange(1, 256))
    guest.wait()
    guest.pause(2.5)
    for _ in range(rnd.choice([60, 150, 300])):
        kind = rnd.random()
        if rnd.random() < discards:
            # from the start of a MB or from any sector, and often written again at once
            at, length = rnd.choice(hot) * 2048 + rnd.choice([0, rnd.randrange(2048)]), rnd.choice([2048, 4096, rnd.randrange(1, 9000)])
            at = min(at, megabytes * 2048 - length)
            guest.discard(at, length)
            if rnd.random() < .7:
                count = rnd.choice([1, 16, 300])
                guest.write(min(at // 8 + rnd.randrange(length // 8 + 1), megabytes * 256 - count), count, rnd.randrange(1, 256))
        elif kind < .85:
            count = rnd.choice([1, 1, 2, 4, 16, 64, 300])
            guest.write(min(rnd.choice(hot) * 256 + rnd.randrange(256), megabytes * 256 - count), count, rnd.randrange(1, 256))
        elif kind < .95:
            guest.flush()
        else:
            guest.wait()
            guest.pause(rnd.choice([0, 0, .01, .3, 1.1, 2.5]))
    guest.wait()


# --- the power cuts

def read_log(file):
    data, at, result = file.read_bytes(), 0, []
    while at < len(data):
        begin, end, offset, length, kind, _ = struct.unpack_from('<4Q2I', data, at)
        at += 40
        result.append((begin, end, kind, offset, length, data[at:at + length] if kind == WRITE else None))
        at += length if kind == WRITE else 0
    return sorted(result, key=lambda x: x[1])


def cut(base, log, when, chance, rnd):
    """The file after a power cut. With a chance of 1 only the process died: all that it had done is there."""
    barrier = max((begin for begin, end, kind, *_ in log if kind == BARRIER and end <= when), default=0)
    image, size = bytearray(base), len(base)
    for begin, end, kind, offset, length, data in log:
        if begin > when or kind == BARRIER:
            continue
        there = lambda: end <= barrier or (chance == 1 and end <= when) or rnd.random() < chance
        if kind == SIZE:
            if there():
                image = image[:offset] + bytes(max(0, offset - len(image)))
            continue
        for part in range(0, length, K):
            n = min(K, length - part, len(image) - offset - part)
            if n > 0 and there():
                image[offset + part:offset + part + n] = data[part:part + n] if kind == WRITE else bytes(n)
    return image


def read_content(image, size):
    places, block_size = read_vhdx(image)
    content = bytearray(size)
    for block, offset in places.items():
        content[block * block_size:(block + 1) * block_size] = image[offset:offset + block_size]
    return content[:size]


def check(image, allowed, megabytes, folder):
    content = read_content(image, megabytes * MB)
    for n in range(megabytes * 256):
        part, want = content[n * K:n * K + K], allowed.get(n, {0})
        assert part[0] in want and part == bytes([part[0]]) * K, f'{n * K}: found {part[:4].hex()}, expected one of {sorted(want)}'
    file = folder / 'cut.vhdx'
    file.write_bytes(image)
    for name, command in (('read-only', None), ('repaired', ['check', '-q', '-r', 'all', '-f', 'vhdx', file])):
        for command in filter(None, (command, ['convert', '-f', 'vhdx', '-O', 'raw', file, folder / 'cut.raw'])):
            done = subprocess.run([qemu / 'qemu-img', *command], capture_output=True, text=True)
            assert done.returncode == 0, f'{name}: {done.stderr.strip()[-300:]}'
        assert (folder / 'cut.raw').read_bytes() == content, f'{name}: QEMU reads something else than the own reader'


def run(seed, folder, library, start):
    rnd, disk, log_file = random.Random(seed), folder / 'disk.vhdx', folder / 'log'
    if start:
        shutil.copy(start, disk)
        megabytes = json.loads(subprocess.run([qemu / 'qemu-img', 'info', '--output=json', disk], check=True, capture_output=True).stdout)['virtual-size'] // MB
    else:
        megabytes = rnd.choice([32, 32, 96])
        subprocess.run([qemu / 'qemu-img', 'create', '-q', '-f', 'vhdx', '-o', f'block_size={rnd.choice([1, 1, 2, 32])}M', disk, f'{megabytes}M'], check=True)
    base, clean, bad = disk.read_bytes(), rnd.random() < .5, 0
    before = read_content(base, megabytes * MB)
    guest = Guest(disk, log_file, library, rnd.randrange(3, 160) if seed % 3 == 2 else None)
    work(guest, rnd, megabytes)
    guest.end(clean)
    log = read_log(log_file)
    for _, when, _, kind, *_ in [x for x in log if x[2] == FAILED]:
        guest.flushes = [(sent, done) for sent, done in guest.flushes if done < when or sent > when and kind != BARRIER] # they may have failed
    log = [x for x in log if x[2] != FAILED]
    if clean and not guest.fail:
        assert all(base_guid == bytes(16) for base_guid in (disk.read_bytes()[at + 48:at + 64] for at in (65536, 131072))), 'the log is not empty after a clean end'
    near = [n for n, x in enumerate(log) if x[2] == BARRIER or x[3] in (MB, MB + MB // 2)] # barriers and entries of the log
    for n in range(40): # the first is the file as it is
        when, chance = now(), 1
        if n:
            chance, where = rnd.choice([0, .3, .7, .95, 1]), rnd.random()
            if (n == 1 or where < .1) and guest.pauses: # QEMU is killed after a pause
                when, chance = rnd.choice(guest.pauses)[1], 1
            elif where < .4 and guest.flushes: # the guest has just heard that all is safe
                when = rnd.choice(guest.flushes)[1]
            else:
                at = min(max(rnd.choice(near) + rnd.randrange(-2, 3), 0), len(log) - 1) if where < .8 else rnd.randrange(len(log))
                when = log[at][1] + rnd.choice([0, 1])
        try:
            check(cut(base, log, when, chance, rnd) if n else bytearray(disk.read_bytes()), guest.allowed(when, before, chance == 1), megabytes, folder)
        except AssertionError as problem:
            bad += 1
            print(f'  seed {seed}, power cut {n}, chance {chance}: {problem}')
    print(f'seed {seed}: {len(guest.writes)} writes, {len(guest.flushes)} flushes, {sum(x[2] == BARRIER for x in log)} barriers, {sum(x[2] == HOLE for x in log)} holes, {"one failure, " if guest.fail else ""}'
          f'{"clean end" if clean else "killed"}: {f"{bad} of 40 power cuts BAD" if bad else "ok"}', flush=True)
    return bad


def main():
    count, first = (int(x) for x in (sys.argv[1:3] + ['20', '1'][len(sys.argv) - 1:])[:2])
    subprocess.run(['ninja', '-C', qemu, '--quiet', 'qemu-io', 'qemu-img'], check=True)
    folder = pathlib.Path(tempfile.mkdtemp(prefix='wvm-vhdx.'))
    try:
        library = folder / 'log.dylib'
        subprocess.run(['clang', '-O2', '-Wall', '-dynamiclib', '-o', library, root / 'tools/test-vhdx.c'], check=True)
        bad = sum(run(seed, folder, library, sys.argv[3] if len(sys.argv) > 3 else None) for seed in range(first, first + count))
    finally:
        shutil.rmtree(folder)
    sys.exit(f'{bad} power cuts BAD' if bad else None)


main()
