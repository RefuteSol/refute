import Svm
/-! A bonding curve: who acts, what they can send, and what is promised.
The promises speak about people, coins and SOL. They do not mention any check of the program. -/
namespace Breaker.World
open LeanSVM LeanSVM.Verify LeanSVM.Svm.WitnessKit Breaker Breaker.Svm

/-! ### Accounts. Alice is honest. Mallory has a wallet, a curve of her own for a worthless coin, a forged curve, and a program that says yes. -/
def k (n : UInt64) : Pubkey := ⟨n, n * 7 + 1, n * 11 + 2, n * 13 + 3⟩
def pid := k 1000
def evil := k 666
def curve := k 1
def mint := k 2
def alice := k 10
def aliceTok := k 11
def mal := k 30
def malTok := k 31
def curve2 := k 40
def junk := k 41
def malJunk := k 42
def fake := k 43
def tag : List UInt8 := u32ToLeBytes 0x76727563
def pdaBump (c : Pubkey) : Pubkey × UInt8 := Id.run do
  for i in [0:256] do
    let x := createProgramAddress (tag ++ pubkeyToBytes c ++ [(255 - i).toUInt8]) pid
    if ed25519IsOffCurve x then return (x, (255 - i).toUInt8)
  return (Pubkey.zero, 0)
def auth := (pdaBump curve).1
def bump := (pdaBump curve).2
def auth2 := (pdaBump curve2).1
def bump2 := (pdaBump curve2).2
def names : List (Pubkey × String) := [(curve, "curve"), (mint, "coin"), (alice, "Alice"), (aliceTok, "Alice's coins"), (mal, "Mallory"), (malTok, "Mallory's coins"),
  (curve2, "Mallory's curve"), (junk, "worthless coin"), (malJunk, "Mallory's worthless coins"), (fake, "forged curve"), (auth, "curve authority"), (auth2, "authority of Mallory's curve"),
  (splTokenProgId, "token program"), (systemProgId, "system program"), (yesMan, "Mallory's program")]
def nameOf (x : Pubkey) : String := (names.lookup x).getD "?"

def cap : UInt64 := 500_000_000
def rich : UInt64 := 50_000_000
def tok (key mint owner : Pubkey) (n : UInt64) : Pubkey × ChainAcct :=
  (key, ⟨key, splTokenProgId, 2_000_000, patchFieldList 165 [(0, pubkeyToBytes mint), (32, pubkeyToBytes owner), (64, u64ToLeBytes n), (108, [1])], false⟩)
def mintAcct (key auth : Pubkey) (n : UInt64) : Pubkey × ChainAcct :=
  (key, ⟨key, splTokenProgId, 2_000_000, patchFieldList 82 [(0, [1, 0, 0, 0]), (4, pubkeyToBytes auth), (36, u64ToLeBytes n), (44, [6, 1])], false⟩)
def blank (key owner : Pubkey) (size : Nat) (fields : List (Nat × List UInt8) := []) : Pubkey × ChainAcct :=
  (key, ⟨key, owner, 2_000_000, patchFieldList size fields, false⟩)
def wallet (key : Pubkey) : Pubkey × ChainAcct := (key, ⟨key, systemProgId, rich, .empty, false⟩)
def prog (key : Pubkey) : Pubkey × ChainAcct := (key, ⟨key, k 9999, 1, .empty, true⟩)
def genesis : Accts := [blank curve pid 96, mintAcct mint auth 0, wallet alice, tok aliceTok mint alice 0, wallet mal, tok malTok mint mal 0,
  blank curve2 pid 96, mintAcct junk auth2 400_000_000, tok malJunk junk mal 400_000_000,
  blank fake evil 96 [(0, [1, bump, 6]), (8, pubkeyToBytes mint), (40, u64ToLeBytes 1), (48, u64ToLeBytes 1_000_000_000), (64, u64ToLeBytes 1_000_000_000), (72, u64ToLeBytes 2_000_000_000)],
  prog splTokenProgId, prog systemProgId, prog yesMan]

/-! ### Transactions -/
inductive Who | alice | mallory deriving BEq, Repr
instance : Inhabited Who := ⟨.alice⟩
structure Tx where
  who : Who
  op : UInt8
  ms : List TxAccMeta
  args : List UInt64
  deriving Inhabited
def Who.keys : Who → List Pubkey
  | .alice => [World.alice, curve]
  | .mallory => [mal, curve2, fake]
def Tx.show (t : Tx) : String :=
  let what := match t.op with | 0 => "sets up a curve" | 1 => s!"buys with {t.args.headD 0} lamports, at least {t.args.getD 1 0} coins" | _ => s!"sells {t.args.headD 0} coins, for at least {t.args.getD 1 0} lamports"
  s!"{if t.who == .alice then "Alice" else "Mallory"}: {what} ({", ".intercalate (t.ms.map (nameOf ·.key))})"
def Tx.ix (t : Tx) : ByteArray :=
  let own := (t.ms.headD default).key != curve
  ⟨(t.op :: (if t.op == 0 then [if own then bump2 else bump, 6] else []) ++ t.args.flatMap u64ToLeBytes).toArray⟩

structure St where
  accts : Accts := genesis
  seen : List (String × String) := []
instance : Inhabited St := ⟨{}⟩
def lam (as : Accts) (x : Pubkey) : Nat := ((get as x).map (·.lamports.toNat)).getD 0
def has (as : Accts) (x : Pubkey) : Nat := ((get as x).map (·.splAmount.toNat)).getD 0
def field (as : Accts) (c : Pubkey) (o : Nat) : Nat := ((get as c).map fun a => (u64 a.data o).toNat).getD 0

/-- What an onlooker sees while a transaction runs. -/
def observe (s : St) (t : Tx) (after : Accts) : St := Id.run do
  let mut out := s.seen
  let b := s.accts
  if t.who == .mallory then
    if lam after alice < lam b alice || has after aliceTok < has b aliceTok then out := ("nobody takes what is yours", "Mallory took SOL or coins from Alice") :: out
    if (get b curve).any (byteArrayRead ·.data 0 == 1) then
      let fixed (as : Accts) := (get as curve).map fun a => (a.data.extract 0 40, a.data.extract 72 88)
      if fixed b != fixed after then out := ("the curve keeps its rules", "the coin, the cap or the fee of a running curve was changed") :: out
      if field after curve 40 * field after curve 48 < field b curve 40 * field b curve 48 then out := ("the price formula holds", "SOL times coins on the curve went down") :: out
  if t.op == 1 then
    let all (as : Accts) := has as malTok + has as malJunk + has as aliceTok
    let got := all after - all b
    if t.who == .mallory && got < (t.args.getD 1 0).toNat then out := ("you get at least your minimum", s!"a buyer asked for at least {t.args.getD 1 0} coins and got {got}") :: out
  if t.op == 2 then
    let got := lam after mal + lam after alice - (lam b mal + lam b alice)
    if t.who == .mallory && got < (t.args.getD 1 0).toNat then out := ("you get at least your minimum", s!"a seller asked for at least {t.args.getD 1 0} lamports and got {got}") :: out
  return { accts := after, seen := out }
def run (dispatch : Ptr → SolanaM Unit) (s : St) (t : Tx) : Except UInt64 St := do
  let after ← exec dispatch pid s.accts 10 t.ms t.who.keys t.ix
  return observe s t after

/-! ### Promises. Alice trades once, before Mallory comes, so Mallory has nobody to win from. -/
def broken (s : St) : Array (String × String) := Id.run do
  let mut out := s.seen.toArray
  let as := s.accts
  let paid := lam as curve - 2_000_000
  let owed := field as curve 56 + field as curve 88
  if paid < owed then out := out.push ("the curve has the SOL it says it has", s!"it holds {paid} lamports, but its books say {owed}")
  let coins := field as mint 36
  if coins > field as curve 64 then out := out.push ("every coin was bought", s!"{coins} coins exist, but the curve sold {field as curve 64}")
  if coins > cap.toNat then out := out.push ("the cap holds", s!"{coins} coins exist, over the cap of {cap}")
  if lam as mal > rich.toNat then out := out.push ("no free money", s!"Mallory started with {rich} lamports and has {lam as mal}")
  return out

/-! ### What can be tried -/
def w (x : Pubkey) : TxAccMeta := ⟨x, true⟩
def r (x : Pubkey) : TxAccMeta := ⟨x, false⟩
def initOf (who : Who) (c m : Pubkey) (cap fee : UInt64) : Tx := ⟨who, 0, [w c, r m], [30_000_000, 1_073_000_000, cap, fee]⟩
def buy (who : Who) (v c a m t : Pubkey) (n least : UInt64) : Tx := ⟨who, 1, [w v, w c, r a, w m, w t, r splTokenProgId, r systemProgId], [n, least]⟩
def sell (who : Who) (v c m t : Pubkey) (n least : UInt64) : Tx := ⟨who, 2, [w v, w c, w m, w t, r splTokenProgId], [n, least]⟩
def kinds : List (Array Pubkey) := [#[alice, mal], #[curve, curve2, fake], #[mint, junk], #[aliceTok, malTok, malJunk], #[auth, auth2], #[splTokenProgId, systemProgId, yesMan]]
def everything : Array Pubkey := kinds.foldl (· ++ ·) #[]
def swap (ms : List TxAccMeta) : Gen (List TxAccMeta) := do
  let i ← below ms.length
  let old := ms[i]!.key
  let how ← below 10
  let new ← if how < 7 then pick ((kinds.find? (·.contains old)).getD everything) else if how < 9 then pick everything else pick (ms.map (·.key)).toArray
  return ms.set i ⟨new, ms[i]!.isWritable⟩
def gen (s : St) : Gen Tx := do
  let own ← chance 25
  let least ← pick #[0, 0, 0, 0, 1, 1_000, 5_000_000, 300_000_000]
  let base ← match ← below 10 with
    | 0 => do pure (initOf .mallory curve2 junk (← pick #[cap, 2_000_000_000]) (← pick #[0, 100, 1000, 10000]))
    | 1 | 2 | 3 | 4 => do
      let n ← pick #[1, 50, 1_000_000, 10_000_000, (lam s.accts mal).toUInt64]
      pure (if own then buy .mallory mal curve2 auth2 junk malJunk n least else buy .mallory mal curve auth mint malTok n least)
    | _ => do
      let t := if own then malJunk else malTok
      let n ← pick #[(has s.accts t).toUInt64, (has s.accts t).toUInt64, (has s.accts t / 2).toUInt64, 1, 100_000_000]
      pure (if own then sell .mallory mal curve2 junk malJunk n least else sell .mallory mal curve mint malTok n least)
  let ms ← if ← chance 35 then swap base.ms else pure base.ms
  let ms ← if ← chance 10 then swap ms else pure ms
  return { base with ms }
/-- Ordinary traffic: Alice opens the curve and buys. -/
def prologue : List Tx := [initOf .alice curve mint cap 100, buy .alice alice curve auth mint aliceTok 10_000_000 0]
def simpler (t : Tx) : List Tx := if t.op == 0 then [] else if t.args.getD 1 0 != 0 then [{ t with args := [t.args.headD 0, 0] }] else []
def shape (s : St) : UInt64 :=
  let size (n : Nat) : Nat := if n == 0 then 0 else if n < 1_000_000 then 1 else if n < 100_000_000 then 2 else 3
  let as := s.accts
  hash (size (has as malTok), size (has as malJunk), lam as mal == rich.toNat, size (lam as mal), size (field as curve 56), (get as curve2).any (byteArrayRead ·.data 0 == 1), size (field as curve2 56))
def model (dispatch : Ptr → SolanaM Unit) : Model St Tx where
  step s t := (run dispatch s t).toOption
  gen := gen
  shape := shape
  broken := broken
  key s := hashAccts s.accts (hash s.seen.length)
  simpler := simpler
end Breaker.World
