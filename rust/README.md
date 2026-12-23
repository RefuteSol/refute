# Toward Rust: running the search on compiled bytecode

Refute runs programs written in Lean. Most Solana programs are written in Rust. Both
compile to the same thing — Solana sBPF v3 bytecode — and lean-svm ships a verified
machine that runs it. So the bridge to Rust is to make Refute's search drive a compiled
`.so` instead of a Lean `dispatch`.

This folder is that per-step executor, built and verified against real compiled bytecode.

- `replay.py` — compile a program entrypoint to a genuine sBPF `.so` (ELF64, `e_machine`
  = `0xf7`, EM_BPF) and run it against one serialized input through the verified machine
  (`certify --check-input` → `ReplaySpills.replay`), returning the program's exit code.
  Codes use the same `N<<32` scheme as the rest of Refute: `0` accept, `4<<32`
  `invalidAccountData`, `7<<32` `incorrectProgramId`, and so on.
- `solana_input.py` — build the serialized Solana input region the machine reads
  (accounts, instruction data, program owner), including the 8-byte duplicate-account
  stub. Verified byte-for-byte against lean-svm's own replay fixtures.
- `demo.py` — the single-step guard check, composed end to end.
- `trace.py` — a multi-instruction runner: it threads account state between steps, so a
  whole transaction sequence runs on the bytecode, not just one instruction.
- `patch_leansvm.py` — adds the account-region dump the multi-step runner needs (below).

## The demo

It compiles a pubkey-equality guard (`Examples.HelperWalkReplay.pubkeyEqShapeEntrypoint`)
— the same check class as a vault-binding check — to a real `.so`, then runs two
transactions through the compiled bytecode:

    guard holds    (ix key == account key)  -> return code 0
    guard removed  (ix key != account key)  -> return code 17179869184  (= 4<<32 = invalidAccountData)

The guard-violating input is exactly what the search produces after removing-and-testing
that check. The compiled bytecode rejects it at that check, with the removed check's error
code — the "replay on the original" step, now on real sBPF rather than the Lean model.

## Run it

Needs Lean 4.36.0 and a checkout of percolator-lean (same as the rest of Refute). Build
the example module once, then run the demo:

    cd percolator-lean/.lake/packages/lean-svm && lake build Examples.HelperWalkReplay && cd -
    export PROJECT=/path/to/percolator-lean LEAN_BIN=/path/to/lean/bin
    python3 rust/demo.py

## Multi-step traces

A single instruction is one `replay` call. A whole transaction sequence needs account
state to carry from one step to the next. `Output.finalMem` already holds the mutated
accounts after a step (see `ReplaySpills.replay_sound`: `finalMem` agrees above
`ACC_MEM_LO`), so `patch_leansvm.py` adds one optional argument to `--check-input` — a
path the CLI writes that region to. `trace.py` runs an instruction, reads the accounts
back out of that region, rebuilds the next instruction's input, and repeats.

Verified with the Counter program, incremented three times:

    99 -> 100 -> 101 -> 102

each step a separate run of the compiled `.so`, the value carried through the dumped
region. Build it with:

    python3 rust/patch_leansvm.py
    cd percolator-lean/.lake/packages/lean-svm && lake build lean-svm && cd -
    python3 rust/trace.py

## What is and isn't done

Done and verified: the per-step sBPF executor and multi-step state threading. Account set
→ input bytes → compiled bytecode → return code, with account state carried across steps,
is the exact loop the search runs — now on bytecode.

Not yet:

- **Removing a check in a Rust program with no Lean source.** Compile a known-vulnerable
  build against a patched build (two `.so`) and diff, or NOP the guard in the bytecode.
- **A Rust → sBPF frontend.** The one real gap. Solana's `platform-tools` is not reachable
  from the build environment. Once a Rust-compiled `.so` can be obtained, `replay.py` runs
  it unchanged.

Nothing here found a bug. This is the execution path that lets the search reach Rust once a
Rust-compiled program is in hand.
