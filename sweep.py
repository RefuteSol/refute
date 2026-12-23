#!/usr/bin/env python3
"""sweep.py [BUDGET] [FILTER]: take one check out of the program at a time, search for a sequence that breaks a promise, and replay it on the
original program. The first step that the original rejects shows what the check was for. Results in out/results.json."""
import json, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
import build
BUDGET = sys.argv[1] if len(sys.argv) > 1 else '8000'
ONLY = sys.argv[2] if len(sys.argv) > 2 else ''
SEEDS = os.environ.get('SEEDS', '1 2').split()

def sites():
    out = []
    for m in ('Percolator.Governance.Impl.GovDsl', 'Percolator.GovernanceModule'):
        text = open(f'{build.PROJECT}/{m.replace(".", "/")}.lean').read(); where = '?'
        pos = 0
        for line in text.splitlines(keepends=True):
            d = re.match(r'(?:@\[inline\] )?def (\w+)', line)
            if d: where = d[1]
            c = re.match(r'(.*?)(Query\.check|Scalar\.require|SolanaM\.require) (.+?) ((?:G?Err)\.\w+)(\)?)\s*$', line)
            if c:
                new = f'{c[1]}{c[2]} true {c[4]}{c[5]}\n'
                out.append((m, where, line.strip(), text[:pos] + new + text[pos + len(line):], c[4]))
            else:
                c = re.match(r'\s+AccountView\.requireNonDup (\w+) GErr\.aliased\s*$', line)
                if c: out.append((m, where, line.strip(), text[:pos] + text[pos + len(line):], 'GErr.aliased'))
            pos += len(line)
    return out

def one(job):
    i, (m, where, line, text, err) = job
    d = f'{build.OUT}/m{i}'; r = dict(n=i, place=where, check=line, error=err)
    try: exe = build.exe(d, {m: text})
    except RuntimeError as e: return dict(r, result='does not compile', detail=str(e)[:300])
    for seed in SEEDS:
        p = subprocess.run([exe, BUDGET, seed], capture_output=True, text=True, timeout=900)
        r['output'] = p.stdout.strip() or p.stderr[:300]
        if p.stdout.startswith('BROKEN'):
            open(d + '/trace', 'w').write(p.stdout)
            q = subprocess.run([ORIGINAL, 'replay', d + '/trace'], capture_output=True, text=True)
            r.update(result='broken', promise=p.stdout.split('\n')[0][8:], original=q.stdout.strip()); break
    else: r['result'] = 'nothing found' if p.returncode == 0 else 'crashed'
    subprocess.run(f'rm -f {d}/break {d}/*.o {d}/*.c', shell=True)
    return r

if __name__ == '__main__':
    ORIGINAL = build.exe(build.OUT + '/original')
    jobs = [(i, s) for i, s in enumerate(sites()) if (str(i) in ONLY[2:].split(',') if ONLY.startswith('n=') else re.search(ONLY, s[0] + ' ' + s[1] + ' ' + s[2]))]
    print(len(jobs), 'checks', flush=True); done = []
    if os.environ.get('KEEP'): done = json.load(open(build.OUT + '/results.json')); have = {r['n'] for r in done}; jobs = [j for j in jobs if j[0] not in have]
    with ThreadPoolExecutor(2) as x:
        for r in x.map(one, jobs):
            done.append(r); json.dump(done, open(build.OUT + '/results.json', 'w'), indent=1)
            print(r['n'], r['place'], '|', r['check'][:90], '=>', r['result'], '|', r.get('promise', ''), '|', r.get('original', ''), flush=True)
