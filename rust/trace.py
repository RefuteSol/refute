#!/usr/bin/env python3
"""trace.py: run a multi-instruction transaction trace on compiled sBPF bytecode,
threading account state between steps.

Each step runs one instruction on the .so through the verified machine; the mutated
account region (Output.finalMem) is read back and carried into the next step. This is
what the search needs to replay a whole attack trace on real bytecode, not just one
instruction.

Demo (bottom): the Counter program, incremented three times -- 99 -> 100 -> 101 -> 102 --
showing the account value carries across separate bytecode executions.

Env: PROJECT, LEAN_BIN as in replay.py.
"""
import os, tempfile
import replay, solana_input as si

class Trace:
    def __init__(self, module, decl, so, program_owner):
        self.module, self.decl, self.so = module, decl, so
        self.program_owner = program_owner
        self.data, self.owner = {}, {}   # key(bytes) -> current data / owner
        self._tmp = tempfile.mkdtemp()

    def set_account(self, key, data, owner=None, lamports=1_000_000):
        self.data[key] = bytes(data)
        self.owner[key] = owner if owner is not None else self.program_owner

    def step(self, keys, ix_data, steps=1000, signer_keys=()):
        """Run one instruction over accounts `keys` (in order) with the current state.
        Returns the program return code; on accept, threads the mutated account data
        forward. Returns None (and keeps state) if the machine rejected the input."""
        accs = [si.account(k, self.owner[k], self.data[k],
                           signer=1 if k in signer_keys else 0) for k in keys]
        region, offs = si.input_region(accs, ix_data, self.program_owner, with_offsets=True)
        inp = self._tmp + "/in"; out = self._tmp + "/out"
        with open(inp, "wb") as f:
            f.write(region)
        code, dump = replay.replay(self.module, self.decl, self.so, inp, steps, dump_path=out)
        if code == 0 and dump is not None:
            for k, off in zip(keys, offs):
                if off is not None:
                    self.data[k] = si.read_data(dump, off)
        return code

    def u64(self, key, offset=0):
        return int.from_bytes(self.data[key][offset:offset + 8], "little")


def demo():
    from struct import pack
    owner = bytes([9]) * 32
    acct  = bytes([3]) * 32
    so = replay.build("Examples.Counter", "Examples.Counter.entrypoint",
                      tempfile.mkdtemp() + "/counter.so")
    t = Trace("Examples.Counter", "Examples.Counter.entrypoint", so, owner)
    t.set_account(acct, pack("<Q", 99))          # counter starts at 99
    print("start:", t.u64(acct))
    for _ in range(3):
        code = t.step([acct], bytes([1]))        # ix = increment
        print(f"  step -> code {code}, counter = {t.u64(acct)}")
    assert t.u64(acct) == 102, t.u64(acct)
    print("\nOK: account state threaded across 3 bytecode runs (99 -> 102).")

if __name__ == "__main__":
    demo()
