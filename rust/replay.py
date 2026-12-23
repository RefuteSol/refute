#!/usr/bin/env python3
"""replay.py: run a compiled Solana sBPF program against one serialized input and
return its program return code. This is the per-step executor the search calls when
the program under test is bytecode -- compiled Lean today, compiled Rust once a
Rust->sBPF toolchain is available -- instead of a Lean `dispatch`.

It drives lean-svm's `certify ... --check-input`, which loads the .so, runs it through
the verified V3 machine via ReplaySpills.replay, and prints the return code. Codes use
the same N<<32 scheme as the rest of Refute:
  0            accept
  4<<32        Err.invalidAccountData   (e.g. a pubkeyEq / vault-binding guard tripping)
  7<<32        Err.incorrectProgramId   (a token-program guard tripping)
  ...
A machine rejection ("input replay rejected ...") is returned as None.

Env (same convention as build.py):
  PROJECT   checkout of percolator-lean (default: ./percolator-lean)
  LEAN_BIN  lean toolchain bin dir      (default: lean/bin)
"""
import os, re, subprocess, sys

PROJECT  = os.path.abspath(os.environ.get("PROJECT", "percolator-lean"))
LEAN_BIN = os.path.abspath(os.environ.get("LEAN_BIN", "lean/bin"))
SVM      = PROJECT + "/.lake/packages/lean-svm"
LSVM     = SVM + "/.lake/build/bin/lean-svm"

def _env():
    e = dict(os.environ)
    e["PATH"] = LEAN_BIN + ":" + e.get("PATH", "")
    return e

def build(module, decl, out_so):
    """Compile one program entrypoint to a real sBPF v3 ELF64 .so (EM_BPF)."""
    subprocess.run([LSVM, "build", module, decl, "-o", os.path.abspath(out_so), "--certify"],
                   cwd=SVM, env=_env(), check=True, capture_output=True, text=True)
    return out_so

def replay(module, decl, so, input_path, steps=1000):
    """Run the .so against the serialized input region. Returns the int return code,
    or None if the machine rejected the input (ABI / bounds / trap / step limit)."""
    p = subprocess.run([LSVM, "certify", module, decl, "--check-input",
                        os.path.abspath(so), os.path.abspath(input_path), str(steps)],
                       cwd=SVM, env=_env(), capture_output=True, text=True)
    m = re.search(r"Program return code = (\d+)\.", p.stdout)
    if m:
        return int(m.group(1))
    if "input replay rejected" in (p.stdout + p.stderr):
        return None
    raise RuntimeError((p.stdout + p.stderr)[:400])

if __name__ == "__main__":
    mod, decl, so, inp = sys.argv[1:5]
    steps = int(sys.argv[5]) if len(sys.argv) > 5 else 1000
    print(replay(mod, decl, so, inp, steps))
