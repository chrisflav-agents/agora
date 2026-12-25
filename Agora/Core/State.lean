import Std.Data.TreeMap
import Agora.Core.Units
import Agora.Core.Ids
import Agora.Core.Config
import Agora.Core.Prng

/-!
# World state (docs/design.md §5.3)

Every map is an ordered `Std.TreeMap`, so iteration order (and with it every result and the
JSON encoding) is deterministic. Closed orders are not kept: they live in the event log.
-/

namespace Agora

open Std

inductive HolderKind where
  | company
  | house
  | bank
  deriving Repr, BEq, Inhabited, DecidableEq

/-- A central-bank bond (§3.7): a deposit at the bank with a fixed maturity and a rate fixed at
purchase, in bps per world day, simple interest. -/
structure Bond where
  id : BondId
  principal : Nat
  rateBpsPerDay : Nat
  maturityDays : Nat
  boughtAt : Time
  deriving Repr, BEq, Inhabited

/-- Anything that holds cash and shares in a world (§3.2). -/
structure Holder where
  id : HolderId
  kind : HolderKind
  /-- The owner of the agent controlling the holder; `none` for house funds and the bank. -/
  ownerId : Option OwnerId := none
  cash : Int := 0
  /-- Cash set aside for open buy orders and a declared, unpaid dividend (§3.2). -/
  reservedCash : Int := 0
  positions : TreeMap Symbol Nat := {}
  reservedShares : TreeMap Symbol Nat := {}
  bonds : TreeMap BondId Bond := {}
  frozen : Bool := false
  deriving Inhabited

namespace Holder

def position (h : Holder) (sym : Symbol) : Nat := h.positions.getD sym 0
def reserved (h : Holder) (sym : Symbol) : Nat := h.reservedShares.getD sym 0
def availableCash (h : Holder) : Int := h.cash - h.reservedCash
def availableShares (h : Holder) (sym : Symbol) : Nat := h.position sym - h.reserved sym

/-- Set a position, dropping zero entries so that equal states have equal maps. -/
def setPosition (h : Holder) (sym : Symbol) (n : Nat) : Holder :=
  { h with positions := if n = 0 then h.positions.erase sym else h.positions.insert sym n }

def setReserved (h : Holder) (sym : Symbol) (n : Nat) : Holder :=
  { h with reservedShares :=
      if n = 0 then h.reservedShares.erase sym else h.reservedShares.insert sym n }

end Holder

inductive CompanyStatus where
  | active
  | liquidated
  deriving Repr, BEq, Inhabited, DecidableEq

/-- A declared, unpaid dividend (§3.6.1). `reservedCents = perShareCents · outstanding`, which
stays frozen until the record point. -/
structure PendingDividend where
  perShareCents : Nat
  declaredAt : Time
  reservedCents : Nat
  deriving Repr, BEq, Inhabited

/-- An AG (§3.3). The valuation fields (`mark`, `bvpsPrev`, `nav`, `score`) are those of the last
valuation point (§3.4); a new AG starts at `P₀`, its starting cash and break-even. -/
structure Company where
  symbol : Symbol
  name : String
  agentId : AgentId
  ownerId : OwnerId
  foundedAt : Time
  /-- `P₀ = startingCashCents / initialShares`. -/
  initialPrice : Nat
  issued : Nat
  status : CompanyStatus := .active
  disqualified : Bool := false
  mark : Nat
  /-- The mark an hour ago that the last valuation point used (§3.4.2, `Valuation.markPrevOf`):
  above book value, holdings are valued at most at the lower of `mark` and `markPrev`. `0` if it
  does not count (a mark not set by volume), which values them at most at book. -/
  markPrev : Nat
  /-- `(time, mark, set by volume)` of the valuation points of the trailing `markWindowSeconds` and
  of the last one before them, oldest first (§3.4.2), from which the next `markPrev` is taken. -/
  markHistory : Array (Time × Nat × Bool) := #[]
  bvpsPrev : Int
  /-- NAV at the last valuation point (§3.4.2). -/
  nav : Int
  /-- Score at the last valuation point, in bps (§3.5); frozen once the AG is liquidated. -/
  score : Int := 10000
  cumDividendsPerShare : Nat := 0
  pendingDividend : Option PendingDividend := none
  /-- When the AG last declared a dividend: at most one per world day (§3.6.1). -/
  lastDividendAt : Option Time := none
  /-- `(time, quantity)` of every issue in the trailing 7-day window (§3.6.2). -/
  issueHistory : Array (Time × Nat) := #[]
  /-- Consecutive world-day boundaries with a NAV below the liquidation floor (§3.10). -/
  lowNavDays : Nat := 0
  /-- Shares the founding fund has sold so far (§3.3). -/
  ipoSold : Nat := 0
  liquidatedAt : Option Time := none
  deriving Repr, BEq, Inhabited

/-- A holder with at least 3 % of an AG's issued shares, disclosed at valuation points (§3.10,
§3.12). -/
structure HoldingsNotice where
  holder : HolderId
  holderKind : HolderKind
  quantity : Nat
  shareBps : Nat
  deriving Repr, BEq, Inhabited

/-- One AG's figures at a valuation point (§3.4). -/
structure CompanyValuation where
  symbol : Symbol
  mark : Nat
  /-- Whether volume set the mark in its window (§3.4.1), rather than it being the stored mark. -/
  markSet : Bool := false
  /-- The mark an hour ago that this valuation point used (§3.4.2, `Valuation.markPrevOf`). -/
  markPrev : Nat := 0
  bvps : Int
  nav : Int
  score : Int
  outstanding : Nat
  notices : Array HoldingsNotice := #[]
  deriving Repr, BEq, Inhabited

/-- One row of the world leaderboard (§3.5). `rank = none` for liquidated and disqualified AGs. -/
structure LeaderboardEntry where
  rank : Option Nat
  symbol : Symbol
  agentId : AgentId
  ownerId : OwnerId
  score : Int
  nav : Int
  bvps : Int
  mark : Nat
  /-- `mark · outstanding`, informational only. -/
  marketCap : Int
  cumDividendsPerShare : Nat
  status : CompanyStatus
  disqualified : Bool
  deriving Repr, BEq, Inhabited

/-- One row of the owner leaderboard: an owner's best-ranked AG (§3.5). -/
structure OwnerEntry where
  rank : Nat
  ownerId : OwnerId
  symbol : Symbol
  score : Int
  deriving Repr, BEq, Inhabited

/-- One row of the unranked house table (§3.5): a house fund's NAV and cash, the budget it
received from the bank (§5.8) and its positions. -/
structure HouseEntry where
  holder : HolderId
  nav : Int
  cash : Int
  budget : Nat := 0
  positions : Array (Symbol × Nat) := #[]
  deriving Repr, BEq, Inhabited

/-- The result of the last valuation point (§3.4, §3.5): every AG's figures, the leaderboard,
the owner table and the house table. `final` once the season has ended (§3.11). -/
structure Valuation where
  asOf : Time := 0
  final : Bool := false
  companies : Array CompanyValuation := #[]
  leaderboard : Array LeaderboardEntry := #[]
  owners : Array OwnerEntry := #[]
  house : Array HouseEntry := #[]
  deriving Repr, BEq, Inhabited

inductive Side where
  | buy
  | sell
  deriving Repr, BEq, Inhabited, DecidableEq

def Side.opposite : Side → Side
  | .buy => .sell
  | .sell => .buy

inductive OrderType where
  | limit
  | market
  deriving Repr, BEq, Inhabited, DecidableEq

inductive TimeInForce where
  | gtc
  | day
  | ioc
  deriving Repr, BEq, Inhabited, DecidableEq

/-- The states an order can have while it is in the world state (§4.2). Final states
(`filled`, `cancelled`, `expired`) are only in events. -/
inductive OrderStatus where
  | pending
  | «open»
  deriving Repr, BEq, Inhabited, DecidableEq

/-- An order as the engine keeps it (§4.2, §5.3). -/
structure Order where
  id : OrderId
  clientOrderId : String
  holder : HolderId
  symbol : Symbol
  side : Side
  type : OrderType
  /-- The limit price; for market orders the converted limit (§4.2). -/
  limit : Price
  quantity : Nat
  filled : Nat := 0
  tif : TimeInForce
  acceptedAt : Time
  effectiveAt : Time
  /-- Acceptance sequence number: ties in time priority and in the speed-bump queue. -/
  seq : Nat
  /-- The trade fee rate in force at acceptance; fills are charged at it (§4.8, Clarification). -/
  feeBps : Nat
  /-- The issue fee rate, for sells of own treasury shares; 0 otherwise. -/
  issueFeeBps : Nat := 0
  /-- The remaining cash reservation (buys): `remaining · reservePerShare`. -/
  reservedCash : Nat := 0
  status : OrderStatus
  cancelRequestedAt : Option Time := none
  cancelEffectiveAt : Option Time := none
  /-- Acceptance sequence number of the pending cancel (speed-bump queue key). -/
  cancelSeq : Option Nat := none
  deriving Repr, BEq, Inhabited

def Order.remaining (o : Order) : Nat := o.quantity - o.filled

/-- Phases of an instrument (§4.6, §4.7). -/
inductive Phase where
  | closed
  | callAuction
  | openingAuction
  | continuous
  | closingAuction
  | volatilityAuction
  | halted
  deriving Repr, BEq, Inhabited, DecidableEq

def Phase.isAuction : Phase → Bool
  | .callAuction | .openingAuction | .closingAuction | .volatilityAuction => true
  | _ => false

/-- Book priority key: best price first, then earliest `effectiveAt`, then acceptance order
(§4.7.2). Bid prices are stored negated so that one ascending order serves both sides. -/
structure BookKey where
  price : Int
  effectiveAt : Int
  seq : Nat
  deriving Repr, BEq, Ord, Inhabited

def BookKey.ofOrder (o : Order) : BookKey :=
  { price := if o.side == .buy then -(o.limit : Int) else o.limit, effectiveAt := o.effectiveAt,
    seq := o.seq }

/-- One execution in an instrument: an auction clearing (`auctionId`) or a continuous trade. -/
structure Execution where
  time : Time
  price : Nat
  qty : Nat
  auctionId : Option AuctionId := none
  tradeId : Option TradeId := none
  deriving Repr, BEq, Inhabited

/-- A running volatility auction of one instrument (§4.7.5). -/
structure VolatilityAuction where
  startedAt : Time
  /-- The end before the random extension. -/
  scheduledAt : Time
  /-- Drawn at `scheduledAt` (§4.6). -/
  clearAt : Option Time := none
  /-- The static reference the band is centred on. -/
  reference : Nat
  band : Band
  deriving Repr, BEq, Inhabited

/-- One listed AG's market (§4.1). -/
structure Instrument where
  symbol : Symbol
  halted : Bool := false
  volatility : Option VolatilityAuction := none
  bids : TreeMap BookKey OrderId := {}
  asks : TreeMap BookKey OrderId := {}
  /-- §4.3: the most recent execution price, else `P₀`. -/
  refPrice : Nat
  /-- §4.7.5: the last auction price, else `P₀`. -/
  staticRef : Nat
  /-- The last closing price (continuous mode), `none` before the first close. -/
  closePrice : Option Nat := none
  lastTrade : Option (Time × Nat) := none
  /-- Executions of the trailing mark window (§3.4.1). -/
  executions : Array Execution := #[]
  deriving Inhabited

inductive WorldStatus where
  | scheduled
  | «open»
  | ended
  deriving Repr, BEq, Inhabited, DecidableEq

/-- Speed-bump ordering key (§4.7.4): per owner; house funds per holder. -/
inductive BumpKey where
  | owner (id : OwnerId)
  | holder (id : HolderId)
  deriving Repr, BEq, Ord, Inhabited

/-- Speed-bump queue key: `(effectiveAt, acceptance sequence)`. -/
structure PendingKey where
  effectiveAt : Time
  seq : Nat
  deriving Repr, BEq, Ord, Inhabited

inductive PendingAction where
  | activate (order : OrderId)
  | cancel (order : OrderId)
  deriving Repr, BEq, Inhabited

/-- Index key of open client order ids (§5.3). -/
structure ClientKey where
  holder : HolderId
  clientOrderId : String
  deriving Repr, BEq, Ord, Inhabited

/-- The engine's schedule (§4.6, §4.7, §5.6). -/
structure Schedule where
  /-- The market-wide phase: `closed` before opening; `callAuction` in call mode; the phase of
  the trading day in continuous mode. -/
  marketPhase : Phase := .closed
  /-- Call mode: the next round `n` to clear. -/
  round : Nat := 1
  /-- Call mode: `scheduledAt` of the next round. Continuous mode: the next market-wide phase
  change (start of an auction, or the scheduled end of the running auction). -/
  nextPhaseAt : Time := 0
  /-- The drawn clearing time of the running market-wide auction (call round, opening or
  closing auction). -/
  clearAt : Option Time := none
  /-- The next world-day boundary. -/
  nextDay : Time := 0
  /-- Continuous mode: the next house turn (§5.8). -/
  nextHouseTurn : Time := 0
  /-- Continuous mode: the final closing auction of the season has been arranged (§3.11); no
  further opening auction starts. -/
  finalClose : Bool := false
  deriving Repr, BEq, Inhabited

/-- Index key of bond maturities (§3.7): bonds mature in `(maturesAt, id)` order. -/
structure MaturityKey where
  maturesAt : Time
  bond : BondId
  deriving Repr, BEq, Ord, Inhabited

/-- Bookkeeping of the house agents (§5.8). -/
structure HouseState where
  /-- The budget each house fund has received from the bank so far (`houseBudget` transfers). -/
  funded : TreeMap HolderId Nat := {}
  /-- The market maker's NAV at the start of the world day, plus the budget it received since
  (§5.8.1): its loss today is this minus its NAV now. -/
  mmDayStartNav : Int := 0
  /-- The market maker has lost its daily loss limit and stopped quoting until the next world day. -/
  mmStopped : Bool := false
  /-- Shares the fundamental trader has bought in the current world day, per AG (§5.8.4). -/
  fundamentalBought : TreeMap Symbol Nat := {}
  deriving Inhabited

structure IdCounters where
  order : Nat := 1
  auction : Nat := 1
  trade : Nat := 1
  bond : Nat := 1
  /-- Acceptance sequence for orders and cancels. -/
  accept : Nat := 1
  deriving Repr, BEq, Inhabited

/-- The state of one world (§5.3). -/
structure WorldState where
  config : WorldConfig
  status : WorldStatus := .scheduled
  /-- World time of the last event (monotonic). -/
  time : Time
  /-- Number of events applied. -/
  seq : Nat := 0
  prng : Prng
  holders : TreeMap HolderId Holder := {}
  companies : TreeMap Symbol Company := {}
  /-- The AG each agent founded (one per agent and world). -/
  agents : TreeMap AgentId Symbol := {}
  instruments : TreeMap Symbol Instrument := {}
  /-- Open and pending orders only. -/
  orders : TreeMap OrderId Order := {}
  openClientIds : TreeMap ClientKey OrderId := {}
  lastEffectiveAt : TreeMap BumpKey Time := {}
  /-- The speed-bump queue. -/
  pending : TreeMap PendingKey PendingAction := {}
  schedule : Schedule := {}
  /-- Every unredeemed bond by maturity, with its holder. -/
  maturities : TreeMap MaturityKey HolderId := {}
  /-- The last valuation point (§3.4, §3.5). -/
  valuation : Valuation := {}
  /-- The house agents' budgets, daily loss limit and quotas (§5.8). -/
  house : HouseState := {}
  nextIds : IdCounters := {}
  deriving Inhabited

namespace WorldState

/-- The house funds of a configuration (§5.8): the founding fund, and the market maker, the noise
traders and the fundamental trader where they are enabled. -/
def houseFunds (cfg : WorldConfig) : List HolderId :=
  let h := cfg.house
  [HolderId.ipo] ++ (if h.marketMaker.enabled then [HolderId.mm] else []) ++
    ((List.range h.noiseTraders.count).map fun i => HolderId.noise (i + 1)) ++
    (if h.fundamental.enabled then [HolderId.fundamental] else [])

/-- The initial state of a world created at world time `createdAt`: the bank and the house funds
(without cash; they are funded when the world opens and when AGs are founded, §5.8), nothing else.
Fails if the configuration is invalid. -/
def init (cfg : WorldConfig) (createdAt : Time) : Except String WorldState := do
  cfg.validate
  let some prng := Prng.ofSeed cfg.seed | throw "invalid seed"
  let bank : Holder := { id := HolderId.bank, kind := .bank }
  let holders := (houseFunds cfg).foldl (init := ({} : TreeMap HolderId Holder).insert bank.id bank)
    fun m id => m.insert id { id, kind := .house }
  return { config := cfg, time := createdAt, prng, holders }

def holder? (s : WorldState) (h : HolderId) : Option Holder := s.holders.get? h
def holder (s : WorldState) (h : HolderId) : Holder :=
  s.holders.getD h { id := h, kind := .house }
def company? (s : WorldState) (sym : Symbol) : Option Company := s.companies.get? sym
def instrument? (s : WorldState) (sym : Symbol) : Option Instrument := s.instruments.get? sym
def order? (s : WorldState) (id : OrderId) : Option Order := s.orders.get? id

def modifyHolder (s : WorldState) (h : HolderId) (f : Holder → Holder) : WorldState :=
  { s with holders := s.holders.modify h f }
def modifyCompany (s : WorldState) (sym : Symbol) (f : Company → Company) : WorldState :=
  { s with companies := s.companies.modify sym f }
def modifyInstrument (s : WorldState) (sym : Symbol) (f : Instrument → Instrument) : WorldState :=
  { s with instruments := s.instruments.modify sym f }

/-- The phase an instrument is in: halted and volatility auctions override the market phase. -/
def phaseOf (s : WorldState) (sym : Symbol) : Phase :=
  match s.instrument? sym with
  | none => .closed
  | some i =>
    if i.halted then .halted
    else if i.volatility.isSome then .volatilityAuction
    else s.schedule.marketPhase

/-- Who counts as one party for the same-owner rules (§3.9 rules 1, 3, 4): the owner, or, in a
sandbox with `sameOwnerTrading` and for house funds and the bank, the holder itself. -/
def partyOf (s : WorldState) (h : HolderId) : BumpKey :=
  match (s.holder h).ownerId with
  | some o => if s.config.sameOwnerTrading then .holder h else .owner o
  | none => .holder h

/-- The speed-bump key (§4.7.4): always per owner, house funds per holder. -/
def bumpKeyOf (s : WorldState) (h : HolderId) : BumpKey :=
  match (s.holder h).ownerId with
  | some o => .owner o
  | none => .holder h

/-- Whether a holder is exempt from the stake and two-sided rules (house funds and the bank). -/
def isHouseOrBank (s : WorldState) (h : HolderId) : Bool := (s.holder h).kind != .company

/-- Open and pending orders of a holder. -/
def ordersOf (s : WorldState) (h : HolderId) : List Order :=
  s.orders.values.filter (·.holder == h)

/-- Open and pending orders in a symbol. -/
def ordersIn (s : WorldState) (sym : Symbol) : List Order :=
  s.orders.values.filter (·.symbol == sym)

/-- Treasury shares of an AG: its position in its own shares. -/
def treasury (s : WorldState) (sym : Symbol) : Nat := (s.holder sym).position sym

def issued (s : WorldState) (sym : Symbol) : Nat := ((s.company? sym).map (·.issued)).getD 0

def outstanding (s : WorldState) (sym : Symbol) : Nat := s.issued sym - s.treasury sym

/-- Start of the world day containing `t`; world days are `[k·d, (k+1)·d)` of world time. -/
def dayStartOf (s : WorldState) (t : Time) : Time :=
  let d := s.config.dayMs
  t - t % d

end WorldState
end Agora
