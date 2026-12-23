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

/-- What Solana's runtime refuses after a program has run and the model leaves to the caller: only the owner changes an account's data
or takes its lamports, and lamports are neither made nor lost. Token accounts and wallets change only through calls to their own programs,
so of a token account no more than the balance may differ and of a mint no more than the supply, and the two move together. -/
def legal (pid : Pubkey) (before after : Accts) : Bool := Id.run do
  let sum (as : Accts) := as.foldl (fun n (_, a) => n + a.lamports.toNat) 0
  -- of each coin, what the accounts hold grows and shrinks only with its supply
  let loose (as : Accts) (m : Pubkey) (sup : UInt64) : Int := (as.foldl (fun (n : Int) (_, a) => if a.owner == splTokenProgId && a.data.size == 165 && key32 a.data 0 == m then n + a.splAmount.toNat else n) 0) - sup.toNat
  for (k, a) in before do
    if a.owner == splTokenProgId && a.data.size == 82 then
      let some b := get after k | return false
      if loose before k (u64 a.data 36) != loose after k (u64 b.data 36) then return false
  if sum before != sum after then return false
  for (k, a) in before do
    if a.owner == pid then continue
    let b := get after k
    if a.owner == splTokenProgId then
      let some b := b | return false
      let (i, j) := if a.data.size == 82 then (36, 44) else (64, 72)
      let rest (x : ChainAcct) := (x.data.extract 0 i, x.data.extract j x.data.size)
      if b.owner != a.owner || rest a != rest b || b.lamports < a.lamports || (a.data.size != 165 && a.data.size != 82 && a.data != b.data) then return false
    else if a.owner == systemProgId then
      if (b.elim 0 (·.data.size)) != 0 && (b.elim a.owner (·.owner)) == systemProgId && a.data != b.get!.data then return false
    else
      let some b := b | return false
      if b.owner != a.owner || b.data != a.data || b.lamports < a.lamports then return false
  return true

/-- A program of the attacker that says yes to every call and does nothing. -/
def yesMan : Pubkey := ⟨777, 777, 777, 777⟩
def handler (mem : UInt64 → UInt8) (inv : CpiInvocation) : UInt64 × (UInt64 → UInt8) :=
  if memReadU64 mem inv.progKeyPtr == 777 && memReadU64 mem (inv.progKeyPtr + 8) == 777 then (0, mem) else defaultCpiHandler mem inv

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
