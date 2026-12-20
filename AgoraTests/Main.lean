import AgoraTests.Basics
import AgoraTests.Rules
import AgoraTests.Market
import AgoraTests.Property
import AgoraTests.Economy
import AgoraTests.Perf
import AgoraTests.Server
import AgoraTests.Auth

/-!
# Test driver

Run with `lake test`. Every test is run; failures are reported and the exit code is non-zero if
there was one.
-/

open AgoraTests

def allTests : List Test :=
  Basics.tests ++ Rules.tests ++ Market.tests ++ Economy.tests ++ Property.tests ++ Perf.tests ++
  ServerTests.tests ++ AuthTests.tests

def main : IO UInt32 := do
  let mut failures := 0
  for t in allTests do
    try
      t.run
    catch e =>
      failures := failures + 1
      IO.eprintln s!"FAIL: {t.name}\n  {e}"
  IO.println s!"{allTests.length - failures}/{allTests.length} tests passed"
  return if failures == 0 then 0 else 1
