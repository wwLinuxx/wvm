#!/usr/bin/env python3
"""why.py SOCKET FOLDER : what does a VM wait for that does not go on? Reads only; the VM is not changed.

Saves the state of the CPUs, their interrupt controllers, the disks and the SATA controller in FOLDER, twice, three seconds apart, and prints
what stands out: a disk command that QEMU never finished, a finished one whose interrupt Windows did not get, an interrupt that no CPU takes,
CPUs of Windows 11 (build 26200) that wait for each other in KeIpiGenericCall. The registers are QEMU's copy and can be older than the truth;
the memory is what the CPUs see."""
import os, re, socket, sys, time

s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
out = sys.argv[2]
os.makedirs(out, exist_ok=True)


def ask(line=None):
    if line:
        s.sendall((line + '\n').encode())
    s.settimeout(3)
    answer = b''
    while not answer.endswith(b'(qemu) '):
        try:
            chunk = s.recv(65536)
        except socket.timeout:
            break
        if not chunk:
            break
        answer += chunk
    return answer.decode('latin1').replace('\r', '').partition('\n')[2].rpartition('\n')[0]


ask()
cpus = len(re.findall(r'CPU #\d+', ask('info cpus')))
sata = re.search(r'SATA controller.*?BAR5: 32 bit memory at (0x[0-9a-f]+)', ask('info pci'), re.S | re.I)
base = int(sata[1], 16) if sata and sata[1] != '0xffffffff' else None


def words(at, count):  # 32-bit words of the memory of the PC
    return [int(w, 16) for w in re.findall(r'(0x[0-9a-f]{8})(?!:)\b', re.sub(r'^\S+:', '', ask(f'xp /{count}wx {at:#x}'), flags=re.M))]


def look(n):
    seen = []
    with open(f'{out}/{n}.txt', 'w') as f:
        for line in ['info status', 'info registers -a', 'info pic', 'info irq', 'info blockstats', 'info block', 'info usernet'] + \
                    [f'info lapic {i}' for i in range(cpus)]:
            answer = ask(line)
            f.write(f'=== {line}\n{answer}\n')
            if line.startswith('info lapic'):
                for name in ('ISR', 'IRR'):
                    found = re.search(rf'^{name}\s+(.*)$', answer, re.M)
                    if found and found[1].strip() not in ('', '(none)'):
                        seen.append(f'CPU {line.split()[-1]} {name}: {found[1].strip()}')
        if base:
            hba = words(base, 4)
            f.write(f'=== SATA controller at {base:#x}: CAP GHC IS PI {[hex(w) for w in hba]}\n')
            if len(hba) == 4 and hba[2]:
                seen.append(f'SATA controller: interrupt pending on ports {hba[2]:#x}')
            for port in range(6):
                p = words(base + 0x100 + port * 0x80, 16)
                if len(p) < 16 or not p[10] & 15:  # SSTS: nothing connected
                    continue
                names = dict(IS=p[4], IE=p[5], CMD=p[6], TFD=p[8], SSTS=p[10], SERR=p[12], SACT=p[13], CI=p[14])
                f.write(f'port {port}: ' + ' '.join(f'{k}={v:#x}' for k, v in names.items()) + '\n')
                if names['CI'] | names['SACT']:
                    seen.append(f'SATA port {port}: open commands CI={names["CI"]:#x} SACT={names["SACT"]:#x}')
                if names['IS'] & names['IE']:
                    seen.append(f'SATA port {port}: finished, but Windows has not taken the interrupt (IS={names["IS"]:#x} IE={names["IE"]:#x})')
    return seen


def quads(cpu, at, count=1, size='g'):  # memory at an address of the kernel; [] when there is none
    if not at:
        return []
    ask(f'cpu {cpu}')
    return [int(w, 16) for w in re.findall(r'0x[0-9a-f]+', re.sub(r'^\S+:', '', ask(f'x /{count}{size}x {at:#x}'), flags=re.M))]


def windows(n):
    seen = []
    with open(f'{out}/{n}.txt', 'a') as f:
        for cpu, text in enumerate(re.split(r'^CPU#\d+', ask('info registers -a'), flags=re.M)[1:]):
            reg = {k.strip(): int(v, 16) for k, v in re.findall(r'\b(R[A-Z0-9]{1,2} ?)=([0-9a-f]{16})', text)}
            gs = re.search(r'^GS =\S+ ([0-9a-f]{16})', text, re.M)
            gs = int(gs[1], 16) if gs else 0
            if gs < 0xffff800000000000:
                continue  # not in the kernel, or not Windows
            prcb, stack = (quads(cpu, gs + 0x20) or [0])[0], (quads(cpu, gs + 0x9158) or [0])[0]
            request = (quads(cpu, prcb + 0x9ac0) or [0])[0] if prcb else 0
            frames = quads(cpu, stack - 0x280, 80) if stack else []
            f.write(f'=== Windows on CPU {cpu}: GS {gs:#x} PRCB {prcb:#x} IPI request {request:#x} interrupt stack {stack:#x}\n' +
                    '\n'.join(' '.join(f'{q:016x}' for q in frames[i:i + 4]) for i in range(0, len(frames), 4)) + '\n')
            if request:
                seen.append(f'CPU {cpu}: a request of another CPU not taken yet ({request:#x})')
            if reg.get('RCX') == 0x10008:
                left = quads(cpu, reg.get('R9', 0), 1, 'w')
                seen.append(f'CPU {cpu} waits for other CPUs; the counter at its R9 {reg.get("R9", 0):#x} is {left[0] if left else "unreadable"}')
                for name in ('R9', 'RDI'):  # through the page tables of the VM: to compare with the frame that the engine uses
                    if reg.get(name, 0) >> 47:
                        f.write(f'{name} {reg[name]:#x}: {ask(f"gva2gpa {reg[name]:#x}")} ' + ' '.join(f'{w:#x}' for w in quads(cpu, reg[name], 4, 'w')) + '\n')
    return seen


def clock():  # KUSER_SHARED_DATA.InterruptTime, in 100 ns since Windows started; only a running Windows moves it on
    for cpu in range(ask('info cpus').count('CPU #')):
        now = quads(cpu, 0xfffff78000000008)
        if now and 0 < now[0] < 1 << 56:
            return now[0] / 1e7


first, before = look(1) + windows(1), clock()
time.sleep(3)
second, after = look(2) + windows(2), clock()
if before is None or after is None:
    state = "Windows' clock cannot be read"
elif after - before > 1:
    state = f"Windows is alive: its clock went on from {before:.1f} to {after:.1f} s. Below, ISR and IRR are QEMU's copy and may be old"
else:
    state = f"Windows' clock stands still at {after:.1f} s"
lasting = [line for line in second if line in first]
report = '\n'.join([state, 'The same after three seconds:'] + (lasting or ['nothing stands out']) + ['Only once:'] +
                   sorted(set(first) ^ set(second)))
open(f'{out}/summary.txt', 'w').write(report + '\n')
print(report)
