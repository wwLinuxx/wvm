#!/usr/bin/env python3
"""serial.py SOCKET COMMAND [SECONDS] : runs COMMAND with sudo in the shell on the serial console of a live system, and prints its output."""
import base64, re, socket, sys, time

path, command = sys.argv[1:3]
limit = float(sys.argv[3] if len(sys.argv) > 3 else 600)
s = socket.socket(socket.AF_UNIX)
s.connect(path)
s.settimeout(1)
mark = f'mark{time.time_ns()}'
text = base64.b64encode(command.encode()).decode()


def answer(text, seconds):
    s.sendall(text)
    got, end = b'', time.time() + seconds
    while time.time() < end:
        try:
            got += s.recv(65536)
        except socket.timeout:
            pass
    return got


if b'login:' in answer(b'\x03\n', 2) and b'assword' in answer(b'ubuntu\n', 2):  # the user of Ubuntu's live system; its password is empty
    answer(b'\n', 2)
s.sendall(b' stty -echo; f=$(mktemp)\n')
for i in range(0, len(text), 900):  # a terminal takes at most 4096 characters in one line
    s.sendall(f' printf %s {text[i:i + 900]} >> $f\n'.encode())
    time.sleep(.1)
s.sendall(f' echo; echo {mark[:4]}""{mark[4:]}; base64 -d $f | sudo -n sh; echo {mark[:4]}""{mark[4:]} $?; rm $f; stty echo\n'.encode())
got, begin = b'', time.time()
while time.time() - begin < (limit if mark.encode() in got else 5):  # no shell there yet: no mark
    try:
        got += s.recv(65536)
    except socket.timeout:
        pass
    if found := re.search(mark.encode() + rb'\r?\n(.*?)' + mark.encode() + rb' (\d+)', got, re.S):
        sys.stdout.buffer.write(found[1].replace(b'\r\n', b'\n'))
        sys.exit(int(found[2]))
sys.exit('no answer on the serial console')
