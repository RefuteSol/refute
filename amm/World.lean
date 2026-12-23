import Svm
/-! A constant-product AMM (x*y=k): who acts, what they can send, and what is promised.
The promises speak about the pool's reserves and the coins in its vaults. They do not mention any check of the program. -/
namespace Breaker.World
open LeanSVM LeanSVM.Verify LeanSVM.Svm.WitnessKit Breaker Breaker.Svm

/-! ### Accounts. Alice provides the liquidity. Mallory trades against the pool, has a forged pool, and a program that says yes. -/
def k (n : UInt64) : Pubkey := ⟨n, n * 7 + 1, n * 11 + 2, n * 13 + 3⟩
def pid := k 1000
def evil := k 666
def pool := k 1
def vaultA := k 2
def vaultB := k 3
def mintA := k 4
def mintB := k 5
def alice := k 10
def aliceA := k 11
def aliceB := k 12
def mal := k 30
def malA := k 31
def malB := k 32
def fakePool := k 40
def tag : List UInt8 := u32ToLeBytes 0x6c6f6f70
def pdaBump : Pubkey × UInt8 := Id.run do
  for i in [0:256] do
    let x := createProgramAddress (tag ++ pubkeyToBytes pool ++ [(255 - i).toUInt8]) pid
    if ed25519IsOffCurve x then return (x, (255 - i).toUInt8)
  return (Pubkey.zero, 0)
def auth := pdaBump.1
def bump := pdaBump.2
def names : List (Pubkey × String) := [(pool, "pool"), (vaultA, "vault A"), (vaultB, "vault B"), (mintA, "coin A"), (mintB, "coin B"),
  (alice, "Alice"), (aliceA, "Alice's A"), (aliceB, "Alice's B"),
  (mal, "Mallory"), (malA, "Mallory's A"), (malB, "Mallory's B"),
  (fakePool, "forged pool"), (auth, "pool authority"), (splTokenProgId, "token program"), (splToken2022ProgId, "token-2022 program"), (systemProgId, "system program"), (yesMan, "Mallory's program")]
def nameOf (x : Pubkey) : String := (names.lookup x).getD "?"

/-! ### Pool terms. 0.3% fee, 6 decimals each side. Alice seeds 100M of each coin. -/
def feeBps : UInt64 := 30
def rich : UInt64 := 1_000_000_000
def seed : UInt64 := 100_000_000

def tok (key mint owner : Pubkey) (n : UInt64) (tp : Pubkey := splTokenProgId) : Pubkey × ChainAcct :=
  (key, ⟨key, tp, 2_000_000, patchFieldList 165 [(0, pubkeyToBytes mint), (32, pubkeyToBytes owner), (64, u64ToLeBytes n), (108, [1])], false⟩)
def mintAcct (key : Pubkey) (tp : Pubkey := splTokenProgId) : Pubkey × ChainAcct :=
  (key, ⟨key, tp, 2_000_000, patchFieldList 82 [(0, [1, 0, 0, 0]), (44, [6, 1])], false⟩)
def blank (key owner : Pubkey) (size : Nat) (fields : List (Nat × List UInt8) := []) : Pubkey × ChainAcct :=
  (key, ⟨key, owner, 2_000_000, patchFieldList size fields, false⟩)
def tp2 := splToken2022ProgId
def prog (key : Pubkey) : Pubkey × ChainAcct := (key, ⟨key, k 9999, 1, .empty, true⟩)
/-- A 120-byte pool account laid out as the program writes it, with the vaults it points at. -/
def poolData (key owner : Pubkey) (rA rB lp : UInt64) : Pubkey × ChainAcct :=
  blank key owner 120 [(0, [1, bump, 6, 6]), (4, u16ToLeBytes feeBps.toUInt16), (8, pubkeyToBytes vaultA), (40, pubkeyToBytes vaultB), (72, u64ToLeBytes rA), (80, u64ToLeBytes rB), (88, u64ToLeBytes lp)]

def genesis : Accts := [blank pool pid 120, tok vaultA mintA auth 0, tok vaultB mintB auth 0 tp2, mintAcct mintA, mintAcct mintB tp2,
  tok aliceA mintA alice rich, tok aliceB mintB alice rich tp2,
  tok malA mintA mal rich, tok malB mintB mal rich tp2,
  poolData fakePool evil 1 1 1,
  prog splTokenProgId, prog splToken2022ProgId, prog systemProgId, prog yesMan]

/-! ### Transactions -/
inductive Who | alice | mallory deriving BEq, Repr
instance : Inhabited Who := ⟨.alice⟩
structure Tx where
  who : Who
  op : UInt8
  ms : List TxAccMeta
  args : List UInt64
  raw : ByteArray := .empty
  deriving Inhabited
def Who.key : Who → Pubkey | .alice => World.alice | .mallory => mal
def Tx.show (t : Tx) : String :=
  let a := t.args.headD 0
  let what := match t.op with
    | 0 => "opens the pool" | 1 => s!"adds {t.args.headD 0} A and {t.args.getD 1 0} B"
    | 2 => s!"swaps {t.args.getD 1 0} in (dir {t.args.headD 0})" | _ => s!"removes {t.args.headD 0} of the pool"
  s!"{if t.who == .alice then "Alice" else "Mallory"}: {what} ({", ".intercalate (t.ms.map (nameOf ·.key))})"
def Tx.ix (t : Tx) : ByteArray :=
  if t.raw.size != 0 then t.raw
  else if t.op == 2 then ⟨([2, (t.args.headD 0).toUInt8] ++ u64ToLeBytes (t.args.getD 1 0) ++ u64ToLeBytes (t.args.getD 2 0)).toArray⟩
  else ⟨(t.op :: t.args.flatMap u64ToLeBytes).toArray⟩

structure St where
  accts : Accts := genesis
  seen : List (String × String) := []
instance : Inhabited St := ⟨{}⟩
def amt (as : Accts) (x : Pubkey) : Nat := ((get as x).map (·.splAmount.toNat)).getD 0
def field (as : Accts) (c : Pubkey) (o : Nat) : Nat := ((get as c).map fun a => (u64 a.data o).toNat).getD 0
def resA (as : Accts) : Nat := field as pool 72
def resB (as : Accts) : Nat := field as pool 80

/-- What an onlooker sees while a swap runs: the price never falls, and a swap never empties the pool. -/
def observe (s : St) (t : Tx) (after : Accts) : St := Id.run do
  let mut out := s.seen
  let b := s.accts
  if t.who == .mallory && t.op == 2 then
    if resA after * resB after < resA b * resB b then
      out := ("a swap never lowers the price", s!"the product of the reserves fell from {resA b * resB b} to {resA after * resB after}") :: out
    if resA after == 0 || resB after == 0 then
      out := ("a swap never empties the pool", s!"a reserve was drained to zero") :: out
  if t.who == .mallory then
    let terms (as : Accts) := (get as pool).map fun a => (a.data.extract 0 8, a.data.extract 8 72)
    if (get b pool).any (byteArrayRead ·.data 0 == 1) && terms after != terms b then
      out := ("the pool keeps its terms", "the fee or the vaults of a live pool were changed") :: out
  return { accts := after, seen := out }
def run (dispatch : Ptr → SolanaM Unit) (s : St) (t : Tx) : Except UInt64 St := do
  let after ← exec dispatch pid s.accts 10 t.ms [t.who.key] t.ix
  return observe s t after

/-! ### Promises. The vaults hold at least the reserves the pool credits. -/
def broken (s : St) : Array (String × String) := Id.run do
  let mut out := s.seen.toArray
  let as := s.accts
  if amt as vaultA < resA as then out := out.push ("the vaults hold the reserves", s!"vault A holds {amt as vaultA}, under the {resA as} the pool credits")
  if amt as vaultB < resB as then out := out.push ("the vaults hold the reserves", s!"vault B holds {amt as vaultB}, under the {resB as} the pool credits")
  return out

/-! ### What can be tried -/
def w (x : Pubkey) : TxAccMeta := ⟨x, true⟩
def r (x : Pubkey) : TxAccMeta := ⟨x, false⟩
def initRaw : ByteArray := ⟨([0, bump, 6, 6] ++ u16ToLeBytes feeBps.toUInt16).toArray⟩
def openPool : Tx := ⟨.alice, 0, [w pool, r vaultA, r vaultB], [], initRaw⟩
def addLiq (who : Who) (uA uB : Pubkey) (a b least : UInt64) : Tx :=
  ⟨who, 1, [r who.key, w pool, r mintA, r mintB, w vaultA, w vaultB, w uA, w uB, r splTokenProgId, r tp2], [a, b, least], .empty⟩
def swapTx (who : Who) (dir : UInt8) (vIn vOut uIn uOut mIn mOut tIn tOut : Pubkey) (amtIn least : UInt64) : Tx :=
  ⟨who, 2, [r who.key, w pool, r auth, r mIn, r mOut, w vIn, w vOut, w uIn, w uOut, r tIn, r tOut], [dir.toUInt64, amtIn, least], .empty⟩
def rmLiq (who : Who) (uA uB : Pubkey) (lp lA lB : UInt64) : Tx :=
  ⟨who, 3, [r who.key, w pool, r auth, r mintA, r mintB, w vaultA, w vaultB, w uA, w uB, r splTokenProgId, r tp2], [lp, lA, lB], .empty⟩
def kinds : List (Array Pubkey) := [#[alice, mal], #[pool, fakePool], #[mintA, mintB], #[vaultA, vaultB, aliceA, aliceB, malA, malB], #[auth], #[splTokenProgId, splToken2022ProgId, systemProgId, yesMan]]
def everything : Array Pubkey := kinds.foldl (· ++ ·) #[]
def swap (ms : List TxAccMeta) : Gen (List TxAccMeta) := do
  let i ← below ms.length
  let old := ms[i]!.key
  let how ← below 10
  let new ← if how < 7 then pick ((kinds.find? (·.contains old)).getD everything) else if how < 9 then pick everything else pick (ms.map (·.key)).toArray
  return ms.set i ⟨new, ms[i]!.isWritable⟩
def gen (s : St) : Gen Tx := do
  let n ← pick #[1, 1_000_000, 10_000_000, 50_000_000, 100_000_000, 1_000_000_000]
  let least ← pick #[0, 0, 0, 1, 90_000_000]
  let base ← match ← below 10 with
    | 0 | 1 | 2 | 3 | 4 | 5 => do
      let dir ← pick #[(0 : UInt8), 1]
      pure (if dir == 0 then swapTx .mallory 0 vaultA vaultB malA malB mintA mintB splTokenProgId tp2 n least
            else swapTx .mallory 1 vaultB vaultA malB malA mintB mintA tp2 splTokenProgId n least)
    | 6 | 7 => pure (addLiq .mallory malA malB n n least)
    | _ => pure (rmLiq .mallory malA malB n least least)
  let ms ← if ← chance 35 then swap base.ms else pure base.ms
  let ms ← if ← chance 12 then swap ms else pure ms
  return { base with ms }
/-- Ordinary traffic: Alice opens the pool and seeds it with 100M of each coin. -/
def prologue : List Tx := [openPool, addLiq .alice aliceA aliceB seed seed 0]
def simpler (t : Tx) : List Tx := if t.op == 0 then [] else if t.args.getD 2 0 != 0 then [{ t with args := (t.args.set 2 0) }] else []
def shape (s : St) : UInt64 :=
  let size (n : Nat) : Nat := if n == 0 then 0 else if n < 1_000_000 then 1 else if n < 100_000_000 then 2 else 3
  let as := s.accts
  hash (size (resA as), size (resB as), size (amt as malA), size (amt as malB), size (amt as vaultA), size (amt as vaultB), size (field as pool 88))
def model (dispatch : Ptr → SolanaM Unit) : Model St Tx where
  step s t := (run dispatch s t).toOption
  gen := gen
  shape := shape
  broken := broken
  key s := hashAccts s.accts (hash s.seen.length)
  simpler := simpler
end Breaker.World
