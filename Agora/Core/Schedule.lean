import Agora.Core.State

/-!
# Schedule (§4.6, §4.7.1, §5.6)

`nextDue` names the next piece of work the engine has to do and when; `nextDeadline` is its
time, which the server sleeps until. Work due at the same time is done in a fixed order:
opening the world, speed-bump entries, bond maturities, drawing random auction ends, auction
clearings, arranging the season's final closing auction, phase changes, the world-day boundary,
house turns, the end of the season; within one kind by symbol.
-/

namespace Agora

inductive Due where
  | openWorld
  | bump (key : PendingKey) (action : PendingAction)
  /-- A bond reached its maturity (§3.7). -/
  | matureBond (key : MaturityKey) (holder : HolderId)
  /-- Draw the random end of the market-wide auction (call round, opening or closing). -/
  | drawMarket
  | clearMarket
  | drawVolatility (symbol : Symbol)
  | clearVolatility (symbol : Symbol)
  /-- Continuous mode: `closed → openingAuction` or `continuous → closingAuction`. -/
  | marketPhase
  | dayBoundary
  | houseTurn
  /-- Continuous mode, `endsAt − closingAuctionSeconds − randomEndSeconds`: arrange the final
  closing auction (§3.11 step 1). -/
  | finalClose
  /-- `endsAt` (§3.11). -/
  | endSeason
  deriving Repr, BEq, Inhabited

namespace WorldState

/-- `scheduledAt(n) = startsAt + n · intervalSeconds` (§4.6). -/
def roundAt (s : WorldState) (n : Nat) : Time :=
  s.config.startsAt + n * s.config.matching.call.intervalSeconds * 1000

/-- Whether call round `scheduledAt` runs: the last round of a season is the last one with
`scheduledAt ≤ endsAt − randomEndSeconds` (§3.11). -/
def callRoundRuns (s : WorldState) (scheduledAt : Time) : Bool :=
  scheduledAt ≤ s.config.endsAt - s.config.matching.call.randomEndSeconds * 1000

/-- Continuous mode: when the season's final closing auction is arranged (§3.11 step 1). -/
def finalCloseAt (s : WorldState) : Time :=
  let m := s.config.matching.continuous
  s.config.endsAt - (m.closingAuctionSeconds + m.randomEndSeconds) * 1000

/-- The first time `≥ t` that lies `offset` ms after a world-day start. -/
def nextDayOffset (s : WorldState) (t : Time) (offset : Int) : Time :=
  let c := s.dayStartOf t + offset
  if c ≥ t then c else c + s.config.dayMs

/-- The continuous-mode market phase at time `t` and the time of its next change (§4.7.1),
before any random end. -/
def continuousPhaseAt (s : WorldState) (t : Time) : Phase × Time :=
  let m := s.config.matching.continuous
  let ds := s.dayStartOf t
  let tod := t - ds
  let oa : Int := (m.openSecondOfDay - m.openingAuctionSeconds) * 1000
  let o : Int := m.openSecondOfDay * 1000
  let ca : Int := (m.closeSecondOfDay - m.closingAuctionSeconds) * 1000
  let c : Int := m.closeSecondOfDay * 1000
  if tod < oa then (.closed, ds + oa)
  else if tod < o then (.openingAuction, ds + o)
  else if tod < ca then (.continuous, ds + ca)
  else if tod < c then (.closingAuction, ds + c)
  else (.closed, ds + s.config.dayMs + oa)

/-- The next due work and its time, `none` if nothing is scheduled. -/
def nextDue (s : WorldState) : Option (Time × Due) := Id.run do
  if s.status == .scheduled then return some (s.config.startsAt, .openWorld)
  if s.status != .open then return none
  -- candidates: (time, priority, symbol, due)
  let mut cs : Array (Time × Nat × String × Due) := #[]
  if let some (k, a) := s.pending.minEntry? then cs := cs.push (k.effectiveAt, 1, "", .bump k a)
  if let some (k, h) := s.maturities.minEntry? then cs := cs.push (k.maturesAt, 2, "", .matureBond k h)
  let sch := s.schedule
  let continuous := s.config.matching.mode == .continuous
  let marketAuction := sch.marketPhase == .callAuction || sch.marketPhase == .openingAuction ||
    sch.marketPhase == .closingAuction
  if marketAuction then
    match sch.clearAt with
    | none =>
      -- no call round after the season's last one (§3.11)
      if continuous || s.callRoundRuns sch.nextPhaseAt then
        cs := cs.push (sch.nextPhaseAt, 3, "", .drawMarket)
    | some t => cs := cs.push (t, 4, "", .clearMarket)
  else if continuous && !sch.finalClose then
    cs := cs.push (sch.nextPhaseAt, 6, "", .marketPhase)
  if continuous && !sch.finalClose then
    cs := cs.push (s.finalCloseAt, 5, "", .finalClose)
  for (sym, i) in s.instruments do
    if let some va := i.volatility then
      match va.clearAt with
      | none => cs := cs.push (va.scheduledAt, 3, sym, .drawVolatility sym)
      | some t => cs := cs.push (t, 4, sym, .clearVolatility sym)
  cs := cs.push (sch.nextDay, 7, "", .dayBoundary)
  if continuous then
    cs := cs.push (sch.nextHouseTurn, 8, "", .houseTurn)
  cs := cs.push (s.config.endsAt, 9, "", .endSeason)
  let best := cs.foldl (init := none) fun acc c =>
    match acc with
    | none => some c
    | some b =>
      if c.1 < b.1 || (c.1 == b.1 && (c.2.1 < b.2.1 || (c.2.1 == b.2.1 && c.2.2.1 < b.2.2.1)))
      then some c else some b
  return best.map fun (t, _, _, d) => (t, d)

/-- When the server has to send the next `Tick` (§5.6). -/
def nextDeadline (s : WorldState) : Option Time := (s.nextDue).map (·.1)

end WorldState
end Agora
