#!/usr/bin/env python3
"""patch_leansvm.py: add an optional account-region dump to lean-svm's replay CLI.

The stock `certify ... --check-input <ELF> <input> <steps>` prints the program return
code only. This patch lets you pass a 5th argument -- an output path -- to also write
the mutated account region (Output.finalMem at ACC_MEM_LO) there. That region is itself
a valid input region, so trace.py can read account state back and thread it into the
next step (multi-instruction replay on bytecode).

Idempotent. Run once after checking out percolator-lean, then rebuild lean-svm:
    export PROJECT=/path/to/percolator-lean
    python3 rust/patch_leansvm.py
    cd $PROJECT/.lake/packages/lean-svm && lake build lean-svm
"""
import os, sys

MAIN = os.path.join(os.path.abspath(os.environ.get("PROJECT", "percolator-lean")),
                    ".lake/packages/lean-svm/Main.lean")

EDITS = [
    # 1. accept the 5-argument form of --check-input in the ELF-detection match
    ('| ["--check-input", path, _, _] => pure (none, some path)',
     '| ["--check-input", path, _, _] | ["--check-input", path, _, _, _] => pure (none, some path)'),
    # 2. after replay, write finalMem's account region when a dump path is given
    ('''        if let ["--check-input", _, input, maxSteps] := flags then''',
     '''        if let some (input, maxSteps, dump?) := (match flags with
            | ["--check-input", _, i, m] => some (i, m, none)
            | ["--check-input", _, i, m, d] => some (i, m, some d)
            | _ => none) then'''),
    ('''          IO.println s!"Mono to machine replay passed ({bytes.size} bytes). Program return code = {y.retCode}."''',
     '''          IO.println s!"Mono to machine replay passed ({bytes.size} bytes). Program return code = {y.retCode}."
          if let some dumpPath := dump? then
            let region := ByteArray.mk (Array.ofFn (n := bytes.size)
              fun i => y.finalMem (LeanSVM.ACC_MEM_LO + i.val.toUInt64))
            IO.FS.writeBinFile dumpPath region
            IO.println s!"Wrote final account region ({region.size} bytes) to {dumpPath}."'''),
]

def main():
    src = open(MAIN).read()
    if "Wrote final account region" in src:
        print("already patched:", MAIN); return
    for old, new in EDITS:
        if src.count(old) != 1:
            sys.exit(f"anchor not found exactly once ({src.count(old)}): {old[:50]!r}")
        src = src.replace(old, new)
    open(MAIN, "w").write(src)
    print("patched:", MAIN, "\nnow rebuild: cd $PROJECT/.lake/packages/lean-svm && lake build lean-svm")

if __name__ == "__main__":
    main()
