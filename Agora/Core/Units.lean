/-!
# Units and integer arithmetic (docs/design.md §3.1, §4.1)

Money is an integer number of cents, shares are natural numbers, prices are cents per share
(at least 1), rates are basis points. Every division in the engine goes through `floorDiv` or
`ceilDiv` so that its rounding is visible at the call site.
-/

namespace Agora

/-- An amount of play money in cents. Signed, so that deltas can be expressed; balances are kept
non-negative by the engine's invariants (the central bank's cash may be negative). -/
abbrev Cents := Int

/-- A number of shares. -/
abbrev Shares := Nat

/-- A price in cents per share; valid prices are `1 ≤ p ≤ maxPrice` and on the tick grid. -/
abbrev Price := Nat

/-- A rate in basis points (1/10 000). -/
abbrev Bps := Nat

/-- World time: milliseconds since the Unix epoch (§5.6). -/
abbrev Time := Int

/-- The bound the engine keeps every balance within (§3.1): `2⁵⁰` cents. -/
def maxAmountCents : Int := 2 ^ 50

/-- The highest valid price: A$ 1 000 000.00 (§4.1). -/
def maxPrice : Nat := 100000000

/-- `⌊a / b⌋` for non-negative operands. -/
def floorDiv (a b : Nat) : Nat := a / b

/-- `⌈a / b⌉` for non-negative operands (`0` when `b = 0`). -/
def ceilDiv (a b : Nat) : Nat := if b = 0 then 0 else (a + b - 1) / b

/-- `⌈ amount · bps / 10 000 ⌉`: how every fee is computed (§3.8). -/
def bpsCeil (amount : Nat) (bps : Bps) : Nat := ceilDiv (amount * bps) 10000

/-- `⌊ amount · bps / 10 000 ⌋`. -/
def bpsFloor (amount : Nat) (bps : Bps) : Nat := floorDiv (amount * bps) 10000

/-- The tick size of a price (§4.1). -/
def tick (p : Nat) : Nat :=
  if p < 10000 then 1 else if p < 100000 then 5 else 10

/-- A price is valid iff it is in `[1, maxPrice]` and a multiple of its tick. -/
def validPrice (p : Nat) : Bool :=
  1 ≤ p && p ≤ maxPrice && p % tick p == 0

/-- The largest valid price `≤ x`, clamped to `[1, maxPrice]` (§4.1). -/
def roundDown (x : Nat) : Nat :=
  if x < 1 then 1
  else if x ≥ maxPrice then maxPrice
  else x - x % tick x

/-- The smallest valid price `≥ x`, clamped to `[1, maxPrice]` (§4.1). Between 99 996 and 99 999
this is 100 000: the multiple of 5 above them is also a multiple of 10. -/
def roundUp (x : Nat) : Nat :=
  if x < 1 then 1
  else if x ≥ maxPrice then maxPrice
  else
    let t := tick x
    if x % t == 0 then x else x + (t - x % t)

/-- The valid price right after `p` (for `p < maxPrice`). -/
def nextPrice (p : Nat) : Nat := roundUp (p + 1)

/-- The valid price right before `p` (for `p > 1`). -/
def prevPrice (p : Nat) : Nat := roundDown (p - 1)

/-- The trade fee `⌈ notional · bps / 10 000 ⌉` (§3.8). -/
def fee (bps : Bps) (notional : Nat) : Nat := bpsCeil notional bps

/-- The cash a buy order reserves per share at limit `limit`: the limit plus the trade fee of one
share at the limit, rounded up. Because `⌈q·x⌉ ≤ q·⌈x⌉`, this covers the fee of every fill,
however the order is split (design §4.2, Clarification). -/
def reservePerShare (feeBps : Bps) (limit : Price) : Nat := limit + fee feeBps limit

/-- `⌊ x · (10 000 + bps) / 10 000 ⌋`. -/
def scaleUpFloor (x : Nat) (bps : Nat) : Nat := floorDiv (x * (10000 + bps)) 10000

/-- `⌈ x · (10 000 − bps) / 10 000 ⌉` (`0` if `bps ≥ 10 000`). -/
def scaleDownCeil (x : Nat) (bps : Nat) : Nat := ceilDiv (x * (10000 - bps)) 10000

/-- A price band `[lo, hi]` of valid prices around `ref` (§4.3). Empty if `lo > hi`. -/
structure Band where
  lo : Nat
  hi : Nat
  deriving Repr, BEq, Inhabited

/-- `[roundUp ⌈ref·(10 000 − bps)/10 000⌉, roundDown ⌊ref·(10 000 + bps)/10 000⌋]`. -/
def Band.around (ref : Nat) (bps : Nat) : Band :=
  { lo := roundUp (scaleDownCeil ref bps), hi := roundDown (scaleUpFloor ref bps) }

def Band.contains (b : Band) (p : Nat) : Bool := b.lo ≤ p && p ≤ b.hi

/-- Format cents as a decimal amount, e.g. `12345 ↦ "123.45"`. -/
def formatCents (c : Cents) : String :=
  let sign := if c < 0 then "-" else ""
  let a := c.natAbs
  let frac := toString (a % 100)
  s!"{sign}{a / 100}.{if frac.length < 2 then "0" ++ frac else frac}"

/-- The value of `qty` shares at `price` cents each. -/
def notional (price : Price) (qty : Shares) : Nat := price * qty

end Agora
