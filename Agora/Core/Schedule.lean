import Agora.Core.State

/-!
# Schedule (§4.6, §4.7.1, §5.6)

`nextDue` names the next piece of work the engine has to do and when; `nextDeadline` is its
time, which the server sleeps until. Work due at the same time is done in a fixed order:
opening the world, speed-bump entries, drawing random auction ends, auction clearings, phase
changes, the world-day boundary, house turns; within one kind by symbol.
-/

namespace Agora

inductive Due where
  | openWorld
  | bump (key : PendingKey) (action : PendingAction)
  /-- Draw the random end of the market-wide auction (call round, opening or closing). -/
  | drawMarket
  | clearMarket
  | drawVolatility (symbol : Symbol)
  | clearVolatility (symbol : Symbol)
  /-- Continuous mode: `closed → openingAuction` or `continuous → closingAuction`. -/
  | marketPhase
  | dayBoundary
  | houseTurn
  deriving Repr, BEq, Inhabited

namespace WorldState

/-- `scheduledAt(n) = startsAt + n · intervalSeconds` (§4.6). -/
def roundAt (s : WorldState) (n : Nat) : Time :=
  s.config.startsAt + n * s.config.matching.call.intervalSeconds * 1000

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
  let sch := s.schedule
  let marketAuction := sch.marketPhase == .callAuction || sch.marketPhase == .openingAuction ||
    sch.marketPhase == .closingAuction
  if marketAuction then
    match sch.clearAt with
    | none => cs := cs.push (sch.nextPhaseAt, 2, "", .drawMarket)
    | some t => cs := cs.push (t, 3, "", .clearMarket)
  else if s.config.matching.mode == .continuous then
    cs := cs.push (sch.nextPhaseAt, 4, "", .marketPhase)
  for (sym, i) in s.instruments do
    if let some va := i.volatility then
      match va.clearAt with
      | none => cs := cs.push (va.scheduledAt, 2, sym, .drawVolatility sym)
      | some t => cs := cs.push (t, 3, sym, .clearVolatility sym)
  cs := cs.push (sch.nextDay, 5, "", .dayBoundary)
  if s.config.matching.mode == .continuous then
    cs := cs.push (sch.nextHouseTurn, 6, "", .houseTurn)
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
