/-!
# Basic quantities

Every amount in the engine is an integer: money in cents, shares in whole units
(docs/design.md §3.1). Nothing in the game core uses floating point.
-/

namespace Agora

/-- The version reported by `agora --version` and `GET /api/v1/health`. -/
def version : String := "0.1.0"

/-- An amount of play money in cents. Signed, so that deltas can be expressed;
balances are kept non-negative by the engine's invariants. -/
abbrev Cents := Int

/-- A number of shares. -/
abbrev Shares := Nat

/-- The value of `qty` shares at `price` cents each. -/
def notional (price : Cents) (qty : Shares) : Cents := price * qty

/-- Format cents as a decimal amount, e.g. `12345 ↦ "123.45"`. -/
def formatCents (c : Cents) : String :=
  let sign := if c < 0 then "-" else ""
  let a := c.natAbs
  let frac := toString (a % 100)
  s!"{sign}{a / 100}.{if frac.length < 2 then "0" ++ frac else frac}"

end Agora
