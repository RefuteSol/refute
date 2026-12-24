#!/usr/bin/env python3
"""confirm.py: replay an already-found attack on the *compiled* original program and
check that the real sBPF bytecode rejects the attack transaction at exactly the removed
check -- the same pass/fail Refute uses on the Lean model, now on actual bytecode.

The loop:
  1. compile the unmodified original to a certified sBPF .so (replay.build)
  2. `break dumptrace <trace> <dir>` -- the Lean original threads account state across the
     attack's steps and writes each step's serialized input region to <dir>/stepN.input
     (the exact bytes `--check-input` reads). State is threaded by the original, so each
     step's input already encodes the account state as of that point.
  3. run every stepN.input on the .so and collect its return code (replay.replay)
  4. compare the final step's code to the attack's expected error (N<<32)

An attack is CONFIRMED when every step reproduces on the .so and the final step returns the
expected error. It is PARTIAL when the final (removed-check) step returns the expected error
but an earlier setup step is rejected by the replay machine -- which happens when a setup
step needs the machine to *execute* a token-transfer CPI (see README "boundary"). A machine
rejection is not a program return code; it means the verified replay machine declined to run
that input, not that the program accepted the attack.

Usage:
  PROJECT=... LEAN_BIN=... python3 confirm.py <break_exe> <results.json> [n ...]
    break_exe    the lending harness built with the `dumptrace` mode (lending/Main.lean)
    results.json the sweep output (each broken entry has .output with the T-lines + error)
    n            attack ids to check; default: all broken entries

Env: PROJECT, LEAN_BIN (as build.py/replay.py), plus
  MODULE  (default Examples.Lending)  DECL (default Examples.Lending.entrypoint)
  SO      compiled original .so       (default: <cwd>/original.so, built if absent)
  FUEL    replay step budget          (default 300000)
"""
import json, os, re, subprocess, sys, tempfile
import replay

MODULE = os.environ.get("MODULE", "Examples.Lending")
DECL   = os.environ.get("DECL", "Examples.Lending.entrypoint")
SO     = os.path.abspath(os.environ.get("SO", "original.so"))
FUEL   = int(os.environ.get("FUEL", "300000"))

def expected_error(entry):
    """The error code the unmodified original rejects the attack with -- recorded by the
    sweep in the entry's `original` field, e.g. "step 2 is rejected with error 30064771072".
    This is the removed check firing on the program with all checks in place."""
    m = re.search(r"error (\d+)", entry.get("original", ""))
    return int(m.group(1)) if m else None

def dump(break_exe, trace_lines, outdir):
    tf = os.path.join(outdir, "trace.txt")
    open(tf, "w").write("\n".join(trace_lines) + "\n")
    subprocess.run([os.path.abspath(break_exe), "dumptrace", tf, outdir],
                   check=True, capture_output=True, text=True)
    steps = sorted((f for f in os.listdir(outdir) if re.fullmatch(r"step\d+\.input", f)),
                   key=lambda f: int(re.search(r"\d+", f).group()))
    return [os.path.join(outdir, s) for s in steps]

def confirm_one(break_exe, entry):
    trace = [l for l in entry["output"].splitlines() if l.startswith("T ")]
    exp = expected_error(entry)
    with tempfile.TemporaryDirectory() as d:
        inputs = dump(break_exe, trace, d)
        codes = [replay.replay(MODULE, DECL, SO, p, steps=FUEL) for p in inputs]
    final = codes[-1] if codes else None
    clean = all(c is not None for c in codes)
    if clean and final == exp:
        verdict = "CONFIRMED"
    elif final == exp:
        verdict = "PARTIAL (removed-check step matches; a setup step not reproduced)"
    else:
        verdict = "NOT CONFIRMED"
    return verdict, codes, exp

def main(argv):
    break_exe, results = argv[1], argv[2]
    want = set(int(x) for x in argv[3:])
    R = json.load(open(results))
    broken = [r for r in R if isinstance(r, dict) and r.get("result") == "broken"
              and (not want or r.get("n") in want)]
    if not os.path.exists(SO):
        print(f"compiling original -> {SO}"); replay.build(MODULE, DECL, SO)
    ok = 0
    for e in broken:
        verdict, codes, exp = confirm_one(break_exe, e)
        shown = [c if c is not None else "rejected" for c in codes]
        print(f"n={e['n']:<3} {verdict}")
        print(f"      steps={shown} expected_final={exp}")
        ok += verdict == "CONFIRMED"
    print(f"\n{ok}/{len(broken)} confirmed end-to-end on compiled bytecode")

if __name__ == "__main__":
    main(sys.argv)
