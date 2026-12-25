#!/usr/bin/env python3
"""test-hot-loops.py ENGINE-RUN IMAGE [NAME=VALUE ...] : hot user loops while another CPU takes their pages away, see x86/kernel/hot.c.

The settings go to the engine. A loop only says something if tier 2 took it and used what the loop is there for, so that is checked in the engine's statistics.
Three parts of tier 2 are off unless their switch is 0, because these loops go wrong with them: LC_HVDBT_T2_NO_STK_PROMO=0, LC_HVDBT_T2_NO_IV_FOLD=0 and
LC_HVDBT_T2_NO_LICM=0 show it.
"""
import os, re, subprocess, sys

# What each loop, by its number, must have used. In brackets: only while that switch is 0.
LOOPS = ('stack64 promoted stk_promo[STK_PROMO]', 'stack32 promoted stk_promo[STK_PROMO]', 'array64 promoted iv_fold[IV_FOLD]', 'array32 promoted iv_fold[IV_FOLD]',
         'twoarrays promoted', 'copyymm promoted', 'ymm4 res_ymm', 'ymm8 wide_ymm', 'x87 x87_res', 'x87_32 x87_res', 'invariant64 licm_ptr[LICM]', 'invariant32 licm_ptr[LICM]',
         'constant licm_ad[LICM]', 'call64 inline', 'call32 inline', 'callptr ic_direct', 'calllocal', 'twopages', 'carry promoted', 'othersslot promoted', 'fork')
engine, image, settings = sys.argv[1], sys.argv[2], dict(a.split('=', 1) for a in sys.argv[3:])
failed = 0
for number, line in enumerate(LOOPS):
    name, *features = line.split()
    env = dict(os.environ, ENGINE_FAST_FLAGS='1', ENGINE_AVX='1', ENGINE_ALARM='60', ENGINE_TEST=str(number), LC_HVDBT_NO_AOT='1', LC_HVDBT_T2_LOG='1', LC_HVDBT_T2_STATS='1')
    if name == 'fork':  # with a small code cache, so that it is cleared all the time
        env.update(ENGINE_CC_BYTES='2000000')
    env.update(settings)
    why = []
    for attempt in range(3):  # whether tier 2 gets to a loop in time depends on the load of the Mac; a wrong result fails at once
        run = subprocess.run([engine, '--smp', '8' if name == 'fork' else '3', image], env=env, capture_output=True, text=True)
        summary = re.search(r'\[hvdbt-t2-summary\](.*)', run.stderr)
        used = dict(re.findall(r'(\w+)=(\d+)', summary[1])) if summary else {}
        if run.returncode or f'loop {name}\n' not in run.stdout:
            why = [l.strip() for l in run.stdout.splitlines() if re.search(r'difference|: [1-9]\d*$|unexpected|fault', l) and 'page faults' not in l and 'moves' not in l] or [f'exit {run.returncode}']
            break
        missing = [f for f in features if used.get(f.split('[')[0], '0') == '0' and not ('[' in f and settings.get('LC_HVDBT_T2_NO_' + f.split('[')[1][:-1]) != '0')]
        why = ['did not use ' + ', '.join(f.split('[')[0] for f in missing)] if missing else []
        if not why:
            break
    print(('FAIL  ' + name + ': ' + '; '.join(why[:3])) if why else 'pass  ' + name, flush=True)
    failed += bool(why)
sys.exit(failed != 0)
