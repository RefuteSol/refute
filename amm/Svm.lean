import Search
import Mem
import LeanSVM.Svm.WitnessKit
import LeanSVM.Verify.CryptoPda
/-! Transactions on a chain with several accounts, run by the program's own `dispatch` on lean-svm's machine. -/
namespace Breaker.Svm
open LeanSVM LeanSVM.Verify LeanSVM.Svm.WitnessKit

abbrev Accts := List (Pubkey × ChainAcct)
instance : Inhabited TxAccMeta := ⟨⟨⟨0,0,0,0⟩, false⟩⟩
instance : Inhabited ChainAcct := ⟨⟨Pubkey.zero, Pubkey.zero, 0, .empty, false⟩⟩

def u64 (b : ByteArray) (i : Nat) : UInt64 := byteArrayReadU64 b i
def key32 (b : ByteArray) (i : Nat) : Pubkey := byteArrayReadPubkey b i
def get (as : Accts) (k : Pubkey) : Option ChainAcct := (as.find? (·.1 == k)).map (·.2)

/-- the canonical address and its bump -/
def pda (seeds : List UInt8) (pid : Pubkey) : Pubkey := Id.run do
  for i in [0:256] do
    let k := createProgramAddress (seeds ++ [(255 - i).toUInt8]) pid
    if ed25519IsOffCurve k then return k
  return Pubkey.zero

def isTokenProg (o : Pubkey) : Bool := o == splTokenProgId || o == splToken2022ProgId

/-- What Solana's runtime refuses after a program has run and the model leaves to the caller: only the owner changes an account's data
or takes its lamports, and lamports are neither made nor lost. Token accounts and wallets change only through calls to their own programs,
so of a token account no more than the balance may differ, and the balances of all together stay the same. -/
def legal (pid : Pubkey) (before after : Accts) : Bool := Id.run do
  let sum (as : Accts) := as.foldl (fun n (_, a) => n + a.lamports.toNat) 0
  let tokens (as : Accts) := as.foldl (fun n (_, a) => if isTokenProg a.owner && a.data.size == 165 then n + a.splAmount.toNat else n) 0
  if sum before != sum after || tokens before != tokens after then return false
  for (k, a) in before do
    if a.owner == pid then continue
    let b := get after k
    if isTokenProg a.owner then
      let some b := b | return false
      let rest (x : ChainAcct) := (x.data.extract 0 64, x.data.extract 72 x.data.size)
      if b.owner != a.owner || rest a != rest b || b.lamports < a.lamports || (a.data.size != 165 && a.data != b.data) then return false
    else if a.owner == systemProgId then
      if (b.elim 0 (·.data.size)) != 0 && (b.elim a.owner (·.owner)) == systemProgId && a.data != b.get!.data then return false
    else
      let some b := b | return false
      if b.owner != a.owner || b.data != a.data || b.lamports < a.lamports then return false
  return true

/-- A program of the attacker that says yes to every call and does nothing. -/
def yesMan : Pubkey := ⟨777, 777, 777, 777⟩
/-- Write a 32-byte pubkey (4 words) at `ptr`. -/
def write32 (mem : UInt64 → UInt8) (ptr : UInt64) (p : Pubkey) : UInt64 → UInt8 :=
  memWriteU64 (memWriteU64 (memWriteU64 (memWriteU64 mem ptr p.w0) (ptr + 8) p.w1) (ptr + 16) p.w2) (ptr + 24) p.w3
def is2022At (mem : UInt64 → UInt8) (ptr : UInt64) : Bool :=
  memReadU64 mem ptr == splToken2022ProgId.w0 && memReadU64 mem (ptr + 8) == splToken2022ProgId.w1
    && memReadU64 mem (ptr + 16) == splToken2022ProgId.w2 && memReadU64 mem (ptr + 24) == splToken2022ProgId.w3
/-- The simulator's default handler runs classic SPL Token and System calls. We add two things:
Mallory's say-yes program, and SPL Token-2022 transfers, which we run by presenting the 2022-owned
accounts and program as classic SPL for the duration of the call, then restoring them. -/
def handler (mem : UInt64 → UInt8) (inv : CpiInvocation) : UInt64 × (UInt64 → UInt8) :=
  if memReadU64 mem inv.progKeyPtr == 777 && memReadU64 mem (inv.progKeyPtr + 8) == 777 then (0, mem)
  else if is2022At mem inv.progKeyPtr then
    let ptrs := inv.progKeyPtr :: (inv.infos.filterMap (fun a => if is2022At mem a.ownerPtr then some a.ownerPtr else none))
    let mAsSpl := ptrs.foldl (fun m p => write32 m p splTokenProgId) mem
    let (rc, m') := defaultCpiHandler mAsSpl inv
    (rc, ptrs.foldl (fun m p => write32 m p splToken2022ProgId) m')
  else defaultCpiHandler mem inv

/-- The accounts after one transaction with one instruction, or the error code. -/
def exec (dispatch : Ptr → SolanaM Unit) (pid : Pubkey) (as : Accts) (slot : UInt64) (ms : List TxAccMeta) (sg : List Pubkey)
    (ix : ByteArray) : Except UInt64 Accts :=
  let c := mkChain as slot
  match dispatch ACC_MEM_LO { serializeTx c ms sg ix pid with cpiHandler := handler } with
  | .err e _ => .error e
  | .ok () s =>
    let c := commitTx c ms sg s
    let keys := (as.map (·.1) ++ ms.map (·.key)).eraseDups
    let after := keys.filterMap fun k => (c.accts k).map fun a => (k, a)
    if legal pid as after then .ok after else .error 0xBAD
def hashAccts (as : Accts) (h : UInt64) : UInt64 :=
  as.foldl (fun h (k, a) => mixHash h (mixHash (mixHash k.w0 a.lamports) (mixHash a.owner.w0 (hash a.data)))) h
end Breaker.Svm
