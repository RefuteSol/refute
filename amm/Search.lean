import Std.Data.HashSet
import Std.Data.HashMap
/-! Search for a sequence of transactions that breaks a promise, and cut it down.
Knows nothing about Solana: a `Model` says how a step runs, what can be tried and when a promise is broken. -/
namespace Breaker

/-- xorshift64*, so that a seed gives the same search on every machine -/
structure Rng where s : UInt64
def Rng.next (r : Rng) : UInt64 × Rng :=
  let x := r.s ^^^ (r.s >>> 12); let x := x ^^^ (x <<< 25); let x := x ^^^ (x >>> 27)
  (x * 0x2545F4914F6CDD1D, ⟨x⟩)
def Rng.below (r : Rng) (n : Nat) : Nat × Rng := let (x, r) := r.next; ((x >>> 11).toNat % max n 1, r)
abbrev Gen := StateM Rng
def below (n : Nat) : Gen Nat := fun r => r.below n
def pick {α} [Inhabited α] (xs : Array α) : Gen α := return xs[← below xs.size]!
def chance (percent : Nat) : Gen Bool := return (← below 100) < percent

structure Model (σ τ : Type) where
  /-- what one transaction does; none if the program rejects it -/
  step : σ → τ → Option σ
  gen : σ → Gen τ
  /-- the promises that do not hold here: a name and what is wrong -/
  broken : σ → Array (String × String)
  key : σ → UInt64
  /-- a coarse picture of a state: the search spends the same effort on each -/
  shape : σ → UInt64
  simpler : τ → List τ

variable {σ τ : Type} [Inhabited σ] [Inhabited τ]

/-- Every step has to be accepted. -/
def Model.replay (m : Model σ τ) (s : σ) (ts : List τ) : Option σ := ts.foldlM m.step s
def Model.breaks (m : Model σ τ) (s : σ) (name : String) (ts : List τ) : Bool :=
  match m.replay s ts with | some e => (m.broken e).any (·.1 == name) | none => false

/-- Leave out runs of steps, then single ones, then make each step simpler, until nothing can go. -/
partial def Model.shrink (m : Model σ τ) (s : σ) (name : String) (ts : List τ) : List τ := Id.run do
  for n in [ts.length / 2, 3, 2, 1] do
    if n == 0 then continue
    for i in [0:ts.length] do
      let c := ts.take i ++ ts.drop (i + n)
      if c.length < ts.length && m.breaks s name c then return m.shrink s name c
  for i in [0:ts.length] do
    for t in m.simpler ts[i]! do
      let c := ts.set i t
      if m.breaks s name c then return m.shrink s name c
  return ts

structure Found (τ : Type) where
  name : String
  what : String
  trace : List τ

structure Result (τ : Type) where
  found : Option (Found τ)
  tried : Nat
  accepted : Nat
  states : Nat

/-- Grow a tree of reachable states. States with the same shape share their tries, and the shape that was tried least comes next, so that
rare situations deep in the tree get as much attention as the many ordinary ones. `prologue` is ordinary traffic; the search starts after it,
and now and then after an earlier step of it. -/
partial def Model.search (m : Model σ τ) (start : σ) (prologue : List τ) (depth budget : Nat) (seed : UInt64) (note : Nat → Option UInt64 → UInt64 → τ → IO Unit := fun _ _ _ _ => pure ()) : IO (Result τ) := do
  let mut groups : Array (Array (σ × List τ)) := #[]
  let mut tries : Array Nat := #[]
  let mut index : Std.HashMap UInt64 Nat := {}
  let mut seen : Std.HashSet UInt64 := {}
  let mut cur := start; let mut past := []
  let mut first := #[(cur, past)]
  for t in prologue do
    let some s' := m.step cur t | throw (IO.userError s!"step {past.length + 1} of the ordinary traffic is rejected")
    if let some (n, w) := (m.broken s')[0]? then return ⟨some ⟨n, w, (t :: past).reverse⟩, 0, 0, 0⟩
    note 0 (some (m.key cur)) (m.key s') t
    cur := s'; past := t :: past
    first := first.push (cur, past); seen := seen.insert (m.key cur)
  let base := past.length
  index := index.insert (m.shape cur) 0; groups := #[#[(cur, past)]]; tries := #[0]
  let mut rng : Rng := ⟨seed * 0x9E3779B97F4A7C15 + 1⟩
  let mut accepted := 0
  -- a state just reached is followed for some tries, so that a chain of steps can grow
  let mut follow : Option (σ × List τ) := none
  let mut left := 0
  for i in [0:budget] do
    let mut g := 0
    for j in [0:tries.size] do if tries[j]! < tries[g]! then g := j
    let (early, r) := (chance 5).run rng
    let ((s, before), r) := match follow with
      | some x => if left > 0 then (x, r) else (pick (if early then first else groups[g]!)).run r
      | none => (pick (if early then first else groups[g]!)).run r
    if left > 0 then left := left - 1 else unless early do tries := tries.modify g (· + 1)
    let (t, r) := (m.gen s).run r
    rng := r
    let some s' := m.step s t | continue
    accepted := accepted + 1
    let k := m.key s'
    if seen.contains k then continue
    seen := seen.insert k
    note i (some (m.key s)) k t
    if let some (name, _) := (m.broken s')[0]? then
      let short := m.shrink start name (t :: before).reverse
      let what := ((m.replay start short).bind fun e => (m.broken e).find? (·.1 == name)).elim "" (·.2)
      return ⟨some ⟨name, what, short⟩, i + 1, accepted, seen.size⟩
    if before.length + 1 ≥ base + depth then continue
    let shape := m.shape s'
    if index[shape]?.isNone then follow := some (s', t :: before); left := 25
    match index[shape]? with
    | some h => groups := groups.modify h (·.push (s', t :: before))
    | none =>
      -- a new shape starts level with the others and not with a debt of tries
      index := index.insert shape groups.size; groups := groups.push #[(s', t :: before)]; tries := tries.push (tries[g]! - 20)
  return ⟨none, budget, accepted, seen.size⟩
end Breaker
