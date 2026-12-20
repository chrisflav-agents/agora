import Agora.Core.Book

/-!
# Continuous matching (§4.7.2), self-trade prevention (§4.7.3) and bands (§4.7.5)

`planMatch` decides, on a snapshot of the state, what an incoming order does: which resting
orders it trades with (price-time priority, at the resting price), which resting orders are
cancelled by self-trade prevention, and whether it hits a band and interrupts trading. The
engine turns the plan into events.
-/

namespace Agora

inductive MatchStep where
  /-- The resting order belongs to the same party: cancel it (`reason = selfTrade`). -/
  | selfTrade (resting : OrderId)
  | trade (resting : OrderId) (price qty : Nat)
  /-- The next match at `price` lies outside the static or dynamic band (§4.7.5). -/
  | interrupt (price : Nat)
  deriving Repr, BEq, Inhabited

/-- Whether a price lies within both bands of the continuous phase: `staticBandBps` around the
static reference and `dynamicBandBps` around the last execution price `last`. -/
def withinBands (s : WorldState) (inst : Instrument) (last price : Nat) : Bool :=
  let m := s.config.matching.continuous
  (Band.around inst.staticRef m.staticBandBps).contains price &&
    (Band.around last m.dynamicBandBps).contains price

/-- The plan for an incoming order `o` that has just taken effect. -/
def planMatch (s : WorldState) (o : Order) : Array MatchStep := Id.run do
  let some inst := s.instrument? o.symbol | return #[]
  let party := s.partyOf o.holder
  let mut rem := o.remaining
  let mut last := inst.refPrice
  let mut out := #[]
  for rid in inst.side o.side.opposite do
    if rem = 0 then break
    let some r := s.order? rid | continue
    let crosses := if o.side == .buy then r.limit ≤ o.limit else r.limit ≥ o.limit
    if !crosses then break
    if s.partyOf r.holder == party then
      out := out.push (.selfTrade rid)
      continue
    if !withinBands s inst last r.limit then
      out := out.push (.interrupt r.limit)
      break
    let q := min rem r.remaining
    out := out.push (.trade rid r.limit q)
    rem := rem - q
    last := r.limit
  return out

end Agora
