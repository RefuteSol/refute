#!/usr/bin/env python3
"""solana_input.py: build the serialized Solana input region that a compiled sBPF
program reads, the way lean-svm's machine expects it (ground truth: the fixtures in
lean-svm/scripts/check-replay.sh). The search uses this to turn an account set +
instruction into the bytes handed to replay.py.

Layout (little-endian), matching ReplayInput.ofBytes:
  u64  num_accounts
  per account, either
    non-dup: u8 dup=255, u8 signer, u8 writable, u8 executable, u32 orig_data_len_pad=0,
             key[32], owner[32], u64 lamports, u64 data_len,
             data[data_len], pad[10240 + 8]
    dup:     u64 index_of_original            (8-byte duplicate stub)
  u64  instruction_data_len
  instruction_data[...]
  program_id_owner[32]
"""
from struct import pack, unpack_from

PAD = 10240 + 8  # MAX_PERMITTED_DATA_INCREASE + rent_epoch
HDR = 88         # per-account header bytes before the data (dup=1..data_len=8)

def account(key, owner, data=b"", lamports=1_000_000, signer=0, writable=1, executable=0):
    assert len(key) == 32 and len(owner) == 32
    return (pack("<BBBBI32s32sQQ", 255, signer, writable, executable, 0,
                 key, owner, lamports, len(data))
            + data + bytes(PAD))

def dup(index):
    return pack("<Q", index)  # 8-byte duplicate descriptor

def input_region(accounts, ix_data, program_owner, with_offsets=False):
    """accounts: list of bytes blobs from account()/dup(). Returns the full input region.
    With with_offsets=True, also returns a list of (data_start, data_len) per account
    (None for a dup), so a caller can read each account's data back out of a region that
    the machine returned (the finalMem dump), threading state between steps."""
    assert len(program_owner) == 32
    out = pack("<Q", len(accounts))
    offs, pos = [], 8
    for a in accounts:
        if len(a) == 8:                       # dup stub
            offs.append(None)
        else:
            dlen = unpack_from("<Q", a, 80)[0]  # data_len field in the header
            offs.append((pos + HDR, dlen))
        out += a
        pos += len(a)
    out += pack("<Q", len(ix_data)) + ix_data + program_owner
    return (out, offs) if with_offsets else out

def read_data(region, off):
    """Read one account's data bytes from a region, given its (data_start, data_len)."""
    s, n = off
    return region[s:s + n]

if __name__ == "__main__":
    # Sanity: build a two-account region and print its size and header.
    owner = bytes([9]) * 32
    accs = [account(bytes([3]) * 32, owner, bytes(64)),
            account(bytes([4]) * 32, owner, bytes(8))]
    region = input_region(accs, bytes(80), owner)
    print(f"built input region: {len(region)} bytes, {len(accs)} accounts")
