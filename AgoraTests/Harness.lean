import Agora

/-!
# Test harness

A test is a name and an `IO` action that throws on failure. `Sim` runs commands through `step`
and checks every invariant of §5.7 after every accepted step.
-/

namespace AgoraTests

open Agora

structure Test where
  name : String
  run : IO Unit

def expect (cond : Bool) (msg : String) : IO Unit :=
  unless cond do throw (IO.userError msg)

def expectEq [BEq α] [ToString α] (actual expected : α) (what : String) : IO Unit :=
  unless actual == expected do
    throw (IO.userError s!"{what}: expected {expected}, got {actual}")

def test (name : String) (run : IO Unit) : Test := { name, run }

/-- A seed of 64 hex digits from a number. -/
def seedOf (n : Nat) : String :=
  let h := Prng.wordHex (UInt64.ofNat n)
  h ++ h ++ h ++ h

/-- Midnight of 2027-01-04 (a world-day boundary), in ms. -/
def t0 : Time := 1799020800000

def minute : Int := 60000
def hour : Int := 3600000
def day : Int := 86400000

/-- House agents other than the founding fund disabled, so that hand-computed scenarios see only
the orders they place (§5.8). -/
def noHouse : HouseConfig :=
  { marketMaker := { enabled := false }, noiseTraders := { count := 0 }, fundamental := { enabled := false } }

/-- A call-mode world starting at `t0 + 1 h`, with the defaults of §3.13 except that only the
founding fund of the house agents is active and that holdings are valued at `min(mark, BVPS)`
(capped at book value, without a markdown floor: `valuationCapAtBook`, `maxMarkdownBps = 10 000`),
as in the worked examples of §3.4–§3.12. -/
def callConfig (seed : Nat := 1) : WorldConfig :=
  { startsAt := t0 + hour, joinUntil := t0 + 30 * day, endsAt := t0 + 56 * day, seed := seedOf seed,
    house := noHouse, rules := { maxMarkdownBps := 10000, valuationCapAtBook := true } }

/-- A continuous-mode world with the default trading day, starting at `t0` (midnight). -/
def continuousConfig (seed : Nat := 1) : WorldConfig :=
  { callConfig seed with startsAt := t0, matching := { mode := .continuous } }

structure Sim where
  s : WorldState
  events : Array Event := #[]
  steps : Nat := 0

def Sim.create (cfg : WorldConfig) (createdAt : Time := t0 - day) : IO Sim := do
  match WorldState.init cfg createdAt with
  | .ok s => return { s }
  | .error e => throw (IO.userError s!"invalid config: {e}")

/-- Run one command; check all invariants after an accepted step. -/
def Sim.exec (sim : Sim) (env : Envelope) : IO (Except Rejection Sim) := do
  match step sim.s env with
  | .error r => return .error r
  | .ok (es, s') =>
    match Invariants.check s' with
    | .error e => throw (IO.userError s!"invariant violated after {repr env.command}: {e}")
    | .ok () => pure ()
    match Invariants.checkStep sim.s es s' WorldState.encode with
    | .error e => throw (IO.userError s!"step invariant violated after {repr env.command}: {e}")
    | .ok () => pure ()
    return .ok { s := s', events := sim.events ++ es, steps := sim.steps + 1 }

/-- Run a command that must be accepted. -/
def Sim.ok (sim : Sim) (time : Time) (actor : Actor) (cmd : Command) : IO Sim := do
  match ← sim.exec { time, actor, command := cmd } with
  | .ok s => return s
  | .error r => throw (IO.userError s!"rejected {r.code}: {r.message} ({repr cmd})")

/-- Run a command that must be rejected with `code`. -/
def Sim.rejects (sim : Sim) (time : Time) (actor : Actor) (cmd : Command) (code : ErrorCode) :
    IO Unit := do
  match ← sim.exec { time, actor, command := cmd } with
  | .ok _ => throw (IO.userError s!"accepted, expected {code}: {repr cmd}")
  | .error r =>
    unless r.code == code do
      throw (IO.userError s!"rejected with {r.code} ({r.message}), expected {code}")

def Sim.tick (sim : Sim) (time : Time) : IO Sim := sim.ok time .system .tick

def agent (n : Nat) (owner : Nat := n) : Actor := .agent s!"agt{n}" s!"own{owner}"

def Sim.found (sim : Sim) (time : Time) (n : Nat) (sym : String) (owner : Nat := n) : IO Sim :=
  sim.ok time (agent n owner) (.foundCompany s!"agt{n}" s!"own{owner}" s!"Company {sym}" sym)

def placeCmd (holder sym : String) (side : Side) (qty : Nat) (limit : Option Nat)
    (tif : TimeInForce := .gtc) (cid : String := "x") : Command :=
  let p : PlaceOrder :=
    { holder, clientOrderId := cid, symbol := sym, side := side,
      type := if limit.isSome then .limit else .market, quantity := qty, limitPrice := limit, tif }
  .placeOrder p

def Sim.place (sim : Sim) (time : Time) (n : Nat) (holder sym : String) (side : Side) (qty : Nat)
    (limit : Option Nat) (tif : TimeInForce := .gtc) (owner : Nat := n) (cid : String := "") :
    IO Sim :=
  let cid := if cid.isEmpty then s!"c{sim.s.nextIds.accept}" else cid
  sim.ok time (agent n owner) (placeCmd holder sym side qty limit tif cid)

def Sim.cash (sim : Sim) (h : HolderId) : Int := (sim.s.holder h).cash
def Sim.pos (sim : Sim) (h : HolderId) (sym : Symbol) : Nat := (sim.s.holder h).position sym

/-- The events of the last `n` accepted commands are in `sim.events`; this filters fills. -/
def fills (es : Array Event) : Array (OrderId × HolderId × Side × Nat × Nat × Nat × Nat) :=
  es.filterMap fun e => match e.body with
    | .fill id h _ side p q f i _ => some (id, h, side, p, q, f, i)
    | _ => none

def auctions (es : Array Event) : Array (AuctionKind × Symbol × Option Nat × Nat) :=
  es.filterMap fun e => match e.body with
    | .auctionCleared _ k sym p v _ _ _ => some (k, sym, p, v)
    | _ => none

def trades (es : Array Event) : Array (Symbol × Nat × Nat) :=
  es.filterMap fun e => match e.body with
    | .tradeExecuted _ sym p q _ _ => some (sym, p, q)
    | _ => none

def cancels (es : Array Event) : Array (OrderId × CancelReason) :=
  es.filterMap fun e => match e.body with
    | .orderCancelled id r _ _ => some (id, r)
    | _ => none

/-- The executions in which one holder was on both sides, as `(time, symbol, holder)`: a holder
with a buy fill and a sell fill in the same call auction (the fills after one `auctionCleared`) or
the same continuous trade (the fills after one `tradeExecuted`). -/
def selfTrades (es : Array Event) : Array (Time × Symbol × HolderId) := Id.run do
  let mut execution : Nat := 0
  let mut sides : Std.HashMap (Nat × HolderId) (Time × Symbol × Bool × Bool) := {}
  for e in es do
    match e.body with
    | .auctionCleared .. | .tradeExecuted .. => execution := e.seq
    | .fill _ h sym side _ _ _ _ _ =>
      let (_, _, b, sl) := sides.getD (execution, h) (e.time, sym, false, false)
      sides := sides.insert (execution, h) (e.time, sym, b || side == .buy, sl || side == .sell)
    | _ => pure ()
  return sides.toArray.filterMap fun ((_, h), (t, sym, b, sl)) => if b && sl then some (t, sym, h) else none

/-- The open orders of a holder. -/
def Sim.ordersOf (sim : Sim) (h : HolderId) : List Order := sim.s.ordersOf h

end AgoraTests
