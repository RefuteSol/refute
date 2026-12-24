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

## Confirming found attacks on the compiled original

The step above runs *a* program on bytecode. This step closes the loop: take an attack the
search already found on the Lean model and replay it on the **compiled** original, checking
the real sBPF rejects the attack transaction at exactly the removed check — the same pass/fail
Refute applies on the model, now on bytecode.

`confirm.py` does it:

1. compile the unmodified original to a certified `.so` (`replay.build`);
2. `break dumptrace <trace> <dir>` — the Lean original threads account state across the
   attack's steps and writes each step's serialized input region to `stepN.input` (the exact
   bytes `--check-input` reads). Because the original threads the state, each step's input
   already encodes the account state as of that point, so each `.input` is self-contained;
3. run every `stepN.input` on the `.so` (`replay.replay`) and collect the return code;
4. compare the final step's code to the error the original rejects the attack with.

    PROJECT=... LEAN_BIN=... python3 rust/confirm.py out/original/break lending/results.json

### Result on the lending sweep

    n=22  CONFIRMED      steps=[0, 30064771072]              (7<<32 incorrectProgramId)
    n=23  CONFIRMED      steps=[0, 17179869184]              (4<<32 invalidAccountData)
    n=31  PARTIAL        steps=[0, rejected, 77309411328]
    n=38  PARTIAL        steps=[0, rejected, rejected, 30064771072]
    n=39  PARTIAL        steps=[0, rejected, rejected, 17179869184]
    n=35  NOT CONFIRMED  steps=[0, rejected, rejected]

**n=22 and n=23 are confirmed end-to-end on real bytecode**: every step reproduces, and the
compiled program rejects the attack transaction at the exact removed check with the exact
error code the model predicted. Two real multi-instruction lending attacks, checked against
actual compiled Solana bytecode rather than only the model.

### The boundary (why some are PARTIAL)

`certify --check-input` runs the bytecode through lean-svm's *verified* machine. On a step that
rejects at a binding or program-id guard — the check fires before any cross-program call — the
machine reproduces the rejection exactly, so those attacks confirm cleanly.

A step that instead needs the machine to **execute a successful token-transfer CPI** (Mallory
deposits collateral, borrows, repays — the setup for the longer attacks) is declined by the
replay machine under this path: it returns `rejected` ("input replay rejected"), which is the
machine refusing to run that input, not the program accepting the attack. So:

- For n=31/38/39 the **removed-check step itself still returns the exact expected error on
  bytecode** — the exploit is confirmed at the check — but an earlier setup transfer step is
  not reproduced, so the trace is not confirmed end-to-end.
- n=35 removes a check inside a borrow, whose own step needs a transfer CPI, so even the
  removed-check step can't be driven through this path.

This is a property of the `--check-input` replay path's CPI handling, not a disagreement
between the model and the bytecode, and not evidence the attacks are unreal. Driving
transfer-executing steps through replay is the next piece of work; it would lift the PARTIAL
cases to end-to-end.

Nothing here found a new bug. It confirms, on real compiled bytecode, attacks the search
already found on the model — for the cases the replay path can currently run.

## Across the programs

The same `confirm.py` loop was run on every program whose original compiles to a stock `.so`
(classic SPL / System CPIs). The AMM is excluded — it uses the Token-2022 custom handler, not the
machine's `defaultCpiHandler`.

**End-to-end** — every step of the attack reproduces on the compiled `.so`, and the removed check
rejects the final transaction with the exact error. Bounded by the transfer-frame limit below, so
it holds for traces with no coin-lock / deposit / transfer step:

    Lending   n=22, n=23
    Bonding   n=17
    => 3 attacks, 2 programs.

**Removed check confirmed on bytecode** — the exploit step itself returns the exact expected error
on the `.so` (the check fires), even where an earlier setup transfer step isn't reproduced:

    Lending   22, 23, 31, 38, 39
    Bonding   17
    Voting    21, 24, 26, 27, 30, 43, 46, 52, 53, 54, 64
    => 17 attacks, 3 programs.

Lending is reproducible from this folder as-is; bonding and the governance/voting program were
compiled and dumped with the same pipeline (their harnesses carry the same `dumptrace` mode).

### The transfer-frame limit

The two readings differ because the verified `--check-input` replay models each stack-allocation
node at a single static call depth. A step that executes a coin lock / deposit / token transfer
reaches a shared helper's stack frame one level deeper than its statically-assigned depth, and the
machine's frame-safety (`frontier`) check rejects it — not a program error, but the verified machine
declining to run that step. Weakening that check would make the confirmations unsound, so we don't.
The removed check itself fires before that helper, so it still lands on real bytecode. Lifting the
rest is a path-sensitive frame-model extension to the replay, not a config change.
