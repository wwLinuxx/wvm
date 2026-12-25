#!/usr/bin/env python3
"""Talk to a running VM through its monitor socket.

monitor.py SOCKET ACTION...   actions run in order:
  hmp:COMMAND     a QEMU monitor command; "info ..." prints its answer
  text:STRING     type a string (US keyboard)
  run:SECONDS     open the Run window of Windows and wait until it is there, up to SECONDS
  shot:FILE.png   save a picture of the screen
  sleep:SECONDS
"""
import os, socket, sys, time

NAMES = {' ': 'spc', '-': 'minus', '=': 'equal', '/': 'slash', '\\': 'backslash', '.': 'dot', ',': 'comma', ';': 'semicolon',
         "'": 'apostrophe', '`': 'grave_accent', '[': 'bracket_left', ']': 'bracket_right', '"': 'shift-apostrophe',
         ':': 'shift-semicolon', '_': 'shift-minus', '+': 'shift-equal', '?': 'shift-slash', '|': 'shift-backslash',
         '&': 'shift-7', '(': 'shift-9', ')': 'shift-0', '*': 'shift-8', '$': 'shift-4', '%': 'shift-5', '!': 'shift-1',
         '@': 'shift-2', '#': 'shift-3', '{': 'shift-bracket_left', '}': 'shift-bracket_right', '>': 'shift-dot',
         '<': 'shift-comma', '~': 'shift-grave_accent'}


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    s = socket.socket(socket.AF_UNIX)
    s.connect(sys.argv[1])

    def command(line, wait):
        if line:
            s.sendall((line + '\n').encode())
        s.settimeout(wait)
        answer = b''
        try:
            while chunk := s.recv(65536):
                answer += chunk
        except socket.timeout:
            pass
        return answer.decode('latin1')

    def corner():
        """Every eighth byte of the lower left of the screen, where the Run window opens."""
        path = sys.argv[1] + '.ppm'
        command(f'screendump "{path}"', .05)
        for _ in range(200):  # QEMU writes the file after it answered
            head = open(path, 'rb').read().split(b'\n', 3) if os.path.exists(path) else []
            if len(head) == 4:
                width, height = map(int, head[1].split())
                if len(head[3]) == width * height * 3:
                    break
            time.sleep(.05)
        else:
            sys.exit(f'no complete picture in {path}')
        os.remove(path)
        return b''.join(head[3][(y * width + 30) * 3:(y * width + 400) * 3:8] for y in range(height - 280, height - 70, 8))

    command('', .3)
    for action in sys.argv[2:]:
        kind, _, value = action.partition(':')
        if kind == 'hmp':
            answer = command(value, .4)
            if value.startswith('info'):
                print(answer.split('\n', 1)[-1])
        elif kind == 'text':
            for c in value:
                key = NAMES.get(c) or ('shift-' + c.lower() if c.isupper() else c)
                command(f'sendkey {key} 40', .07)
        elif kind == 'run':
            before = corner()
            command('sendkey meta_l-r', .05)
            start = time.time()
            while sum(abs(a - b) > 3 for a, b in zip(before, corner())) < len(before) / 2:
                if time.time() - start > float(value):  # it was open already, or something else is wrong: the picture of the text will tell
                    print('no new Run window', file=sys.stderr)
                    break
                time.sleep(.05)
            else:
                print(f'Run window after {time.time() - start:.1f} s', file=sys.stderr)
            time.sleep(.5)
            command('sendkey meta_l-r', .5)  # soon after a start it can open without the focus; this gives it the focus
        elif kind == 'shot':
            if os.path.exists(value):
                os.remove(value)
            command(f'screendump "{value}" -f png', .1)
            for _ in range(200):  # QEMU writes the file after it answered; a PNG is complete when it ends with IEND
                if os.path.exists(value) and open(value, 'rb').read()[-8:-4] == b'IEND':
                    break
                time.sleep(.05)
            else:
                sys.exit(f'no complete picture in {value}')
        elif kind == 'sleep':
            time.sleep(float(value))
        else:
            sys.exit(f'unknown action: {action}')


main()
