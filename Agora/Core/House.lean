import Agora.Core.Rules
import Agora.Core.Valuation

/-!
# House agents (docs/design.md §5.8)

The decisions of the market maker, the noise traders and the fundamental trader, as pure
functions of the public market view (each AG's book value and mark of the last valuation point,
its reference price, the phase) and the agent's own holder. The engine (`Engine.houseTurn` in
Step.lean) runs them at every house turn and sends their orders through the normal validation;
the founding fund (§5.8.2) lives in Step.lean.

The market maker and the fundamental trader keep at most one order per AG and side: a *target*
`(limit, quantity)` or none. The engine keeps an order that matches its target and replaces one
that does not. Noise traders draw fresh `day` orders from the engine's PRNG.
-/

namespace Agora

namespace WorldState

/-- The valuation price of a listed AG from the last valuation point, `min(mark, BVPS_prev)`;
0 for liquidated AGs (§3.4.2). -/
def lastValuationPrice (s : WorldState) (sym : Symbol) : Nat :=
  match s.company? sym with
  | some c =>
    if c.status == .active then Valuation.valuationPrice s.config.rules.maxMarkdownBps c.mark c.bvpsPrev
    else 0
  | none => 0

/-- A house fund's NAV at `t` with the prices of the last valuation point (§3.4.2). -/
def houseNav (s : WorldState) (h : Holder) (t : Time) : Int :=
  h.navAt s.config.dayMs t s.lastValuationPrice

/-- The listed AGs the house agents trade in: active and not halted. -/
def houseSymbols (s : WorldState) : List Symbol :=
  s.companies.toList.filterMap fun (sym, c) =>
    if c.status == .active && !(((s.instrument? sym).map (·.halted)).getD true) then some sym else none

/-- Whether a limit lies within the order collar around the symbol's reference price (§3.9
rule 5); house quotes outside it are not placed. -/
def inCollar (s : WorldState) (sym : Symbol) (limit : Nat) : Bool :=
  match s.instrument? sym with
  | some i => withinCollar i.refPrice limit s.config.rules.orderCollarBps
  | none => false

end WorldState

/-- An order the market maker or the fundamental trader wants to have in the book. -/
structure HouseTarget where
  limit : Nat
  quantity : Nat
  deriving Repr, BEq, Inhabited

namespace MarketMaker

/-- The position at which the market maker stops bidding: `maxInventoryBps` of `issued`. -/
def inventoryLimit (cfg : MarketMakerConfig) (issued : Nat) : Nat := issued * cfg.maxInventoryBps / 10000

/-- The inventory skew in bps: 1 bps per 1 % of the inventory limit held (§5.8.1). -/
def skewBps (cfg : MarketMakerConfig) (issued position : Nat) : Nat :=
  let lim := inventoryLimit cfg issued
  if lim = 0 then 0 else min 100 (position * 100 / lim)

/-- The market maker's quotes in `sym` (§5.8.1): around `f = BVPS_prev`, a bid at
`roundDown(f · (10 000 − spreadBps/2 − skew) / 10 000)` and an ask at
`roundUp(f · (10 000 + spreadBps/2 − skew) / 10 000)`, each for `quoteQty` shares; no bid once the
position reaches the inventory limit or the cash runs out, no ask without shares. `freeCash` is the
cash it can spend on this bid (available cash plus the reservation of the bid it replaces). -/
def quotes (cfg : MarketMakerConfig) (s : WorldState) (sym : Symbol) (h : Holder) (freeCash : Int) :
    Option HouseTarget × Option HouseTarget := Id.run do
  let some c := s.company? sym | return (none, none)
  let f := c.bvpsPrev.toNat
  if f = 0 then return (none, none)
  let pos := h.position sym
  let skew := skewBps cfg c.issued pos
  let half := cfg.spreadBps / 2
  let bidPx := roundDown (f * (10000 - min 10000 (half + skew)) / 10000)
  let askRaw := ceilDiv (f * (10000 + half - min (10000 + half) skew)) 10000
  let askPx := max (roundUp askRaw) (nextPrice bidPx)
  let lim := inventoryLimit cfg c.issued
  let feeBps := s.config.economics.tradeFeeBps
  let affordable := if bidPx = 0 then 0 else (max 0 freeCash).toNat / reservePerShare feeBps bidPx
  let bidQty := min cfg.quoteQty (min (lim - pos) affordable)
  let askQty := min cfg.quoteQty pos
  let bid := if bidQty > 0 && bidPx ≥ 1 && s.inCollar sym bidPx then some ⟨bidPx, bidQty⟩ else none
  let ask := if askQty > 0 && validPrice askPx && s.inCollar sym askPx then some ⟨askPx, askQty⟩
    else none
  return (bid, ask)

/-- Whether the market maker has lost more than `dailyLossLimitBps` of its NAV since the start of
the world day (net of budget received since). -/
def overLossLimit (cfg : MarketMakerConfig) (dayStartNav nav : Int) : Bool :=
  (dayStartNav - nav) * 10000 > dayStartNav * cfg.dailyLossLimitBps

end MarketMaker

namespace NoiseTrader

/-- House turns per world day (§5.8.3): rounds per day in call mode, `turnSeconds` steps of the
trading hours in continuous mode. -/
def turnsPerDay (cfg : WorldConfig) : Nat :=
  match cfg.matching.mode with
  | .call => max 1 (cfg.dayLengthSeconds / cfg.matching.call.intervalSeconds)
  | .continuous =>
    let m := cfg.matching.continuous
    max 1 ((m.closeSecondOfDay - m.openSecondOfDay) / cfg.house.turnSeconds)

/-- One noise order (§5.8.3): an AG drawn uniformly, a side drawn uniformly (a sell only if the
trader has shares of that AG to sell, otherwise a buy), a quantity in `[1, maxQty]` and `k` in
`[−priceRangeBps, priceRangeBps]`; the limit is `roundDown(⌊BVPS·(10 000 + k)/10 000⌋)` for buys and
`roundUp(⌈BVPS·(10 000 + k)/10 000⌉)` for sells, time in force `ioc`: the order takes what the
book offers at the next auction (or at once in continuous trading) and expires, so that noise
orders never pile up against the limit of open orders per symbol (§3.9 rule 6). -/
def draw (cfg : NoiseTradersConfig) (s : WorldState) (syms : Array Symbol) (h : Holder) (g : Prng) :
    Option PlaceOrder × Prng := Id.run do
  if syms.isEmpty then return (none, g)
  let (i, g) := g.below syms.size
  let sym := syms[i]!
  let (sideN, g) := g.below 2
  let (q, g) := g.below cfg.maxQty
  let r : Int := cfg.priceRangeBps
  let (k, g) := g.range (-r) r
  let some c := s.company? sym | return (none, g)
  let f := c.bvpsPrev.toNat
  let avail := h.availableShares sym
  let side := if sideN == 1 && avail > 0 then Side.sell else .buy
  let x := (f : Int) * (10000 + k)
  let limit := match side with
    | .buy => roundDown (x / 10000).toNat
    | .sell => roundUp (ceilDiv x.toNat 10000)
  let qty := if side == .sell then min (q + 1) avail else q + 1
  if limit < 1 || qty == 0 then return (none, g)
  return (some { holder := h.id, clientOrderId := "", symbol := sym, side, quantity := qty,
                 limitPrice := some limit, tif := .ioc }, g)

/-- How many orders a noise trader places at one house turn: it draws `r` uniformly from
`[0, turnsPerDay)` and places one order iff `r < ordersPerDay mod turnsPerDay`, plus
`⌊ordersPerDay / turnsPerDay⌋` orders at every turn (§5.8.3: at least one per turn once
`ordersPerDay ≥ turnsPerDay`). -/
def count (cfg : NoiseTradersConfig) (turns : Nat) (g : Prng) : Nat × Prng :=
  let (r, g) := g.below turns
  (cfg.ordersPerDay / turns + (if r < cfg.ordersPerDay % turns then 1 else 0), g)

end NoiseTrader

namespace Fundamental

/-- The fundamental trader's daily quota per AG: 1 % of its outstanding shares (§5.8.4). -/
def dailyQuotaBps : Nat := 100

/-- The fundamental trader's targets in `sym` (§5.8.4): a buy at the threshold
`roundDown(BVPS · (10 000 − buyBelowBps) / 10 000)` while the mark is below it, for what is left of
its daily quota and its cash; a sell of all its shares at `roundUp(BVPS)`. -/
def targets (cfg : FundamentalConfig) (s : WorldState) (sym : Symbol) (h : Holder) (freeCash : Int) :
    Option HouseTarget × Option HouseTarget := Id.run do
  let some c := s.company? sym | return (none, none)
  let f := c.bvpsPrev.toNat
  if f = 0 then return (none, none)
  let threshold := roundDown (f * (10000 - min 10000 cfg.buyBelowBps) / 10000)
  let quota := ceilDiv (s.outstanding sym * dailyQuotaBps) 10000
  let bought := s.house.fundamentalBought.getD sym 0
  let feeBps := s.config.economics.tradeFeeBps
  let affordable := if threshold = 0 then 0
    else (max 0 freeCash).toNat / reservePerShare feeBps threshold
  let buyQty := min (quota - bought) affordable
  let buy := if c.mark < threshold && buyQty > 0 && threshold ≥ 1 && s.inCollar sym threshold
    then some ⟨threshold, buyQty⟩ else none
  let sellPx := roundUp f
  let pos := h.position sym
  let sell := if pos > 0 && validPrice sellPx && s.inCollar sym sellPx then some ⟨sellPx, pos⟩
    else none
  return (buy, sell)

end Fundamental
end Agora
