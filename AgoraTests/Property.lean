import AgoraTests.Harness

/-!
# Property tests (§10)

Random command sequences on small worlds in both matching modes, public and sandbox, with fixed
seeds. Every accepted step is checked against all invariants (`Sim.exec`), and the state and
events survive a JSON round trip. Each run counts how often it reached the rarer paths
(volatility interruptions, extended openings, crossed books after an auction, self-trade
cancels, two-sided rejections) and requires a minimum of each, so that a change to the
generator or the engine cannot silently stop exercising them.
-/

namespace AgoraTests.Property

open Agora

/-- A small world: short days, short rounds, small companies, so that a few hundred random
commands cover many rounds, trading days and phase changes. -/
def smallConfig (mode : MatchingMode) (sandbox : Bool) (seed : Nat) : WorldConfig :=
  { startsAt := t0 + 10 * minute, joinUntil := t0 + 100 * day, endsAt := t0 + 200 * day,
    seed := seedOf seed, dayLengthSeconds := 7200,
    kind := if sandbox then .sandbox else .public,
    sandbox := if sandbox then some {} else none,
    clock := if sandbox then { mode := .manual } else {},
    matching := { mode,
                  call := { intervalSeconds := 120, randomEndSeconds := 20, cancelLockSeconds := 30 },
                  continuous := { openSecondOfDay := 900, closeSecondOfDay := 6600,
                                  openingAuctionSeconds := 300, closingAuctionSeconds := 300,
                                  volatilityAuctionSeconds := 60, randomEndSeconds := 20,
                                  staticBandBps := 500, dynamicBandBps := 200 } },
    economics := { startingCashCents := 10000000, initialShares := 10000, ipoReleaseBpsPerDay := 2000,
                   orderFeeCents := if seed % 3 == 0 then 5 else 0 },
    rules := { maxOrderQty := 5000 },
    house := { turnSeconds := 300 } }

structure Gen where
  g : Prng

def Gen.nat (gen : Gen) (n : Nat) : Nat × Gen :=
  let (x, g) := gen.g.below n
  (x, { g })

def pick {α} [Inhabited α] (gen : Gen) (xs : Array α) : α × Gen :=
  let (i, gen) := gen.nat xs.size
  (xs[i]!, gen)

def symbols : Array String := #["AAA", "BBB", "CCC", "DDD", "EEE"]
/-- agent n founds symbols[n-1]; agents 1 and 2 share owner 1. -/
def ownerOf (n : Nat) : Nat := if n == 2 then 1 else n

def randomCommand (sim : Sim) (gen : Gen) : Envelope × Gen := Id.run do
  let mut gen := gen
  let (r, g1) := gen.nat 100
  gen := g1
  -- time step
  let (tk, g2) := gen.nat 100
  gen := g2
  let (dt, g3) := if tk < 70 then gen.nat 20000 else if tk < 98 then gen.nat 600000 else gen.nat (4 * 3600000)
  gen := g3
  let time := sim.s.time + dt
  let companies := sim.s.companies.keys.toArray
  let (n, g4) := gen.nat 5
  gen := g4
  let n := n + 1
  let actor := agent n (ownerOf n)
  let holder := symbols[n - 1]!
  if r < 50 && !companies.isEmpty then
    let (sym, g) := pick gen companies
    gen := g
    let ref := ((sim.s.instrument? sym).map (·.refPrice)).getD 1000
    let (sideB, g) := gen.nat 2
    gen := g
    -- mostly within ±12 % of the reference; one order in four within ±40 %, beyond the
    -- volatility bands, so that auctions leave crossed books and openings miss the static band
    let (wide, g) := gen.nat 4
    gen := g
    let spread := if wide == 0 then 4000 else 1200
    let (k, g) := gen.nat (2 * spread)
    gen := g
    let raw := (ref * (10000 - spread + k)) / 10000
    let (badTick, g) := gen.nat 30
    gen := g
    let price := if badTick == 0 then raw else roundDown raw
    let (isMarket, g) := gen.nat 8
    gen := g
    let (qsel, g) := gen.nat 10
    gen := g
    let (q, g) := if qsel < 7 then gen.nat 60 else gen.nat 2500
    gen := g
    let (tifN, g) := gen.nat 6
    gen := g
    let tif := if tifN == 0 then TimeInForce.ioc else if tifN == 1 then .day else .gtc
    let (house, g) := gen.nat 6
    gen := g
    let (actor, holder) := if house == 0 then (Actor.house "ipo", "ipo") else (actor, holder)
    let side := if sideB == 0 then Side.buy else .sell
    let cmd := placeCmd holder sym side (q + 1) (if isMarket == 0 then none else some price) tif
      s!"r{sim.steps}"
    return ({ time, actor, command := cmd }, gen)
  if r < 65 then
    let os := (sim.s.ordersOf holder).toArray
    if os.isEmpty then return ({ time, actor := .system, command := .tick }, gen)
    let (o, g) := pick gen os
    gen := g
    return ({ time, actor, command := .cancelOrder holder o.id }, gen)
  if r < 68 then
    let (all, g) := gen.nat 2
    gen := g
    let sym := if all == 0 then none else companies[0]?
    return ({ time, actor, command := .cancelAll holder sym }, gen)
  if r < 70 && !companies.isEmpty then
    let (sym, g) := pick gen companies
    gen := g
    let (h, g) := gen.nat 4
    gen := g
    let cmd := if h == 0 then Command.halt (some sym) "test" else .resume (some sym)
    return ({ time, actor := .admin "adm", command := cmd }, gen)
  if r < 71 then
    let (h, g) := gen.nat 4
    gen := g
    let cmd := if h == 0 then Command.freeze holder "test" else .unfreeze holder
    return ({ time, actor := .admin "adm", command := cmd }, gen)
  if r < 72 then
    let (f, g) := gen.nat 50
    gen := g
    return ({ time, actor := .admin "adm", command := .adjustConfig { tradeFeeBps := some f } }, gen)
  if r < 74 && sim.s.config.clock.mode == .manual then
    return ({ time := sim.s.time, actor := .system, command := .advanceClock time }, gen)
  if r < 76 then
    return ({ time, actor, command := .foundCompany s!"agt{n}" s!"own{ownerOf n}" s!"Company {holder}" holder }, gen)
  return ({ time, actor := .system, command := .tick }, gen)

/-- How often a run reached the rarer paths of the engine. -/
structure Coverage where
  accepted : Nat := 0
  fills : Nat := 0
  /-- Volatility interruptions from continuous trading (§4.7.5). -/
  interruptions : Nat := 0
  /-- Opening auctions extended as volatility auctions (§4.7.1). -/
  openingExtensions : Nat := 0
  /-- Volatility auctions started or extended because the book was still crossed (§4.7.5). -/
  crossedExtensions : Nat := 0
  selfTradeCancels : Nat := 0
  twoSidedRejections : Nat := 0
  deriving Repr

/-- Count what the events of one step reached. A volatility interruption is classified by the
event that led to it: a failed opening auction, an auction or phase change after which the book
was still crossed (`checkCrossed`), or else continuous trading. -/
def Coverage.addEvents (c : Coverage) (es : Array Event) : Coverage := Id.run do
  let mut c := c
  let mut cause : Option EventBody := none
  for e in es do
    match e.body with
    | .volatilityInterruption .. =>
      match cause with
      | some (.auctionCleared _ .opening _ none ..) =>
        c := { c with openingExtensions := c.openingExtensions + 1 }
      | some (.auctionCleared ..) | some (.phaseChanged none _) | some (.volatilityInterruption ..) =>
        c := { c with crossedExtensions := c.crossedExtensions + 1 }
      | _ => c := { c with interruptions := c.interruptions + 1 }
    | .orderCancelled _ .selfTrade .. => c := { c with selfTradeCancels := c.selfTradeCancels + 1 }
    | .fill .. => c := { c with fills := c.fills + 1 }
    | _ => pure ()
    match e.body with
    | .orderCancelled .. | .prngAdvanced .. | .valuationComputed .. | .dividendPaid .. => pure ()
    | b => cause := some b
  return c

/-- Run `steps` random commands; returns what the run reached. -/
def runWorld (cfg : WorldConfig) (seed steps : Nat) : IO Coverage := do
  let mut sim ← Sim.create cfg (t0)
  -- found four AGs before the world opens
  for n in [1:5] do
    sim ← sim.found (t0 + n) n symbols[n - 1]! (owner := ownerOf n)
  let mut gen : Gen := { g := Prng.ofWords (UInt64.ofNat seed) 7 11 13 }
  let mut cov : Coverage := {}
  for i in [0:steps] do
    let (env, g) := randomCommand sim gen
    gen := g
    match ← sim.exec env with
    | .ok s =>
      cov := { cov.addEvents (s.events.extract sim.events.size s.events.size) with
               accepted := cov.accepted + 1 }
      sim := s
    | .error r =>
      if r.code == .twoSidedOrders then cov := { cov with twoSidedRejections := cov.twoSidedRejections + 1 }
    if i % 97 == 0 then
      let enc := sim.s.encode
      match WorldState.decode enc with
      | .ok s' => expect (s'.encode == enc) "state JSON round trip"
      | .error e => throw (IO.userError s!"state JSON decode: {e}")
  -- every event survives a JSON round trip
  for e in sim.events do
    match Event.fromJson? (Event.toJson e) with
    | .ok e' => expect (e' == e) s!"event JSON round trip: {(Event.toJson e).compress}"
    | .error err => throw (IO.userError s!"event JSON decode: {err}: {(Event.toJson e).compress}")
  -- the whole log replays from the initial state
  let s0 ← IO.ofExcept ((WorldState.init cfg t0).mapError IO.userError)
  expect ((s0.applyAll sim.events).encode == sim.s.encode) "replay of the full event log"
  return cov

def worlds : List (String × MatchingMode × Bool) :=
  [("call", .call, false), ("continuous", .continuous, false),
   ("call sandbox", .call, true), ("continuous sandbox", .continuous, true)]

def tests : List Test :=
  worlds.flatMap fun (name, mode, sandbox) =>
    [1, 2, 3].map fun seed =>
      test s!"property: random commands keep all invariants ({name}, seed {seed})" do
        let c ← runWorld (smallConfig mode sandbox seed) seed 3000
        let atLeast (n min : Nat) (what : String) :=
          expect (n ≥ min) s!"the generator reached {what} {n} times, expected at least {min}: {repr c}"
        atLeast c.accepted 1000 "accepted commands"
        atLeast c.fills 100 "fills"
        atLeast c.twoSidedRejections 30 "two-sided rejections"
        if mode == .continuous then
          atLeast c.interruptions 30 "volatility interruptions"
          atLeast c.openingExtensions 5 "opening-auction extensions"
          atLeast c.crossedExtensions 3 "crossed-book re-extensions"
          atLeast c.selfTradeCancels 30 "self-trade cancels"

end AgoraTests.Property
