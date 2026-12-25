#!/usr/bin/env python3
"""webgl.py : compares what webgl.html sent from each browser with what Chrome sent with WARP."""
import glob, json, os, sys

R = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../.build/test-vm/results')
got = {}
for path in sorted(glob.glob(R + '/browser-*-*.txt')):
    got[os.path.basename(path).split('-')[1]] = json.load(open(path))
if 'warp' not in got:
    sys.exit('nothing from WARP')
warp, bad = got.pop('warp'), 0
print('warp:', warp['card'], warp.get('fps'), 'fps')
for name, r in got.items():
    print(f"{name}: {r['card']}, {r.get('fps')} fps")
    for kind, a in warp.items():
        if kind in ('card', 'fps'):
            continue
        b = r.get(kind)
        if isinstance(a, str) or isinstance(b, str) or b is None or len(a) != len(b):
            if a != b:
                bad += 1
                print(f'  WRONG {kind}: {b if isinstance(b, str) else "a picture"}, WARP: {a if isinstance(a, str) else "a picture"}')
            continue
        wrong = [i for i in range(len(a)) if abs(a[i] - b[i]) > 5]
        if len(wrong) > len(a) * .02:  # edges may differ
            bad += 1
            print(f'  WRONG {kind}: {len(wrong)} of {len(a)}, first at {wrong[0]}: {b[wrong[0]]} not {a[wrong[0]]}')
print('WebGL:', 'all the same' if not bad else f'{bad} differ')
sys.exit(bool(bad))
