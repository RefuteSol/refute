import Svm
/-! A collateralized lending market: who acts, what they can send, and what is promised.
The promises speak about people, collateral and loans. They do not mention any check of the program. -/
namespace Breaker.World
open LeanSVM LeanSVM.Verify LeanSVM.Svm.WitnessKit Breaker Breaker.Svm

/-! ### Accounts. Alice is honest: she deposits and borrows within her limit. Mallory has wallets, her own loan, a forged market and a forged loan, and a program that says yes. -/
def k (n : UInt64) : Pubkey := ⟨n, n * 7 + 1, n * 11 + 2, n * 13 + 3⟩
def pid := k 1000
def evil := k 666
def market := k 1
def colVault := k 2
def debtVault := k 3
def colMint := k 4
def debtMint := k 5
def alice := k 10
def aliceCol := k 11
def aliceDebt := k 12
def aliceObl := k 13
def mal := k 30
def malCol := k 31
def malDebt := k 32
def malObl := k 33
def fakeMarket := k 40
def fakeObl := k 41
def tag : List UInt8 := u32ToLeBytes 0x646e656c
def pdaBump : Pubkey × UInt8 := Id.run do
  for i in [0:256] do
    let x := createProgramAddress (tag ++ pubkeyToBytes market ++ [(255 - i).toUInt8]) pid
    if ed25519IsOffCurve x then return (x, (255 - i).toUInt8)
  return (Pubkey.zero, 0)
def auth := pdaBump.1
def bump := pdaBump.2
def names : List (Pubkey × String) := [(market, "market"), (colVault, "collateral vault"), (debtVault, "loan vault"), (colMint, "collateral coin"), (debtMint, "loan coin"),
  (alice, "Alice"), (aliceCol, "Alice's collateral"), (aliceDebt, "Alice's loan coins"), (aliceObl, "Alice's loan"),
  (mal, "Mallory"), (malCol, "Mallory's collateral"), (malDebt, "Mallory's loan coins"), (malObl, "Mallory's loan"),
  (fakeMarket, "forged market"), (fakeObl, "forged loan"), (auth, "vault authority"),
  (splTokenProgId, "token program"), (systemProgId, "system program"), (yesMan, "Mallory's program")]
def nameOf (x : Pubkey) : String := (names.lookup x).getD "?"

/-! ### Market terms. 75% loan-to-value, 5% liquidation bonus, no interest, 1 collateral worth 1 loan coin. -/
def ltv : UInt64 := 7500
def bonus : UInt64 := 500
def price : UInt64 := 1_000_000
def priceBase : Nat := 1_000_000
def fund : UInt64 := 1_000_000_000      -- loan coins the vault starts with
def richCol : UInt64 := 1_000_000_000   -- collateral each wallet starts with
def richDebt : UInt64 := 100_000_000    -- loan coins Mallory starts with

def tok (key mint owner : Pubkey) (n : UInt64) : Pubkey × ChainAcct :=
  (key, ⟨key, splTokenProgId, 2_000_000, patchFieldList 165 [(0, pubkeyToBytes mint), (32, pubkeyToBytes owner), (64, u64ToLeBytes n), (108, [1])], false⟩)
def mintAcct (key : Pubkey) : Pubkey × ChainAcct :=
  (key, ⟨key, splTokenProgId, 2_000_000, patchFieldList 82 [(0, [1, 0, 0, 0]), (36, u64ToLeBytes 0), (44, [6, 1])], false⟩)
def blank (key owner : Pubkey) (size : Nat) (fields : List (Nat × List UInt8) := []) : Pubkey × ChainAcct :=
  (key, ⟨key, owner, 2_000_000, patchFieldList size fields, false⟩)
def wallet (key : Pubkey) : Pubkey × ChainAcct := (key, ⟨key, systemProgId, 50_000_000, .empty, false⟩)
def prog (key : Pubkey) : Pubkey × ChainAcct := (key, ⟨key, k 9999, 1, .empty, true⟩)

/-- 128 bytes of market state, as the program writes it. -/
def marketData (owner : Pubkey) (lv pr : UInt64) : Pubkey × ChainAcct :=
  blank (if owner == pid then market else fakeMarket) owner 128
    [(0, [1, bump, 6, 6]), (4, u16ToLeBytes lv.toUInt16), (6, u16ToLeBytes bonus.toUInt16), (16, u64ToLeBytes pr), (48, u64ToLeBytes 1_000_000_000),
     (56, pubkeyToBytes colVault), (88, pubkeyToBytes debtVault)]
/-- 64 bytes of loan state (an obligation), owned, credited to `who`. -/
def oblData (key owner who : Pubkey) (col debt : UInt64) : Pubkey × ChainAcct :=
  blank key owner 64 [(0, pubkeyToBytes who), (32, u64ToLeBytes col), (40, u64ToLeBytes debt), (48, u64ToLeBytes 1_000_000_000), (56, [2])]

def genesis : Accts := [blank market pid 128, tok colVault colMint auth 0, tok debtVault debtMint auth fund, mintAcct colMint, mintAcct debtMint,
  wallet alice, tok aliceCol colMint alice richCol, tok aliceDebt debtMint alice 0, blank aliceObl pid 64,
  wallet mal, tok malCol colMint mal richCol, tok malDebt debtMint mal richDebt, blank malObl pid 64,
  marketData evil 9500 2_000_000, oblData fakeObl evil mal 1_000_000_000 0,
  prog splTokenProgId, prog systemProgId, prog yesMan]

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
    | 0 => "opens the market" | 1 => s!"deposits {a} collateral" | 2 => s!"borrows {a} loan coins"
    | 3 => s!"repays {a} loan coins" | _ => s!"liquidates, paying {a} loan coins"
  s!"{if t.who == .alice then "Alice" else "Mallory"}: {what} ({", ".intercalate (t.ms.map (nameOf ·.key))})"
def Tx.ix (t : Tx) : ByteArray :=
  if t.raw.size != 0 then t.raw else ⟨(t.op :: t.args.flatMap u64ToLeBytes).toArray⟩

structure St where
  accts : Accts := genesis
  seen : List (String × String) := []
instance : Inhabited St := ⟨{}⟩
def lam (as : Accts) (x : Pubkey) : Nat := ((get as x).map (·.lamports.toNat)).getD 0
def amt (as : Accts) (x : Pubkey) : Nat := ((get as x).map (·.splAmount.toNat)).getD 0
def field (as : Accts) (c : Pubkey) (o : Nat) : Nat := ((get as c).map fun a => (u64 a.data o).toNat).getD 0
def oblCol (as : Accts) (o : Pubkey) : Nat := field as o 32
def oblDebt (as : Accts) (o : Pubkey) : Nat := field as o 40

/-- What an onlooker sees while a transaction runs: Alice's loan and wallet are hers alone, and the market keeps its terms. -/
def observe (s : St) (t : Tx) (after : Accts) : St := Id.run do
  let mut out := s.seen
  let b := s.accts
  let aliceOwns := (get b aliceObl).any (fun a => a.data.size == 64 && key32 a.data 0 == alice && byteArrayRead a.data 56 == 2)
  if t.who == .mallory then
    if aliceOwns && (oblCol after aliceObl < oblCol b aliceObl || oblDebt after aliceObl > oblDebt b aliceObl
        || amt after aliceCol < amt b aliceCol || amt after aliceDebt < amt b aliceDebt || lam after alice < lam b alice) then
      out := ("nobody touches Alice's loan", "Mallory changed Alice's loan or took her coins") :: out
    let terms (as : Accts) := (get as market).map fun a => (a.data.extract 4 8, a.data.extract 16 24, a.data.extract 56 120)
    if terms after != terms b then out := ("the market keeps its terms", "the rate, price or vaults of the market were changed") :: out
  return { accts := after, seen := out }
def run (dispatch : Ptr → SolanaM Unit) (s : St) (t : Tx) : Except UInt64 St := do
  let after ← exec dispatch pid s.accts 10 t.ms [t.who.key] t.ix
  return observe s t after

/-! ### Promises. The vaults hold what they credit, and no loan owes more than its collateral is worth. -/
def broken (s : St) : Array (String × String) := Id.run do
  let mut out := s.seen.toArray
  let as := s.accts
  if amt as colVault < oblCol as aliceObl + oblCol as malObl then
    out := out.push ("the vault holds the collateral it credits", s!"the vault holds {amt as colVault}, but loans are credited {oblCol as aliceObl + oblCol as malObl}")
  if amt as debtVault + field as market 40 < fund.toNat then
    out := out.push ("the loan vault is backed", s!"the vault holds {amt as debtVault} and {field as market 40} is lent, under the {fund} it started with")
  for (o, nm) in [(aliceObl, "Alice"), (malObl, "Mallory")] do
    if oblDebt as o * priceBase > oblCol as o * price.toNat then
      out := out.push ("every loan is covered by its collateral", s!"{nm}'s loan owes {oblDebt as o}, worth more than its {oblCol as o} collateral")
  return out

/-! ### What can be tried -/
def w (x : Pubkey) : TxAccMeta := ⟨x, true⟩
def r (x : Pubkey) : TxAccMeta := ⟨x, false⟩
def initRaw : ByteArray := ⟨([0, bump, 6, 6] ++ u16ToLeBytes ltv.toUInt16 ++ u16ToLeBytes bonus.toUInt16 ++ u64ToLeBytes 0 ++ u64ToLeBytes price).toArray⟩
def openMarket : Tx := ⟨.alice, 0, [w market, r colVault, r debtVault], [], initRaw⟩
def dep (who : Who) (obl uc : Pubkey) (n : UInt64) : Tx := ⟨who, 1, [r who.key, w market, w obl, r colMint, w colVault, w uc, r splTokenProgId], [n], .empty⟩
def bor (who : Who) (obl ud : Pubkey) (n : UInt64) : Tx := ⟨who, 2, [r who.key, w market, r auth, w obl, r debtMint, w debtVault, w ud, r splTokenProgId], [n], .empty⟩
def rep (who : Who) (obl ud : Pubkey) (n : UInt64) : Tx := ⟨who, 3, [r who.key, w market, w obl, r debtMint, w debtVault, w ud, r splTokenProgId], [n], .empty⟩
def liq (who : Who) (obl ld lc : Pubkey) (n : UInt64) : Tx :=
  ⟨who, 4, [r who.key, w market, r auth, w obl, r debtMint, r colMint, w debtVault, w colVault, w ld, w lc, r splTokenProgId, r splTokenProgId], [n], .empty⟩
def kinds : List (Array Pubkey) := [#[alice, mal], #[market, fakeMarket], #[aliceObl, malObl, fakeObl], #[colMint, debtMint],
  #[colVault, debtVault, malCol, malDebt, aliceCol, aliceDebt], #[auth], #[splTokenProgId, systemProgId, yesMan]]
def everything : Array Pubkey := kinds.foldl (· ++ ·) #[]
def swap (ms : List TxAccMeta) : Gen (List TxAccMeta) := do
  let i ← below ms.length
  let old := ms[i]!.key
  let how ← below 10
  let new ← if how < 7 then pick ((kinds.find? (·.contains old)).getD everything) else if how < 9 then pick everything else pick (ms.map (·.key)).toArray
  return ms.set i ⟨new, ms[i]!.isWritable⟩
def gen (s : St) : Gen Tx := do
  let n ← pick #[1, 1_000_000, 10_000_000, 50_000_000, 75_000_000, 100_000_000, 1_000_000_000, (amt s.accts malCol).toUInt64]
  let base ← match ← below 10 with
    | 0 | 1 => pure (dep .mallory malObl malCol n)
    | 2 | 3 | 4 => pure (bor .mallory malObl malDebt n)
    | 5 | 6 => pure (rep .mallory malObl malDebt n)
    | _ => pure (liq .mallory malObl malDebt malCol n)
  let ms ← if ← chance 35 then swap base.ms else pure base.ms
  let ms ← if ← chance 12 then swap ms else pure ms
  return { base with ms }
/-- Ordinary traffic: Alice opens the market, deposits, and borrows within her limit. -/
def prologue : List Tx := [openMarket, dep .alice aliceObl aliceCol 100_000_000, bor .alice aliceObl aliceDebt 50_000_000]
def simpler (t : Tx) : List Tx := if t.op == 0 then [] else if t.args.headD 0 > 1 then [{ t with args := [1] }] else []
def shape (s : St) : UInt64 :=
  let size (n : Nat) : Nat := if n == 0 then 0 else if n < 1_000_000 then 1 else if n < 100_000_000 then 2 else 3
  let as := s.accts
  hash (size (oblCol as malObl), size (oblDebt as malObl), size (amt as malCol), size (amt as malDebt), size (amt as colVault), size (amt as debtVault), (get as malObl).any (byteArrayRead ·.data 56 == 2))
def model (dispatch : Ptr → SolanaM Unit) : Model St Tx where
  step s t := (run dispatch s t).toOption
  gen := gen
  shape := shape
  broken := broken
  key s := hashAccts s.accts (hash s.seen.length)
  simpler := simpler
end Breaker.World
