import AgoraTests.Harness

/-!
# Property tests (§10)

Random command sequences on small worlds in both matching modes, public and sandbox, with fixed
seeds. Every accepted step is checked against all invariants (`Sim.exec`), and the state and
events survive a JSON round trip. The commands are those of the market (orders, cancels, halts,
freezes, fee changes, foundings, the manual clock) and of §3.6–§3.10 (bonds, dividends, issues,
retirements, liquidations); each world ends its season within the run (§3.11). Each run counts
how often it reached the rarer paths (volatility interruptions, extended openings, crossed books
after an auction, self-trade cancels, two-sided rejections, dividends, issues, retirements,
bond maturities and early redemptions, voluntary and forced liquidations with distributions in
kind and cash in lieu, dividends to the bank, the final closing auction) and requires a minimum
of each, so that a change to the generator or the engine cannot silently stop exercising them.
The worlds run with the default house agents (§5.8), whose fills, the fundamental trader's
purchases and the market maker's daily loss limit are counted as well.
-/

namespace AgoraTests.Property

open Agora

/-- The end of the property worlds' season: within the run, at a time of day when continuous
markets trade, so that the final closing auction of §3.11 runs. -/
def seasonEnd : Time := t0 + 9 * day + hour

/-- A small world: short days, short rounds, small companies, so that a few hundred random
commands cover many rounds, trading days and phase changes. -/
def smallConfig (mode : MatchingMode) (sandbox : Bool) (seed : Nat) : WorldConfig :=
  { startsAt := t0 + 10 * minute, joinUntil := t0 + 5 * day, endsAt := seasonEnd,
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
    -- a high liquidation floor, so that AGs that pay out their cash are force-liquidated
    -- holdings valued by the default rule (floor at book, cap 10 % above), with a floor 20 %
    -- below book, or at `min(mark, BVPS_prev)` (§3.4.2), independently of the fees
    rules := { maxOrderQty := 5000, liquidationNavBps := 3000, liquidationDays := 3,
               maxMarkdownBps := #[0, 2000, 10000][seed / 3 % 3]!,
               maxMarkupBps := if seed / 3 % 3 == 2 then 0 else 1000,
               -- a lower cross-holding limit for even seeds, so that rule 2a binds more often
               maxCrossHoldingBps := if seed % 2 == 0 then 3000 else 5000 },
    -- all house agents, with a market maker small enough for the random orders to move it to
    -- its daily loss limit and a noise flow light enough to leave the random orders' paths
    house := { turnSeconds := 300,
               marketMaker := { cashCentsPerCompany := 300000, dailyLossLimitBps := 50 },
               noiseTraders := { count := 2, ordersPerDay := 30, cashCentsPerCompany := 100000 } } }

structure Gen where
  g : Prng

def Gen.nat (gen : Gen) (n : Nat) : Nat × Gen :=
  let (x, g) := gen.g.below n
  (x, { g })

def pick {α} [Inhabited α] (gen : Gen) (xs : Array α) : α × Gen :=
  let (i, gen) := gen.nat xs.size
  (xs[i]!, gen)

def symbols : Array String := #["AAA", "BBB", "CCC", "DDD", "EEE", "FFF", "GGG", "HHH"]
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
  let (n, g4) := gen.nat symbols.size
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
  let h := sim.s.holder holder
  let avail := h.availableCash.toNat
  if r < 79 then
    -- bonds: mostly valid maturities, now and then an invalid one or one too small
    let (mi, g) := gen.nat 8
    gen := g
    let days := #[1, 1, 1, 7, 7, 28, 5, 1][mi]!
    let (pk, g) := gen.nat 10
    gen := g
    let (amt, g) := gen.nat 3000000
    gen := g
    let principal := if pk == 0 then avail else if pk == 1 then 50000 else 100000 + amt
    return ({ time, actor, command := .buyBond holder days principal }, gen)
  if r < 81 then
    let bonds := h.bonds.keys.toArray
    let (id, g) := if bonds.isEmpty then (99, gen) else pick gen bonds
    gen := g
    return ({ time, actor, command := .redeemBond holder id }, gen)
  if r < 83 then
    -- dividends: small ones, and now and then all the available cash (towards a forced liquidation)
    let (drain, g) := gen.nat 16
    gen := g
    let (d, g) := gen.nat 60
    gen := g
    let out := sim.s.outstanding holder
    let perShare := if drain == 0 && out > 0 then avail / out else d + 1
    return ({ time, actor, command := .declareDividend holder perShare }, gen)
  if r < 86 then
    let (q, g) := gen.nat 1500
    gen := g
    return ({ time, actor, command := .issueShares holder (q + 1) }, gen)
  if r < 88 then
    let (q, g) := gen.nat (h.position holder + 2)
    gen := g
    return ({ time, actor, command := .retireShares holder (q + 1) }, gen)
  if r < 89 then
    -- voluntary liquidations are rare, and only in the second half of a run
    let (l, g) := gen.nat 4
    gen := g
    if l < 3 && sim.steps > 2000 then
      let (bad, g) := gen.nat 5
      gen := g
      return ({ time, actor, command := .liquidate holder (if bad == 0 then "NOPE" else holder) }, gen)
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
  /-- Orders and retirements refused under the cross-holding limit (§3.9 rule 2a). -/
  crossHoldingRejections : Nat := 0
  bondsBought : Nat := 0
  bondsMatured : Nat := 0
  bondsRedeemedEarly : Nat := 0
  dividendsPaid : Nat := 0
  /-- Dividends paid to the bank on shares it kept from a liquidation (§3.10). -/
  bankDividends : Nat := 0
  issues : Nat := 0
  retirements : Nat := 0
  voluntaryLiquidations : Nat := 0
  forcedLiquidations : Nat := 0
  /-- Shares delivered in kind to a holder other than the bank (§3.10 step 3). -/
  inKind : Nat := 0
  cashInLieu : Nat := 0
  /-- The final closing auction of a continuous season (§3.11). -/
  finalClosingAuctions : Nat := 0
  /-- Fills of the market maker and the noise traders (§5.8.1, §5.8.3). -/
  houseFills : Nat := 0
  /-- Fills of the fundamental trader (§5.8.4). -/
  fundamentalFills : Nat := 0
  /-- The market maker stopped at its daily loss limit (§5.8.1). -/
  mmStops : Nat := 0
  deriving Repr, Inhabited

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
    | .fill _ h .. =>
      c := { c with fills := c.fills + 1,
                    houseFills := c.houseFills + (if h == HolderId.mm || h.startsWith "noise-" then 1 else 0),
                    fundamentalFills := c.fundamentalFills + (if h == HolderId.fundamental then 1 else 0) }
    | .marketMakerStopped _ => c := { c with mmStops := c.mmStops + 1 }
    | .bondBought .. => c := { c with bondsBought := c.bondsBought + 1 }
    | .bondRedeemed _ _ .matured _ => c := { c with bondsMatured := c.bondsMatured + 1 }
    | .bondRedeemed _ _ .early _ => c := { c with bondsRedeemedEarly := c.bondsRedeemedEarly + 1 }
    | .dividendPaid _ _ ps _ =>
      c := { c with dividendsPaid := c.dividendsPaid + 1,
                    bankDividends := c.bankDividends + (ps.filter (·.holder == HolderId.bank)).size }
    | .sharesIssued sym _ to => if sym == to then c := { c with issues := c.issues + 1 }
    | .sharesRetired .. => c := { c with retirements := c.retirements + 1 }
    | .companyLiquidated _ false => c := { c with voluntaryLiquidations := c.voluntaryLiquidations + 1 }
    | .companyLiquidated _ true => c := { c with forcedLiquidations := c.forcedLiquidations + 1 }
    | .sharesTransferred _ dst _ _ => if dst != HolderId.bank then c := { c with inKind := c.inKind + 1 }
    | .cashTransferred _ _ _ .cashInLieu => c := { c with cashInLieu := c.cashInLieu + 1 }
    | .seasonClosing (some _) => c := { c with finalClosingAuctions := c.finalClosingAuctions + 1 }
    | _ => pure ()
    match e.body with
    | .orderCancelled .. | .prngAdvanced .. | .valuationComputed .. | .dividendPaid .. => pure ()
    | b => cause := some b
  return c

/-- Run `steps` random commands; returns what the run reached. -/
def runWorld (cfg : WorldConfig) (seed steps : Nat) : IO Coverage := do
  let mut sim ← Sim.create cfg (t0)
  -- found four AGs before the world opens; the others may join later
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
      if r.code == .crossHoldingLimit then
        cov := { cov with crossHoldingRejections := cov.crossHoldingRejections + 1 }
    if i % 97 == 0 then
      let enc := sim.s.encode
      match WorldState.decode enc with
      | .ok s' => expect (s'.encode == enc) "state JSON round trip"
      | .error e => throw (IO.userError s!"state JSON decode: {e}")
  -- the season ends (§3.11)
  if sim.s.status != .ended then
    let k := sim.events.size
    sim ← sim.tick (max sim.s.time cfg.endsAt)
    cov := cov.addEvents (sim.events.extract k sim.events.size)
  expect (sim.s.status == .ended && sim.s.valuation.final) "the season ended with a final valuation"
  -- nobody is ever on both sides of one execution: not the agents (rule 3, self-trade
  -- prevention) and not the house agents (§5.8.3); the founding fund is excluded, as the random
  -- commands place its orders by hand
  let selfs := (selfTrades sim.events).filter (·.2.2 != HolderId.ipo)
  expect selfs.isEmpty s!"executions with the same holder on both sides: {selfs.toList.take 3}"
  -- every event survives a JSON round trip
  for e in sim.events do
    match Event.fromJson? (Event.toJson e) with
    | .ok e' => expect (e' == e) s!"event JSON round trip: {(Event.toJson e).compress}"
    | .error err => throw (IO.userError s!"event JSON decode: {err}: {(Event.toJson e).compress}")
  -- the whole log replays from the initial state
  let s0 ← IO.ofExcept ((WorldState.init cfg t0).mapError IO.userError)
  expect ((s0.applyAll sim.events).encode == sim.s.encode) "replay of the full event log"
  return cov

def Coverage.add (a b : Coverage) : Coverage :=
  { accepted := a.accepted + b.accepted, fills := a.fills + b.fills,
    interruptions := a.interruptions + b.interruptions,
    openingExtensions := a.openingExtensions + b.openingExtensions,
    crossedExtensions := a.crossedExtensions + b.crossedExtensions,
    selfTradeCancels := a.selfTradeCancels + b.selfTradeCancels,
    twoSidedRejections := a.twoSidedRejections + b.twoSidedRejections,
    crossHoldingRejections := a.crossHoldingRejections + b.crossHoldingRejections,
    bondsBought := a.bondsBought + b.bondsBought, bondsMatured := a.bondsMatured + b.bondsMatured,
    bondsRedeemedEarly := a.bondsRedeemedEarly + b.bondsRedeemedEarly,
    dividendsPaid := a.dividendsPaid + b.dividendsPaid, bankDividends := a.bankDividends + b.bankDividends,
    issues := a.issues + b.issues, retirements := a.retirements + b.retirements,
    voluntaryLiquidations := a.voluntaryLiquidations + b.voluntaryLiquidations,
    forcedLiquidations := a.forcedLiquidations + b.forcedLiquidations,
    inKind := a.inKind + b.inKind, cashInLieu := a.cashInLieu + b.cashInLieu,
    finalClosingAuctions := a.finalClosingAuctions + b.finalClosingAuctions,
    houseFills := a.houseFills + b.houseFills, fundamentalFills := a.fundamentalFills + b.fundamentalFills,
    mmStops := a.mmStops + b.mmStops }

/-- What all runs reached together, for the rarest paths (checked by the last test). -/
initialize totalCoverage : IO.Ref Coverage ← IO.mkRef {}

def worlds : List (String × MatchingMode × Bool) :=
  [("call", .call, false), ("continuous", .continuous, false),
   ("call sandbox", .call, true), ("continuous sandbox", .continuous, true)]

def runs : List Test :=
  worlds.flatMap fun (name, mode, sandbox) =>
    [1, 2, 3].map fun seed =>
      test s!"property: random commands keep all invariants ({name}, seed {seed})" do
        let c ← runWorld (smallConfig mode sandbox seed) seed 4000
        totalCoverage.modify (·.add c)
        let atLeast (n min : Nat) (what : String) :=
          expect (n ≥ min) s!"the generator reached {what} {n} times, expected at least {min}: {repr c}"
        atLeast c.accepted 1000 "accepted commands"
        atLeast c.fills 100 "fills"
        atLeast c.twoSidedRejections 15 "two-sided rejections"
        if mode == .continuous then
          atLeast c.interruptions 30 "volatility interruptions"
          atLeast c.openingExtensions 5 "opening-auction extensions"
          atLeast c.crossedExtensions 3 "crossed-book re-extensions"
          atLeast c.selfTradeCancels 30 "self-trade cancels"
          atLeast c.finalClosingAuctions 1 "final closing auctions"
        atLeast c.bondsBought 20 "bond purchases"
        atLeast c.bondsMatured 5 "bond maturities"
        atLeast c.bondsRedeemedEarly 5 "early redemptions"
        atLeast c.dividendsPaid 10 "dividend payments"
        atLeast c.issues 10 "share issues"
        atLeast c.retirements 3 "retirements"
        atLeast (c.voluntaryLiquidations + c.forcedLiquidations) 1 "liquidations"
        atLeast c.inKind 1 "distributions in kind"
        atLeast c.houseFills 50 "fills of the market maker and the noise traders"

def tests : List Test :=
  runs ++ [
    test "property: the rarest paths of §3.10 and §5.8 are reached across all runs" do
      let c ← totalCoverage.get
      let atLeast (n min : Nat) (what : String) :=
        expect (n ≥ min) s!"all runs reached {what} {n} times, expected at least {min}: {repr c}"
      atLeast c.voluntaryLiquidations 5 "voluntary liquidations"
      atLeast c.forcedLiquidations 5 "forced liquidations"
      atLeast c.cashInLieu 5 "cash paid in lieu of shares"
      atLeast c.bankDividends 5 "dividends to the bank"
      atLeast c.fundamentalFills 5 "fills of the fundamental trader"
      atLeast c.mmStops 1 "market-maker stops at the daily loss limit"
      atLeast c.crossHoldingRejections 20 "cross-holding rejections"]

end AgoraTests.Property
