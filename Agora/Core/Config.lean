import Agora.Core.Units
import Agora.Core.Prng

/-!
# World configuration (docs/design.md §3.13, `WorldConfig` in docs/openapi.yaml)

`WorldConfig` mirrors the OpenAPI schema field by field, with the same defaults. `validate`
checks every bound of the schema and the cross-field conditions the engine relies on.
-/

namespace Agora

inductive MatchingMode where
  | call
  | continuous
  deriving Repr, BEq, Inhabited, DecidableEq

inductive WorldKind where
  | «public»
  | sandbox
  deriving Repr, BEq, Inhabited, DecidableEq

inductive ClockMode where
  | wall
  | scaled
  | manual
  deriving Repr, BEq, Inhabited, DecidableEq

structure ClockConfig where
  mode : ClockMode := .wall
  scale : Nat := 1
  deriving Repr, BEq, Inhabited

structure CallConfig where
  intervalSeconds : Nat := 600
  randomEndSeconds : Nat := 30
  cancelLockSeconds : Nat := 60
  bandBps : Nat := 1000
  deriving Repr, BEq, Inhabited

structure ContinuousConfig where
  openSecondOfDay : Nat := 28800
  closeSecondOfDay : Nat := 72000
  openingAuctionSeconds : Nat := 600
  closingAuctionSeconds : Nat := 300
  volatilityAuctionSeconds : Nat := 120
  randomEndSeconds : Nat := 30
  staticBandBps : Nat := 1000
  dynamicBandBps : Nat := 300
  speedBumpMinMs : Nat := 100
  speedBumpMaxMs : Nat := 500
  deriving Repr, BEq, Inhabited

structure MatchingConfig where
  mode : MatchingMode := .call
  call : CallConfig := {}
  continuous : ContinuousConfig := {}
  deriving Repr, BEq, Inhabited

structure BondRate where
  maturityDays : Nat
  rateBpsPerDay : Nat
  deriving Repr, BEq, Inhabited

structure EconomicsConfig where
  startingCashCents : Nat := 100000000
  initialShares : Nat := 100000
  ipoReleaseBpsPerDay : Nat := 1000
  tradeFeeBps : Nat := 10
  issueFeeBps : Nat := 100
  dividendTaxBps : Nat := 0
  orderFeeCents : Nat := 0
  bondRates : Array BondRate := #[⟨1, 2⟩, ⟨7, 3⟩, ⟨28, 4⟩]
  minBondCents : Nat := 100000
  earlyRedemptionPenaltyBps : Nat := 50
  deriving Repr, BEq, Inhabited

structure RulesConfig where
  maxStakeBps : Nat := 2500
  /-- How much of an AG's issued shares other AGs may hold together, counting their open buy
  orders (§3.9 rule 2a). 5 000, the default, is half. It bounds how far circular cross-holdings
  can raise book values (§3.4.2): `validate` requires
  `maxCrossHoldingBps · (10 000 + maxMarkupBps) < (10 000 − maxTreasuryBps) · 10 000`, so one
  valuation point passes on at most that fraction of the AGs' total NAV. -/
  maxCrossHoldingBps : Nat := 5000
  maxTreasuryBps : Nat := 1000
  maxIssueBpsPer7Days : Nat := 1000
  orderCollarBps : Nat := 5000
  marketProtectionBps : Nat := 500
  maxOpenOrders : Nat := 100
  maxOrderQty : Nat := 1000000
  maxBonds : Nat := 50
  markWindowSeconds : Nat := 3600
  markMinVolumeBps : Nat := 50
  /-- How far below the previous book value holdings may be valued (§3.4.2): they are valued at the
  mark, but at least `maxMarkdownBps` below the previous book value. 0, the default, is a floor at
  book value; 10 000 is no floor. -/
  maxMarkdownBps : Nat := 0
  /-- How far above the previous book value holdings may be valued (§3.4.2): a mark above book
  counts only as far as the mark an hour ago also reached it, and at most `maxMarkupBps` above book.
  1 000 (10 %), the default, bounds what a colluding pair can add to every holder's score by
  pumping a mark (§3.12); 0 values holdings at most at book value, the rule of rules version 2. -/
  maxMarkupBps : Nat := 1000
  liquidationNavBps : Nat := 100
  liquidationDays : Nat := 3
  agentsPerOwner : Nat := 3
  deriving Repr, BEq, Inhabited

structure MarketMakerConfig where
  enabled : Bool := true
  cashCentsPerCompany : Nat := 20000000
  spreadBps : Nat := 1200
  quoteQty : Nat := 200
  maxInventoryBps : Nat := 500
  dailyLossLimitBps : Nat := 200
  deriving Repr, BEq, Inhabited

structure NoiseTradersConfig where
  count : Nat := 5
  cashCents : Nat := 5000000
  ordersPerDay : Nat := 864
  maxQty : Nat := 100
  /-- Noise limits lie within `±priceRangeBps` of BVPS (§5.8.3). -/
  priceRangeBps : Nat := 1000
  /-- Budget each noise trader additionally receives for every AG founded (§5.8.3), so that the
  noise flow's budget scales with the size of the world. -/
  cashCentsPerCompany : Nat := 1000000
  /-- Cap on a noise trader's daily top-ups over the season, in bps of its base budget (§5.8.3). -/
  topUpCapBps : Nat := 20000
  deriving Repr, BEq, Inhabited

structure FundamentalConfig where
  enabled : Bool := true
  cashCents : Nat := 50000000
  buyBelowBps : Nat := 1500
  deriving Repr, BEq, Inhabited

structure HouseConfig where
  turnSeconds : Nat := 60
  marketMaker : MarketMakerConfig := {}
  noiseTraders : NoiseTradersConfig := {}
  fundamental : FundamentalConfig := {}
  deriving Repr, BEq, Inhabited

structure SandboxConfig where
  sameOwnerTrading : Bool := true
  deriving Repr, BEq, Inhabited

/-- The fields an admin may change while the world is open (§3.13, *adjustable*). -/
structure ConfigPatch where
  tradeFeeBps : Option Nat := none
  issueFeeBps : Option Nat := none
  dividendTaxBps : Option Nat := none
  orderFeeCents : Option Nat := none
  bondRates : Option (Array BondRate) := none
  deriving Repr, BEq, Inhabited

/-- The world's configuration. Times are world time in milliseconds. -/
structure WorldConfig where
  kind : WorldKind := .public
  startsAt : Time
  joinUntil : Time
  endsAt : Time
  dayLengthSeconds : Nat := 86400
  clock : ClockConfig := {}
  matching : MatchingConfig := {}
  economics : EconomicsConfig := {}
  rules : RulesConfig := {}
  house : HouseConfig := {}
  sandbox : Option SandboxConfig := none
  /-- 64 hex digits; secret until the world ends (§5.6). -/
  seed : String
  deriving Repr, BEq, Inhabited

namespace WorldConfig

/-- The world-day length `d` in milliseconds. -/
def dayMs (c : WorldConfig) : Int := c.dayLengthSeconds * 1000

/-- The initial price `P₀ = startingCashCents / initialShares` (§3.3). -/
def initialPrice (c : WorldConfig) : Nat :=
  c.economics.startingCashCents / c.economics.initialShares

/-- Whether the same-owner rules are relaxed to per-holder rules (§3.9, sandbox relaxation). -/
def sameOwnerTrading (c : WorldConfig) : Bool :=
  c.kind == .sandbox && (c.sandbox.map (·.sameOwnerTrading)).getD false

/-- The largest `maxCrossHoldingBps` that `validate` accepts with these limits:
`⌊((10 000 − maxTreasuryBps) · 10 000 − 1) / (10 000 + maxMarkupBps)⌋` (8 181 with the defaults). -/
def crossHoldingBound (maxMarkupBps maxTreasuryBps : Nat) : Nat :=
  ((10000 - maxTreasuryBps) * 10000 - 1) / (10000 + maxMarkupBps)

private def inRange (name : String) (v lo hi : Nat) : Except String Unit :=
  if lo ≤ v && v ≤ hi then pure ()
  else throw s!"{name} must be between {lo} and {hi}, got {v}"

private def require (cond : Bool) (msg : String) : Except String Unit :=
  if cond then pure () else throw msg

/-- Validate a configuration (`422 invalid_config` otherwise). Checks the bounds of
`WorldConfig` in docs/openapi.yaml and the cross-field conditions of design §3.3, §4.6 and §4.7. -/
def validate (c : WorldConfig) : Except String Unit := do
  require (c.startsAt < c.endsAt) "startsAt must be before endsAt"
  require (c.startsAt ≤ c.joinUntil && c.joinUntil ≤ c.endsAt)
    "joinUntil must lie between startsAt and endsAt"
  inRange "dayLengthSeconds" c.dayLengthSeconds 60 86400
  match c.clock.mode with
  | .scaled => inRange "clock.scale" c.clock.scale 1 3600
  | _ => pure ()
  if c.kind == .public then
    require (c.clock.mode == .wall) "public worlds use the wall clock"
    require c.sandbox.isNone "sandbox settings are only allowed in sandbox worlds"
  require ((Prng.seedWords c.seed).isSome) "seed must be 64 lower-case hex digits"
  -- matching
  let k := c.matching.call
  inRange "matching.call.intervalSeconds" k.intervalSeconds 10 86400
  inRange "matching.call.randomEndSeconds" k.randomEndSeconds 0 600
  inRange "matching.call.cancelLockSeconds" k.cancelLockSeconds 0 3600
  inRange "matching.call.bandBps" k.bandBps 100 10000
  if c.matching.mode == .call then
    require (k.randomEndSeconds + k.cancelLockSeconds < k.intervalSeconds)
      "matching.call: randomEndSeconds + cancelLockSeconds must be below intervalSeconds"
  let m := c.matching.continuous
  inRange "matching.continuous.openSecondOfDay" m.openSecondOfDay 0 86400
  inRange "matching.continuous.closeSecondOfDay" m.closeSecondOfDay 0 86400
  inRange "matching.continuous.openingAuctionSeconds" m.openingAuctionSeconds 10 3600
  inRange "matching.continuous.closingAuctionSeconds" m.closingAuctionSeconds 10 3600
  inRange "matching.continuous.volatilityAuctionSeconds" m.volatilityAuctionSeconds 10 3600
  inRange "matching.continuous.randomEndSeconds" m.randomEndSeconds 0 600
  inRange "matching.continuous.staticBandBps" m.staticBandBps 100 10000
  inRange "matching.continuous.dynamicBandBps" m.dynamicBandBps 50 10000
  inRange "matching.continuous.speedBumpMinMs" m.speedBumpMinMs 0 10000
  inRange "matching.continuous.speedBumpMaxMs" m.speedBumpMaxMs 0 10000
  require (m.speedBumpMinMs ≤ m.speedBumpMaxMs) "speedBumpMinMs must not exceed speedBumpMaxMs"
  if c.matching.mode == .continuous then
    require (m.openingAuctionSeconds ≤ m.openSecondOfDay)
      "the opening auction must start within the world day (openingAuctionSeconds ≤ openSecondOfDay)"
    require (m.openSecondOfDay + m.randomEndSeconds + m.closingAuctionSeconds < m.closeSecondOfDay)
      "the continuous phase must not be empty (openSecondOfDay + randomEndSeconds + closingAuctionSeconds < closeSecondOfDay)"
    require (m.closeSecondOfDay + m.randomEndSeconds ≤ c.dayLengthSeconds)
      "the closing auction must clear within the world day (closeSecondOfDay + randomEndSeconds ≤ dayLengthSeconds)"
  -- economics
  let e := c.economics
  inRange "economics.startingCashCents" e.startingCashCents 100 1000000000000
  inRange "economics.initialShares" e.initialShares 1000 100000000
  inRange "economics.ipoReleaseBpsPerDay" e.ipoReleaseBpsPerDay 1 10000
  inRange "economics.tradeFeeBps" e.tradeFeeBps 0 1000
  inRange "economics.issueFeeBps" e.issueFeeBps 0 2000
  inRange "economics.dividendTaxBps" e.dividendTaxBps 0 5000
  inRange "economics.orderFeeCents" e.orderFeeCents 0 100000
  inRange "economics.bondRates (count)" e.bondRates.size 1 10
  for r in e.bondRates do
    inRange "economics.bondRates.maturityDays" r.maturityDays 1 365
    inRange "economics.bondRates.rateBpsPerDay" r.rateBpsPerDay 0 1000
  require ((e.bondRates.map (·.maturityDays)).toList.eraseDups.length == e.bondRates.size)
    "economics.bondRates: maturities must be distinct"
  inRange "economics.minBondCents" e.minBondCents 1 1000000000000
  inRange "economics.earlyRedemptionPenaltyBps" e.earlyRedemptionPenaltyBps 0 10000
  require (e.startingCashCents % e.initialShares == 0)
    "the initial price startingCashCents / initialShares must be an integer"
  require (validPrice c.initialPrice) "the initial price must be a valid price on the tick grid"
  -- rules
  let r := c.rules
  inRange "rules.maxStakeBps" r.maxStakeBps 1 10000
  inRange "rules.maxTreasuryBps" r.maxTreasuryBps 0 5000
  inRange "rules.maxCrossHoldingBps" r.maxCrossHoldingBps 0 10000
  inRange "rules.maxIssueBpsPer7Days" r.maxIssueBpsPer7Days 0 10000
  inRange "rules.orderCollarBps" r.orderCollarBps 100 100000
  inRange "rules.marketProtectionBps" r.marketProtectionBps 0 5000
  inRange "rules.maxOpenOrders" r.maxOpenOrders 1 1000
  inRange "rules.maxOrderQty" r.maxOrderQty 1 100000000
  inRange "rules.maxBonds" r.maxBonds 1 1000
  inRange "rules.markWindowSeconds" r.markWindowSeconds 0 604800
  inRange "rules.markMinVolumeBps" r.markMinVolumeBps 0 10000
  inRange "rules.maxMarkdownBps" r.maxMarkdownBps 0 10000
  inRange "rules.maxMarkupBps" r.maxMarkupBps 0 10000
  inRange "rules.liquidationNavBps" r.liquidationNavBps 0 10000
  inRange "rules.liquidationDays" r.liquidationDays 1 365
  inRange "rules.agentsPerOwner" r.agentsPerOwner 1 100
  require (r.maxCrossHoldingBps * (10000 + r.maxMarkupBps) < (10000 - r.maxTreasuryBps) * 10000)
    s!"rules.maxCrossHoldingBps · (10 000 + maxMarkupBps) must be below (10 000 − maxTreasuryBps) · 10 000, so that circular cross-holdings cannot raise book values without bound (at most {crossHoldingBound r.maxMarkupBps r.maxTreasuryBps} bps with these limits)"
  -- house
  let h := c.house
  inRange "house.turnSeconds" h.turnSeconds 1 3600
  inRange "house.marketMaker.cashCentsPerCompany" h.marketMaker.cashCentsPerCompany 0 1000000000000
  inRange "house.marketMaker.spreadBps" h.marketMaker.spreadBps 0 5000
  inRange "house.marketMaker.quoteQty" h.marketMaker.quoteQty 1 100000000
  inRange "house.marketMaker.maxInventoryBps" h.marketMaker.maxInventoryBps 0 10000
  inRange "house.marketMaker.dailyLossLimitBps" h.marketMaker.dailyLossLimitBps 0 10000
  inRange "house.noiseTraders.count" h.noiseTraders.count 0 100
  inRange "house.noiseTraders.cashCents" h.noiseTraders.cashCents 0 1000000000000
  inRange "house.noiseTraders.ordersPerDay" h.noiseTraders.ordersPerDay 0 10000
  inRange "house.noiseTraders.maxQty" h.noiseTraders.maxQty 1 100000000
  inRange "house.noiseTraders.priceRangeBps" h.noiseTraders.priceRangeBps 0 5000
  inRange "house.noiseTraders.cashCentsPerCompany" h.noiseTraders.cashCentsPerCompany 0 1000000000000
  inRange "house.noiseTraders.topUpCapBps" h.noiseTraders.topUpCapBps 0 1000000
  inRange "house.fundamental.cashCents" h.fundamental.cashCents 0 1000000000000
  inRange "house.fundamental.buyBelowBps" h.fundamental.buyBelowBps 0 10000

/-- Apply a patch (no validation; see `validate`). -/
def patch (c : WorldConfig) (p : ConfigPatch) : WorldConfig :=
  { c with economics := { c.economics with
      tradeFeeBps := p.tradeFeeBps.getD c.economics.tradeFeeBps
      issueFeeBps := p.issueFeeBps.getD c.economics.issueFeeBps
      dividendTaxBps := p.dividendTaxBps.getD c.economics.dividendTaxBps
      orderFeeCents := p.orderFeeCents.getD c.economics.orderFeeCents
      bondRates := p.bondRates.getD c.economics.bondRates } }

end WorldConfig
end Agora
