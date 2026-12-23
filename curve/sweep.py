#!/usr/bin/env python3
"""sweep.py [BUDGET] [FILTER]: take one check out of the program at a time, search for a sequence that breaks a promise, and replay it on the
original program. The first step that the original rejects shows what the check was for. Results in out/results.json."""
import json, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
import build
BUDGET = sys.argv[1] if len(sys.argv) > 1 else '8000'
ONLY = sys.argv[2] if len(sys.argv) > 2 else ''
SEEDS = os.environ.get('SEEDS', '1 2').split()

def split(cond):
    """The parts of a condition a && b && c."""
    out, depth, cur = [], 0, ''
    k = 0
    while k < len(cond):
        if cond[k] in '([': depth += 1
        if cond[k] in ')]': depth -= 1
        if depth == 0 and cond.startswith(' && ', k): out.append(cur); cur = ''; k += 4; continue
        cur += cond[k]; k += 1
    return out + [cur]
def sites():
    text = build.curve(); out = []; pos = 0; where = '?'
    for line in text.splitlines(keepends=True):
        def put(new, what, err): out.append(('Curve', where, what, text[:pos] + new + text[pos + len(line):], err))
        d = re.search(r'def (\w+)', line)
        if d: where = d[1]
        c = re.match(r'(\s+SolanaM\.require )(.+) (Err\.\w+)\s*$', line)
        if c:
            cond = c[2]; whole = cond.startswith('(') and split(cond[1:-1]); parts = whole if whole and len(whole) > 1 else [cond]
            for n in range(len(parts)):
                left = parts[:n] + parts[n+1:]
                put(f"{c[1]}{'(' + ' && '.join(left) + ')' if left else 'true'} {c[3]}\n", parts[n].strip(), c[3])
        if re.match(r'\s+check(TokenOr2022|System)Prog \w+\s*$', line): put('', line.strip(), 'Err.incorrectProgramId')
        pos += len(line)
    return out

def one(job):
    i, (m, where, line, text, err) = job
    d = f'{build.OUT}/m{i}'; r = dict(n=i, place=where, check=line, error=err)
    try: exe = build.exe(d, {m: text})
    except RuntimeError as e: return dict(r, result='does not compile', detail=str(e)[:300])
    for seed in SEEDS:
        p = subprocess.run([exe, BUDGET, seed, '8'], capture_output=True, text=True, timeout=3000)
        r['output'] = p.stdout.strip() or p.stderr[:300]; r.setdefault('runs', []).append([int(seed)] + [int(x) for x in re.search(r'(\d+) transactions tried, (?:\d+ accepted, )?(\d+) states, (\d+) ms', r['output']).groups()])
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
    first = [int(x) for x in os.environ.get('FIRST', '').split()]; jobs.sort(key=lambda j: first.index(j[0]) if j[0] in first else 99)
    with ThreadPoolExecutor(2) as x:
        for r in x.map(one, jobs):
            done.append(r); json.dump(done, open(build.OUT + '/results.json', 'w'), indent=1)
            print(r['n'], r['place'], '|', r['check'][:90], '=>', r['result'], '|', r.get('promise', ''), '|', r.get('original', ''), flush=True)
