/- From ripsolve by Anatoly Yakovenko, lean/native/Mem.lean, Apache License 2.0. Unchanged below this line. -/
import LeanSVM.Runtime
import Lean.Data.PersistentHashMap

/-! A faster `SvmState.writeU8` for the native build of the machine, with the same meaning. The machine's memory is a function, and each written byte
is one more `if` around it, so a program that writes a thousand bytes reads slowly. Here the written bytes are kept in a map as long as one write
follows another; mem.c holds on to the last memory and its map. -/
namespace Ripsolve.Native
open LeanSVM

/-- the memory as one value and not as a function with one more argument -/
structure Mem where
  f : UInt64 → UInt8
instance : Inhabited Mem := ⟨⟨fun _ => 0⟩⟩

abbrev Written := Lean.PersistentHashMap UInt64 UInt8

@[export ripsolve_mem_empty] def empty (_ : Unit) : Written := {}
@[export ripsolve_mem_insert] def insert (m : Written) (a : UInt64) (v : UInt8) : Written := Lean.PersistentHashMap.insert m a v
@[export ripsolve_mem_read] def read (base : UInt64 → UInt8) (m : Written) (a : UInt64) : UInt8 :=
  match Lean.PersistentHashMap.find? m a with | some v => v | none => base a
@[export ripsolve_mem_close] def close (base : UInt64 → UInt8) (m : Written) : Mem := ⟨read base m⟩

@[extern "ripsolve_mem_write"] opaque write (m : UInt64 → UInt8) (a : UInt64) (v : UInt8) : Mem

@[export ripsolve_writeU8] def writeU8 (s : SvmState) (a : UInt64) (v : UInt8) : SvmState := {s with mem := (write s.mem a v).f}
end Ripsolve.Native
