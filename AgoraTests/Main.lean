import Agora

/-!
# Test driver

Run with `lake test`. Each check is a name and a boolean; the driver reports
every failure and exits non-zero if there was one.
-/

open Agora

def checks : List (String × Bool) :=
  [ ("notional multiplies price by quantity", notional 1250 4 == 5000),
    ("formatCents pads the fraction", formatCents 12305 == "123.05"),
    ("formatCents keeps the sign", formatCents (-7) == "-0.07"),
    ("formatCents of zero", formatCents 0 == "0.00") ]

-- Facts the compiler can check once and for all.
example : notional 100 0 = 0 := by decide

def main : IO UInt32 := do
  let failures := checks.filter (!·.2)
  for (name, _) in failures do
    IO.eprintln s!"FAIL: {name}"
  IO.println s!"{checks.length - failures.length}/{checks.length} checks passed"
  return if failures.isEmpty then 0 else 1
