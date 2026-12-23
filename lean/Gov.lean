import Svm
import Percolator.Governance.Impl.Layout
/-! Percolator's governance program: who acts, what they can send, and what is promised.
The promises speak about people, coins and votes that were accepted. They do not mention any check of the program. -/
namespace Breaker.Gov
open LeanSVM LeanSVM.Verify LeanSVM.Svm.WitnessKit Percolator.GovernanceModule Breaker Breaker.Svm

/-! ### Accounts. Alice and Bob are honest. Mallory has two wallets, two escrows of her own, a realm of her own for a coin that is worth
nothing, and accounts of a program of her own, with any content. -/
def k (n : UInt64) : Pubkey := ⟨n, n * 7 + 1, n * 11 + 2, n * 13 + 3⟩
def pid := k 1000
def evil := k 666
def realm := k 1
def realm2 := k 4
def mint := k 2
def vault := k 3
def alice := k 10
def aliceTok := k 11
def aliceEsc := k 12
def bobTok := k 21
def mal := k 30
def malTok := k 31
def malEsc := k 32
def malEscB := k 33
def mal2 := k 40
def mal2Tok := k 41
def mal2Esc := k 42
def prop1 := k 50
def prop2 := k 51
def junkMint := k 60
def junkTok := k 61
def fakeRealm := k 62
def fakeEsc := k 63
def fakeProp := k 64
/-- Anyone can open a token account in the name of the escrow authority. -/
def vault2 := k 65
def vaultJ := k 66
def escAuth2 := pda (u32ToLeBytes TAG_GOV_ESCROW ++ pubkeyToBytes realm2) pid
def escAuth := pda (u32ToLeBytes TAG_GOV_ESCROW ++ pubkeyToBytes realm) pid
def rec (p v : Pubkey) := pda (u32ToLeBytes TAG_GOV_VOTE ++ pubkeyToBytes p ++ pubkeyToBytes v) pid
def props := #[prop1, prop2]
def recs : Array (Pubkey × Pubkey × Pubkey) := props.flatMap fun p => #[alice, mal, mal2].map fun v => (p, v, rec p v)

def supply : UInt64 := 1000
def names : List (Pubkey × String) := [(realm, "realm"), (mint, "mint"), (vault, "vault"), (alice, "Alice"), (aliceTok, "Alice's tokens"),
  (aliceEsc, "Alice's escrow"), (bobTok, "Bob's tokens"), (mal, "Mallory"), (malTok, "Mallory's tokens"), (malEsc, "Mallory's escrow"),
  (mal2, "Mallory-2"), (mal2Tok, "Mallory-2's tokens"), (mal2Esc, "Mallory-2's escrow"), (prop1, "proposal A"), (prop2, "proposal B"),
  (junkMint, "worthless mint"), (junkTok, "worthless tokens"), (fakeRealm, "forged realm"), (fakeEsc, "forged escrow"), (fakeProp, "forged proposal"), (vault2, "a second vault"),
  (escAuth, "escrow authority"), (realm2, "Mallory's realm"), (malEscB, "Mallory's second escrow"), (vaultJ, "vault of Mallory's realm"), (escAuth2, "authority of Mallory's realm"), (splTokenProgId, "token program"), (systemProgId, "system program")]
def nameOf (x : Pubkey) : String := match names.lookup x with
  | some n => n
  | none => match recs.find? (·.2.2 == x) with | some (p, v, _) => s!"vote record of {(names.lookup v).get!} on {(names.lookup p).get!}" | none => "?"

def tok (key mint owner : Pubkey) (n : UInt64) : Pubkey × ChainAcct :=
  (key, ⟨key, splTokenProgId, 2_000_000, patchFieldList 165 [(0, pubkeyToBytes mint), (32, pubkeyToBytes owner), (64, u64ToLeBytes n), (108, [1])], false⟩)
def mintAcct (key : Pubkey) : Pubkey × ChainAcct :=
  (key, ⟨key, splTokenProgId, 2_000_000, patchFieldList 82 [(36, u64ToLeBytes supply), (44, [6, 1])], false⟩)
def blank (key owner : Pubkey) (size : UInt64) (fields : List (Nat × List UInt8) := []) : Pubkey × ChainAcct :=
  (key, ⟨key, owner, 2_000_000, patchFieldList size.toNat fields, false⟩)
def wallet (key : Pubkey) : Pubkey × ChainAcct := (key, ⟨key, systemProgId, 50_000_000, .empty, false⟩)
def prog (key : Pubkey) : Pubkey × ChainAcct := (key, ⟨key, k 9999, 1, .empty, true⟩)

def genesis : Accts := [blank realm pid GovRealm.size, mintAcct mint, tok vault mint escAuth 0,
  wallet alice, tok aliceTok mint alice 300, blank aliceEsc pid VoteEscrow.size, tok bobTok mint (k 20) 300,
  wallet mal, tok malTok mint mal 400, blank malEsc pid VoteEscrow.size, blank malEscB pid VoteEscrow.size, blank realm2 pid GovRealm.size, tok vaultJ junkMint escAuth2 0, wallet mal2, tok mal2Tok mint mal2 0, blank mal2Esc pid VoteEscrow.size,
  blank prop1 pid GovProposal.size, blank prop2 pid GovProposal.size,
  tok vault2 mint escAuth 0, mintAcct junkMint, tok junkTok junkMint mal 1000,
  blank fakeRealm evil GovRealm.size [(0, u32ToLeBytes GOV_REALM_MAGIC), (8, pubkeyToBytes mint), (40, u64ToLeBytes 1), (56, pubkeyToBytes malTok)],
  blank fakeEsc evil VoteEscrow.size [(0, u32ToLeBytes GOV_ESCROW_MAGIC), (8, pubkeyToBytes realm), (40, pubkeyToBytes mal), (72, u64ToLeBytes 1000), (80, u64ToLeBytes 1000000)],
  blank fakeProp evil GovProposal.size [(0, u32ToLeBytes GOV_PROP_MAGIC), (8, pubkeyToBytes realm), (120, u64ToLeBytes 1000000)],
  prog splTokenProgId, prog systemProgId]

/-! ### Transactions -/
inductive Who | alice | mallory deriving BEq, Repr
inductive Tx
  | wait (slot : UInt64)
  | call (who : Who) (op : UInt8) (ms : List TxAccMeta) (args : List UInt64) (tail : List UInt8 := [])
instance : Inhabited Tx := ⟨.wait 0⟩
def Who.keys : Who → List Pubkey
  | .alice => [Gov.alice, aliceEsc, realm]
  | .mallory => [mal, mal2, malEsc, malEscB, mal2Esc, prop1, prop2, realm2]
def opName (n : UInt8) : String := #["InitGovRealm", "LockVoteCoins", "UnlockVoteCoins", "CreateProposal", "CastVote", "FinalizeProposal",
  "AllocVoteRecord", "CloseVoteEscrow", "CloseVoteRecord", "CloseProposal"][n.toNat]?.getD s!"op {n}"
def Tx.show : Tx → String
  | .wait s => s!"time passes until slot {s}"
  | .call w op ms args _ =>
    let n := if op == 1 || op == 2 then s!" {args.headD 0} coins" else ""
    s!"{if w == .alice then "Alice" else "Mallory"}: {opName op}{n} ({", ".intercalate (ms.map (nameOf ·.key))})"
def Tx.ix : Tx → ByteArray
  | .wait _ => .empty
  | .call _ op _ args tail => ⟨(op :: (if op == 3 then [0, 0] else []) ++ args.flatMap u64ToLeBytes ++ tail).toArray⟩

structure Vote where
  prop : Pubkey
  id : UInt64
  voter : Pubkey
  deriving BEq
structure St where
  accts : Accts := genesis
  slot : UInt64 := 10
  votes : List Vote := []
  /-- what was seen while a transaction ran -/
  seen : List (String × String) := []
instance : Inhabited St := ⟨{}⟩

def live (s : St) (key : Pubkey) (magic : UInt32) : Option ByteArray := do
  let a ← get s.accts key
  if a.owner == pid && byteArrayReadU32 a.data 0 == magic then some a.data else none
def amountOf (s : St) (t : Pubkey) : Nat := ((get s.accts t).map (·.splAmount.toNat)).getD 0
def escrows := [aliceEsc, malEsc, malEscB, mal2Esc]

/-- A vote as an onlooker sees it: a proposal's count went up in a transaction. -/
def observe (s : St) (who : Who) (op : UInt8) (ms : List TxAccMeta) (after : Accts) : St := Id.run do
  let mut t := { s with accts := after }
  for p in props do
    if let (some a, some b) := (live s p GOV_PROP_MAGIC, live t p GOV_PROP_MAGIC) then
      if op == 4 && u64 b 136 != u64 a 136 then
        let v : Vote := ⟨p, u64 a 40, ((ms[3]?).map (·.key)).getD default⟩
        if s.votes.contains v then t := { t with seen := ("one vote each", s!"{nameOf v.voter} voted twice on {nameOf p}") :: t.seen }
        if s.slot ≥ u64 a 120 then t := { t with seen := ("votes end on time", s!"a vote was counted at slot {s.slot}, after the end at {u64 a 120}") :: t.seen }
        if v.voter == alice && who != .alice then t := { t with seen := ("nobody votes for you", "Alice's vote was cast without her signature") :: t.seen }
        t := { t with votes := v :: t.votes }
  for p in props do
    if let some a := live s p GOV_PROP_MAGIC then
      if (live t p GOV_PROP_MAGIC).isNone then
        if s.slot < u64 a 120 + 50 then t := { t with seen := ("a proposal stays until it is decided", s!"{nameOf p} was closed at slot {s.slot}, but it could pass until {u64 a 120 + 50}") :: t.seen }
        if byteArrayRead a 4 == 1 then t := { t with seen := ("a passed proposal stays", s!"{nameOf p} had passed and was closed") :: t.seen }
  if who != .alice then
    -- lamports sent to her address do no harm; an escrow made there by somebody else does
    if (live s aliceEsc GOV_ESCROW_MAGIC).isNone && (live t aliceEsc GOV_ESCROW_MAGIC).isSome then
      t := { t with seen := ("only you touch your accounts", "Mallory took over Alice's new escrow account") :: t.seen }
    for (x, m) in [(aliceEsc, GOV_ESCROW_MAGIC)] ++ (recs.toList.filter (·.2.1 == alice)).map (fun r => (r.2.2, GOV_VOTE_MAGIC)) do
      if let some a := live s x m then
        if (get after x).map (·.data) != some a then
          t := { t with seen := ("only you touch your accounts", s!"Mallory changed {nameOf x}") :: t.seen }
  return t

def run (dispatch : Ptr → SolanaM Unit) (s : St) : Tx → Except UInt64 St
  | .wait n => if n > s.slot then .ok { s with slot := n } else .error 1
  | t@(.call who op ms _ _) => do
    let after ← exec dispatch pid s.accts s.slot ms who.keys t.ix
    return observe s who op ms after

/-! ### Promises -/
def coins (v : Pubkey) : Nat × String := if v == alice then (300, "Alice") else (400, "Mallory")
def broken (s : St) : Array (String × String) := Id.run do
  let mut out := s.seen.toArray
  let held := (escrows.filterMap fun e => ((live s e GOV_ESCROW_MAGIC).filter fun d => key32 d 8 == realm).map fun d => (u64 d 72).toNat).sum
  if amountOf s vault < held then out := out.push ("locked coins are all there", s!"the vault holds {amountOf s vault} coins, but {held} are owed")
  let hers := amountOf s aliceTok + (((live s aliceEsc GOV_ESCROW_MAGIC).filter fun d => key32 d 40 == alice).map fun d => (u64 d 72).toNat).getD 0
  if hers < 300 then out := out.push ("nobody loses coins", s!"Alice had 300 coins and has {hers} left")
  for p in props do
    if let some d := live s p GOV_PROP_MAGIC then
      let people := ((s.votes.filter fun v => v.prop == p && v.id == u64 d 40).map fun v => coins v.voter).eraseDups
      let most := (people.map (·.1)).sum
      let yes := (u64 d 136).toNat
      if yes > most then out := out.push ("one coin, one vote", s!"{nameOf p} has {yes} votes, but its voters own {most} coins")
      if byteArrayRead d 4 == 1 && 2 * most ≤ supply.toNat then
        out := out.push ("a majority decides", s!"{nameOf p} passed, but its voters own {most} of {supply} coins")
  return out

/-! ### What can be tried: an ordinary call by a random person, now and then with other accounts in some places -/
def w (x : Pubkey) : TxAccMeta := ⟨x, true⟩
def r (x : Pubkey) : TxAccMeta := ⟨x, false⟩
def esc (v : Pubkey) := if v == alice then aliceEsc else if v == mal then malEsc else mal2Esc
def toks (v : Pubkey) := if v == alice then aliceTok else if v == mal then malTok else mal2Tok
def lock (who : Who) (v : Pubkey) (n : UInt64) : Tx := .call who 1 [r realm, w (esc v), r v, w (toks v), r mint, w vault, r splTokenProgId] [n]
def unlock (who : Who) (v to : Pubkey) (n : UInt64) : Tx := .call who 2 [r realm, w (esc v), r v, w to, r mint, w vault, r escAuth, r splTokenProgId] [n]
def create (p : Pubkey) : Tx := .call .mallory 3 [w realm, w p, r mint] [1] (pubkeyToBytes (k 70) ++ pubkeyToBytes (k 71))
def vote (who : Who) (p v : Pubkey) : Tx := .call who 4 [w p, w (esc v), w (rec p v), r v] []
def alloc (who : Who) (payer p v : Pubkey) : Tx := .call who 6 [w payer, w (rec p v), r systemProgId] [1_500_000] (pubkeyToBytes p ++ pubkeyToBytes v)

def kinds : List (Array Pubkey) := [#[alice, mal, mal2], #[aliceEsc, malEsc, malEscB, mal2Esc, fakeEsc], #[aliceTok, malTok, mal2Tok, bobTok, vault, vault2, junkTok, vaultJ],
  #[mint, junkMint], #[realm, fakeRealm, realm2], #[prop1, prop2, fakeProp], recs.map (·.2.2)]
def everything : Array Pubkey := (kinds.foldl (· ++ ·) #[])

def swap (ms : List TxAccMeta) : Gen (List TxAccMeta) := do
  let i ← below ms.length
  let old := ms[i]!.key
  let how ← below 10
  let new ← if how < 7 then pick ((kinds.find? (·.contains old)).getD everything) else if how < 9 then pick everything else pick (ms.map (·.key)).toArray
  return ms.set i ⟨new, ms[i]!.isWritable⟩

def gen (s : St) : Gen Tx := do
  let ends := props.filterMap fun p => (live s p GOV_PROP_MAGIC).map (u64 · 120)
  if ← chance 12 then
    let later := (ends.flatMap fun e => #[e, e + 1, e + 50, e + 51]).filter (· > s.slot)
    if later.isEmpty then return .wait (s.slot + 10) else return .wait (← pick later)
  let honest ← chance 15
  let who := if honest then Who.alice else .mallory
  let v ← if honest then pure alice else pick #[mal, mal, mal2, mal2, alice]
  let p ← if ← chance 80 then pure prop1 else pick props
  -- she uses either of her escrows, and sometimes her own realm
  let e ← if v == mal && !honest then pick #[malEsc, malEsc, malEscB] else pure (esc v)
  let own ← if v == mal && !honest then chance 30 else pure false
  let locked := (((live s e GOV_ESCROW_MAGIC).map (u64 · 72)).getD 0)
  let base ← match ← below 10 with
    | 0 | 1 => do
      let n ← if ← chance 10 then pure 1 else pure (amountOf s (toks v)).toUInt64
      pure (if own then .call who 1 [r realm2, w e, r v, w junkTok, r junkMint, w vaultJ, r splTokenProgId] [1000]
        else .call who 1 [r realm, w e, r v, w (toks v), r mint, w vault, r splTokenProgId] [n])
    | 2 | 3 => do
      let to ← if honest then pure aliceTok else pick #[malTok, mal2Tok, mal2Tok]
      let n ← pick #[locked, locked, locked, 300, 1]
      pure (if own then .call who 2 [r realm2, w e, r v, w junkTok, r junkMint, w vaultJ, r escAuth2, r splTokenProgId] [n]
        else .call who 2 [r realm, w e, r v, w to, r mint, w vault, r escAuth, r splTokenProgId] [n])
    | 4 => pure (create p)
    | 5 | 6 => pure (.call who 4 [w p, w e, w (rec p v), r v] [])
    | 7 => do pure (.call who 5 [w p, r realm, r mint] [])
    | 8 => if ← chance 50 then pure (.call who 7 [w e, r v, w v] []) else pure (.call who 8 [w (rec p v), r p, r v, w v] [])
    | _ => if ← chance 50 then pure (.call who 9 [w p, r realm, w mal] []) else pure (alloc who v p v)
  if honest then return base
  let .call _ op ms args tail := base | return base
  let ms ← if ← chance 35 then swap ms else pure ms
  let ms ← if ← chance 10 then swap ms else pure ms
  return .call who op ms args tail

/-- Ordinary traffic: a realm, Mallory's own realm, a proposal, everybody's vote record, and Alice's coins in escrow. -/
def prologue : List Tx := [.call .alice 0 [w realm, r mint, r vault, r splTokenProgId] [50],
  .call .mallory 0 [w realm2, r junkMint, r vaultJ, r splTokenProgId] [1], create prop1] ++
  [alice, mal, mal2].map (fun v => alloc .mallory mal prop1 v) ++ [lock .alice alice 300]

def simpler : Tx → List Tx
  | .wait n => [.wait 60, .wait 61, .wait 110].filter fun | .wait m => m < n | _ => false
  | _ => []

/-- Who holds and has locked a real amount, who voted, whose vote record is open, what has passed, and which windows are open. -/
def shape (s : St) : UInt64 :=
  let size (n : Nat) : Nat := if n == 0 then 0 else if n < 100 then 1 else if n ≤ 400 then 2 else 3
  let e := escrows.map fun e => ((live s e GOV_ESCROW_MAGIC).map fun d => (size (u64 d 72).toNat, key32 d 8 == realm, decide (s.slot < u64 d 80)))
  let c := [aliceTok, malTok, mal2Tok].map fun t => size (amountOf s t)
  let p := props.toList.map fun p => (live s p GOV_PROP_MAGIC).map fun d =>
    (byteArrayRead d 4, decide (s.slot < u64 d 120), decide (s.slot < u64 d 120 + 50), (s.votes.filter fun v => v.prop == p && v.id == u64 d 40).length)
  let r := recs.toList.map fun r => ((get s.accts r.2.2).any (·.owner == pid), (live s r.2.2 GOV_VOTE_MAGIC).isSome)
  hash (e, c, p, r)

def model (dispatch : Ptr → SolanaM Unit) : Model St Tx where
  step s t := (run dispatch s t).toOption
  gen := gen
  shape := shape
  broken := broken
  key s := hashAccts s.accts (mixHash s.slot (hash (s.votes.length, s.seen.length)))
  simpler := simpler
end Breaker.Gov
