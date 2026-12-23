import World
import Amm
open Breaker Breaker.World LeanSVM LeanSVM.Verify
def dispatch := Examples.Amm.entrypoint

/-- One line per transaction, so that another build can replay it. -/
def enc (t : Tx) : String := s!"T A {if t.who == .alice then 0 else 1} {t.op} | {" ".intercalate (t.ms.map fun m => s!"{m.key.w0} {if m.isWritable then 1 else 0}")} | {" ".intercalate (t.args.map toString)}"
def nums (s : String) : List Nat := (s.splitOn " ").filterMap (·.toNat?)
def dec (s : String) : Option Tx := match s.splitOn "|" with
  | [a, b, c] => do
    let [who, op] := nums a | none
    let rec go : List Nat → Option (List TxAccMeta)
      | x :: w :: t => do return ⟨← (names.map (·.1)).find? (·.w0.toNat == x), w == 1⟩ :: (← go t)
      | _ => some []
    if op == 0 then return openPool
    return ⟨if who == 0 then .alice else .mallory, op.toUInt8, ← go (nums b), (nums c).map (·.toUInt64), .empty⟩
  | _ => none

def main (args : List String) : IO Unit := do
  if args == ["diag"] then
    let mut s : St := {}
    let mut i := 0
    for t in prologue do
      i := i + 1
      match run dispatch s t with
      | .ok s' => s := s'; IO.println s!"step {i} OK: {t.show}"
      | .error e => IO.println s!"step {i} REJECTED err {e}: {t.show}"; return
    IO.println "prologue fully accepted"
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
  let r ← m.search {} prologue (n 2 8) (n 0 20000) (n 1 1).toUInt64 fun i a b t => do
    if args.contains "tree" then IO.eprintln s!"N {i} {a.getD 0} {b} {t.op}"
  let ms := (← IO.monoMsNow) - t0
  match r.found with
  | none => IO.println s!"nothing found: {r.tried} transactions tried, {r.accepted} accepted, {r.states} states, {ms} ms"
  | some f =>
    IO.println s!"BROKEN: {f.name}\n{f.what}\n"
    let mut i := 0
    for t in f.trace do i := i + 1; IO.println s!"{i}. {t.show}"
    IO.println s!"\n{r.tried} transactions tried, {r.states} states, {ms} ms"
    for t in f.trace do IO.println (enc t)
