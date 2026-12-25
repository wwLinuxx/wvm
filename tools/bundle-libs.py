#!/usr/bin/env python3
"""bundle-libs.py RUNTIME : copy the libraries that the programs in RUNTIME take from Homebrew into RUNTIME/lib and point
the programs at them, so that the runtime works on a Mac without Homebrew. Fails when anything still points outside."""
import os, shutil, subprocess, sys

SYSTEM = ('/usr/lib/', '/System/Library/')
runtime = os.path.realpath(sys.argv[1]); lib = os.path.join(runtime, 'lib')

def tool(*command): return subprocess.run(command, check=True, capture_output=True, text=True).stdout
def is_macho(path):
    with open(path, 'rb') as file: return file.read(4) in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe')
def programs():
    for folder, _, names in os.walk(runtime):
        for name in names:
            path = os.path.join(folder, name)
            if not os.path.islink(path) and is_macho(path): yield path
def own_name(path): return (tool('otool', '-D', path).splitlines()[1:] or [''])[0].strip()
def needs(path): return [n for n in (l.split(' (')[0].strip() for l in tool('otool', '-L', path).splitlines()[1:]) if n != own_name(path)]
def rpaths(path):
    lines = tool('otool', '-l', path).splitlines()
    return [lines[i + 2].split('path ')[1].split(' (')[0] for i, l in enumerate(lines) if 'cmd LC_RPATH' in l]
def find(name, user):
    if name.startswith('/'): return name
    for folder in [lib, os.path.dirname(origin.get(user, user))] + [r for r in rpaths(user) if r.startswith('/')]:
        path = os.path.join(folder, os.path.basename(name))
        if os.path.exists(path): return path
    sys.exit(f'not found: {name}, needed by {user}')

origin, todo, done = {}, list(programs()), set()
while todo:
    user = todo.pop()
    if user in done: continue
    done.add(user)
    changes = []
    for name in needs(user):
        if name.startswith(SYSTEM): continue
        source, target = find(name, user), os.path.join(lib, os.path.basename(name))
        if not os.path.exists(target):
            shutil.copyfile(os.path.realpath(source), target); os.chmod(target, 0o755)
            origin[target] = os.path.realpath(source); todo.append(target)
        changes += ['-change', name, '@loader_path/' + os.path.relpath(target, os.path.dirname(user))]
    if user.endswith('.dylib'): changes += ['-id', '@rpath/' + os.path.basename(user)]
    for path in set(rpaths(user)):
        if path.startswith('/'): changes += ['-delete_rpath', path]
    if changes: tool('install_name_tool', *changes, user)

outside = [(p, n) for p in programs() for n in needs(p) + rpaths(p) if n.startswith('/') and not n.startswith(SYSTEM)]
if outside: sys.exit('still outside of the runtime:\n' + '\n'.join(f'  {p}: {n}' for p, n in outside))
newest = max((l.split()[-1] for p in programs() for l in tool('vtool', '-show-build', p).splitlines() if 'minos' in l), key=lambda v: [int(x) for x in v.split('.')])
# licences of the copied libraries, from their Homebrew folders
for source in origin.values():
    folder = source.split('/lib/')[0]; name = folder.split('/Cellar/')[1].split('/')[0] if '/Cellar/' in folder else None
    for text in sorted(os.listdir(folder)) if name else []:
        if text.upper().startswith(('COPYING', 'LICENSE', 'LICENCE', 'COPYRIGHT', 'LGPL', 'GPL')) and 'NOTEST' not in text.upper() and os.path.isfile(os.path.join(folder, text)):
            shutil.copyfile(os.path.join(folder, text), os.path.join(runtime, 'licenses', f'{name}-{text}'))
print(f'{len(origin)} libraries copied; needs macOS {newest}')
