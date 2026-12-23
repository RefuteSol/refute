#!/usr/bin/env python3
"""demo.py: the per-step bytecode executor, end to end.

Compiles a pubkey-equality guard -- the same check class as a vault-binding check --
to a real Solana sBPF .so, then runs two transactions through the verified machine:
one where the guard holds (accept) and one where it is violated (reject at that check).

The guard-violating input is exactly what the search produces after removing-and-testing
that check; the compiled bytecode rejects it with the removed check's error code.

Prereq: the example module must be built once:
    cd percolator-lean/.lake/packages/lean-svm && lake build Examples.HelperWalkReplay
Env: PROJECT, LEAN_BIN as in replay.py.
"""
import os, tempfile
from struct import pack
import replay, solana_input as si

MOD  = "Examples.HelperWalkReplay"
DECL = MOD + ".pubkeyEqShapeEntrypoint"

def main():
    d = tempfile.mkdtemp()
    so = replay.build(MOD, DECL, d + "/guard.so")

    owner = bytes([9]) * 32
    d0    = bytes(48) + bytes([7]) + bytes(15)
    ix80  = bytes(24) + pack("<QBB", 42, 0, 1) + bytes(14) + pack("<QQQ", 10, 500, 505) + bytes(8)
    accs  = [si.account(bytes([3]) * 32, owner, d0),
             si.account(bytes([4]) * 32, owner, bytes(8))]
    good  = si.input_region(accs, bytes([4]) * 32 + ix80[32:], owner)  # ix key == acc1.key
    bad   = si.input_region(accs, ix80,                        owner)  # ix key != acc1.key

    open(d + "/good.input", "wb").write(good)
    open(d + "/bad.input",  "wb").write(bad)

    g = replay.replay(MOD, DECL, so, d + "/good.input")
    b = replay.replay(MOD, DECL, so, d + "/bad.input")
    print(f"guard holds   -> compiled sBPF return code = {g}")
    print(f"guard removed -> compiled sBPF return code = {b}"
          + ("  (= 4<<32 = Err.invalidAccountData)" if b == (4 << 32) else ""))
    assert g == 0 and b == (4 << 32), (g, b)
    print("\nOK: account set -> input bytes -> compiled bytecode -> return code.")

if __name__ == "__main__":
    main()
