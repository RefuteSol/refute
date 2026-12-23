import Gov
import Percolator.GovernanceModule
open Breaker Breaker.Gov Percolator.GovernanceModule LeanSVM LeanSVM.Verify

/-- One line per transaction, so that another build can replay it. Keys as `w0`, looked up again. -/
def allKeys : List Pubkey := names.map (·.1) ++ recs.toList.map (·.2.2)
def enc : Tx → String
  | .wait n => s!"T W {n}"
  | .call w op ms args tail => s!"T C {if w == .alice then 0 else 1} {op} | {" ".intercalate (ms.map fun m => s!"{m.key.w0} {if m.isWritable then 1 else 0}")} | {" ".intercalate (args.map toString)} | {" ".intercalate (tail.map toString)}"
def nums (s : String) : List Nat := (s.splitOn " ").filterMap (·.toNat?)
def dec (s : String) : Option Tx :=
  if s.startsWith "T W" then (nums s)[0]?.map fun n => .wait n.toUInt64
  else match s.splitOn "|" with
    | [a, b, c, d] => do
      let [who, op] := nums a | none
      let rec go : List Nat → Option (List TxAccMeta)
        | x :: w :: t => do return ⟨← allKeys.find? (·.w0.toNat == x), w == 1⟩ :: (← go t)
        | _ => some []
      return .call (if who == 0 then .alice else .mallory) op.toUInt8 (← go (nums b)) ((nums c).map (·.toUInt64)) ((nums d).map (·.toUInt8))
    | _ => none

/-- Attacks written by hand, to test the model apart from the search. -/
def byHand : List (String × List Tx) :=
  let start := prologue
  [("move locked coins to a second wallet and vote again", start ++ [lock .mallory mal 400, vote .mallory prop1 mal, unlock .mallory mal mal2Tok 400,
      lock .mallory mal2 400, vote .mallory prop1 mal2]),
   ("close the vote record and vote again", start ++ [lock .mallory mal 400, vote .mallory prop1 mal,
      .call .mallory 8 [w (rec prop1 mal), r prop1, r mal, w mal] [], alloc .mallory mal prop1 mal, vote .mallory prop1 mal]),
   ("close a passed proposal", start ++ [lock .mallory mal 400, vote .mallory prop1 mal, vote .alice prop1 alice,
      .call .mallory 5 [w prop1, r realm, r mint] [], .wait 110, .call .mallory 9 [w prop1, r realm, w mal] []])]

def main (args : List String) : IO Unit := do
  if args == ["byhand"] then
    for (n, ts) in byHand do
      let mut s : St := {}; let mut i := 0; let mut out := ""
      for t in ts do
        i := i + 1
        if out == "" then match run dispatch s t with
          | .ok s' => s := s'
          | .error e => out := s!"step {i} of {ts.length} ({t.show}) is rejected with error {e}"
      IO.println s!"{n}: {if out != "" then out else if (broken s).isEmpty then "accepted, no promise broken" else s!"BROKEN {(broken s).map (·.2)}"}"
    return
  if let ["replay", file] := args then
    let mut s : St := {}; let mut i := 0
    for l in (← IO.FS.lines file).filter (·.startsWith "T ") do
      i := i + 1
      let some t := dec l | throw (IO.userError s!"cannot read {l}")
      match run dispatch s t with
      | .ok s' => s := s'
      | .error e => IO.println s!"step {i} is rejected with error {e}"; return
    IO.println (if (broken s).isEmpty then "every step is accepted and no promise is broken" else s!"BROKEN HERE TOO: {(broken s).map (·.1)}")
    return
  let n (i d : Nat) := ((args[i]?).bind (·.toNat?)).getD d
  let t0 ← IO.monoMsNow
  let m := model dispatch
  let r ← m.search {} prologue (n 2 8) (n 0 20000) (n 1 1).toUInt64
  let ms := (← IO.monoMsNow) - t0
  match r.found with
  | none => IO.println s!"nothing found: {r.tried} transactions tried, {r.accepted} accepted, {r.states} states, {ms} ms"
  | some f =>
    IO.println s!"BROKEN: {f.name}\n{f.what}\n"
    let mut i := 0
    for t in f.trace do i := i + 1; IO.println s!"{i}. {t.show}"
    IO.println s!"\n{r.tried} transactions tried, {r.states} states, {ms} ms"
    for t in f.trace do IO.println (enc t)
