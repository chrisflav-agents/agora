import Agora.Core.Step

/-!
# Public market data (docs/design.md §4.9)

Pure views of the state: the instrument list with the figures of the last valuation point, the
aggregated book, the indicative auction price, candles computed from executions, the holdings
notices and the leaderboard. No order or holder identity appears in them, except in the holdings
notices (≥ 3 %, §3.12). The auction history with its supply and demand curves is the
`AuctionCleared` events.
-/

namespace Agora.MarketData

/-- One row of the instrument list. -/
structure InstrumentSummary where
  symbol : Symbol
  name : String
  phase : Phase
  lastPrice : Option Nat
  markPrice : Nat
  refPrice : Nat
  bvpsCents : Int
  navCents : Int
  /-- `markPrice · outstanding`, informational only. -/
  marketCapCents : Int
  score : Int
  cumulativeDividendsPerShareCents : Nat
  status : CompanyStatus
  issued : Nat
  treasury : Nat
  outstanding : Nat
  halted : Bool
  deriving Repr, BEq, Inhabited

def summary (s : WorldState) (sym : Symbol) : Option InstrumentSummary := do
  let c ← s.company? sym
  let i ← s.instrument? sym
  return { symbol := sym, name := c.name, phase := s.phaseOf sym,
           lastPrice := i.lastTrade.map (·.2), markPrice := c.mark, refPrice := i.refPrice,
           bvpsCents := c.bvpsPrev, navCents := c.nav,
           marketCapCents := (c.mark * s.outstanding sym : Nat), score := c.score,
           cumulativeDividendsPerShareCents := c.cumDividendsPerShare, status := c.status,
           issued := c.issued, treasury := s.treasury sym,
           outstanding := s.outstanding sym, halted := i.halted }

def instruments (s : WorldState) : Array InstrumentSummary :=
  (s.companies.keys.filterMap (summary s)).toArray

/-- The aggregated public book: price levels with total quantity and order count, best first
(default depth 20). Pending orders are invisible (§4.7.4). -/
structure BookView where
  bids : Array Level
  asks : Array Level
  deriving Repr, BEq, Inhabited

def book (s : WorldState) (sym : Symbol) (depth : Nat := 20) : BookView :=
  match s.instrument? sym with
  | none => { bids := #[], asks := #[] }
  | some i =>
    let side (ids : List OrderId) := aggregateLevels (ids.filterMap s.order?) depth
    { bids := side (i.side .buy), asks := side (i.side .sell) }

/-- The indicative price and volume of the auction an instrument is in, if it ran now (§4.6).
Uses the same bands and algorithm as the clearing; `none` outside auctions and when nothing
would execute. -/
def indicative (s : WorldState) (sym : Symbol) : Option Auction.Clearing := do
  let (band?, check) ← s.auctionBands sym
  let i ← s.instrument? sym
  let os := (s.ordersIn sym).filter (·.status == .open)
  let buys := (os.filter (·.side == .buy)).toArray.map Engine.toAOrder
  let sells := (os.filter (·.side == .sell)).toArray.map Engine.toAOrder
  let band ← match band? with
    | some b => some b
    | none => Auction.openingBand buys sells
  let r ← Auction.clearingPrice buys sells band i.refPrice
  match check with
  | some chk => if chk.contains r.price then some r else none
  | none => some r

/-- An OHLC candle. -/
structure Candle where
  start : Time
  open_ : Nat
  high : Nat
  low : Nat
  close : Nat
  volume : Nat
  deriving Repr, BEq, Inhabited

/-- Candles of `intervalMs` (1 min … 1 day) from executions in time order; empty intervals are
left out. Intervals are aligned to the Unix epoch. -/
def candles (execs : Array Execution) (intervalMs : Nat) : Array Candle := Id.run do
  let iv : Int := max intervalMs 1
  let mut out : Array Candle := #[]
  for e in execs do
    let start := e.time - e.time % iv
    match out.back? with
    | some c =>
      if c.start == start then
        out := out.pop.push { c with high := max c.high e.price, low := min c.low e.price,
                                     close := e.price, volume := c.volume + e.qty }
      else
        out := out.push { start, open_ := e.price, high := e.price, low := e.price,
                          close := e.price, volume := e.qty }
    | none =>
      out := out.push { start, open_ := e.price, high := e.price, low := e.price,
                        close := e.price, volume := e.qty }
  return out

/-- Holders with at least 3 % of an AG's issued shares at the last valuation point (§3.12),
the bank's leftover shares included (§3.10). -/
def holdingsNotices (s : WorldState) (sym : Symbol) : Array HoldingsNotice :=
  ((s.valuation.companies.find? (·.symbol == sym)).map (·.notices)).getD #[]

/-- The leaderboard as of the last valuation point (§3.5): ranked AGs first, then the
unranked ones; `final` once the season has ended. -/
def leaderboard (s : WorldState) : Valuation := s.valuation

end Agora.MarketData
