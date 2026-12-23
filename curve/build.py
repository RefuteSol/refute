#!/usr/bin/env python3
"""build.py: compile lean-svm's machine to one library, once. build.exe(...) links a program (changed or not) with the search."""
import os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.environ.get('PROJECT', 'percolator-lean')
TOOLS = os.environ.get('LEAN_BIN', 'lean/bin')
RIPSOLVE = os.environ.get('RIPSOLVE', 'ripsolve')
SVM = PROJECT + '/.lake/packages/lean-svm'
PROJECT, TOOLS, RIPSOLVE = map(os.path.abspath, (PROJECT, TOOLS, RIPSOLVE)); SVM = PROJECT + '/.lake/packages/lean-svm'
OUT = HERE + '/out'
PATHS = [SVM + '/.lake/build/lib/lean', PROJECT + '/.lake/build/lib/lean']

def run(*a, cwd=None, path=()):
    r = subprocess.run(a, cwd=cwd, env=dict(os.environ, LEAN_PATH=':'.join([*path, *PATHS])), capture_output=True, text=True)
    if r.returncode: raise RuntimeError((r.stdout + r.stderr)[:3000])
    return r.stdout
def cc(c, o, opt='-O2'): run(TOOLS + '/leanc', '-c', opt, '-o', o, c)

def closure(roots, base, prefix):
    seen, ahead = [], list(roots)
    while ahead:
        m = ahead.pop()
        if m in seen or not m.startswith(prefix): continue
        seen.append(m)
        ahead += re.findall(r'^(?:public )?import (\S+)', open(f'{base}/{m.replace(".", "/")}.lean').read(), re.M)
    return seen

def machine():
    os.makedirs(OUT, exist_ok=True)
    lib = OUT + '/libmachine.a'
    if os.path.exists(lib): return lib
    mods = closure(['LeanSVM.Svm.Decl', 'LeanSVM.Token2022', 'LeanSVM.Verify.CryptoPda'], SVM, 'LeanSVM')
    ir = lambda m: f'{SVM}/.lake/build/ir/{m.replace(".", "/")}.c'
    def one(m):
        o = f'{OUT}/{m}.o'
        if not os.path.exists(o): cc(ir(m), o, '-O2' if m in ('LeanSVM.Runtime',) else '-O1')
        return o
    with ThreadPoolExecutor(2) as x: objs = list(x.map(one, [m for m in mods if m != 'LeanSVM.Runtime']))
    # byte writes through a map, from ripsolve (Apache 2.0): lean/native/Mem.lean and mem.c
    r = open(ir('LeanSVM.Runtime')).read()
    name = re.search(r'LEAN_EXPORT lean_object\* (\w*writeU8)\(lean_object\*[^;]*\{', r)[1]
    r = re.sub(r'(LEAN_EXPORT lean_object\* )' + name + r'(\([^;]*?\)\{)', r'\1' + name + r'_plain\2', r, count=1)
    r = r.replace('#include <lean/lean.h>', '#include <lean/lean.h>\nlean_object* ripsolve_writeU8(lean_object*, uint64_t, uint8_t);', 1)
    r += f'\nLEAN_EXPORT lean_object* {name}(lean_object* s, uint64_t a, uint8_t v){{ return ripsolve_writeU8(s, a, v); }}\n'
    open(OUT + '/Runtime.c', 'w').write(r); cc(OUT + '/Runtime.c', OUT + '/Runtime.o')
    cc(RIPSOLVE + '/lean/native/mem.c', OUT + '/memc.o')
    run(TOOLS + '/llvm-ar' if os.path.exists(TOOLS + '/llvm-ar') else 'ar', 'rcs', lib, *objs, *[f'{OUT}/{f}.o' for f in ('Runtime', 'memc')])
    return lib
def curve():
    """The bonding curve from lean-svm, without the proofs about it."""
    text = open(SVM + '/Examples/BondingCurve.lean').read()
    text = text[:text.index('/-! ### Formal Verification Theorems')]
    return text.replace('import LeanSVM\nimport LeanSVM.Verify\n', 'import LeanSVM.CPI\nimport LeanSVM.Math\nimport LeanSVM.Input\n') + '\nend Examples.BondingCurve\n'
SOURCE = lambda m: f'{HERE}/{m}.lean' if os.path.exists(f'{HERE}/{m}.lean') else f'{os.path.dirname(HERE)}/lean/{m}.lean'
def exe(where, changed={}):
    """The search for a program in which the texts of some modules are changed: {module: text}. Returns the path of the executable."""
    lib = machine(); os.makedirs(where, exist_ok=True); objs = []; dirty = False
    open(f'{where}/Curve.lean', 'w').write(changed.get('Curve') or curve())
    run(TOOLS + '/lean', '-j1', '-o', f'{where}/Curve.olean', '-c', f'{where}/Curve.c', 'Curve.lean', cwd=where); cc(f'{where}/Curve.c', f'{where}/Curve.o', '-O1'); objs.append(f'{where}/Curve.o')
    shared = OUT + '/shared'
    def own(m, d):
        run(TOOLS + '/lean', '-j1', '-o', f'{d}/{m}.olean', '-c', f'{d}/{m}.c', f'{m}.lean', path=[where, shared], cwd=os.path.dirname(SOURCE(m)))
        cc(f'{d}/{m}.c', f'{d}/{m}.o', '-O1')
    parts = ('Mem', 'Search', 'Svm', 'World')
    os.makedirs(shared, exist_ok=True)
    text = ''.join(open(SOURCE(m)).read() for m in parts)
    if not os.path.exists(shared + '/text') or open(shared + '/text').read() != text:
        for m in parts: own(m, shared)
        open(shared + '/text', 'w').write(text)
    own('Main', where)
    objs += [f'{shared}/{m}.o' for m in parts] + [where + '/Main.o']
    run(TOOLS + '/leanc', '-o', where + '/break', *objs, lib)
    return where + '/break'

if __name__ == '__main__': print(exe(OUT + '/original'))
