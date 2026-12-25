import Agora.Core.Command
import Agora.Core.Book
import Agora.Core.Schedule

/-!
# Order validation (§4.2) and the rules against abuse (§3.9)

`validateOrder` checks a `PlaceOrder` in the order of §4.2 and reports the first failure. On
success it returns the order to accept; the caller sets its id, sequence number, status and
`effectiveAt` (which needs a random draw in continuous mode).
-/

namespace Agora

namespace WorldState

/-- Remaining quantity of a holder's open and pending orders in `sym` on one side. -/
def openQty (s : WorldState) (h : HolderId) (sym : Symbol) (side : Side) : Nat :=
  ((s.ordersOf h).filter (fun o => o.symbol == sym && o.side == side)).foldl
    (fun acc o => acc + o.remaining) 0

/-- Shares of `sym` that AGs other than `sym` hold or bid for: their positions plus the remaining
quantity of their open and pending buy orders (§3.9 rule 2a). -/
def crossHeld (s : WorldState) (sym : Symbol) : Nat :=
  let held := s.holders.foldl (init := 0) fun acc hid h =>
    if h.kind == .company && hid != sym then acc + h.position sym else acc
  (s.ordersIn sym).foldl (init := held) fun acc o =>
    if o.side == .buy && o.holder != sym && (s.holder o.holder).kind == .company then acc + o.remaining
    else acc

/-- Whether any holder of `party` has an open or pending order on `side` of `sym` (§3.9 rule 3). -/
def partyHasSide (s : WorldState) (party : BumpKey) (sym : Symbol) (side : Side) : Bool :=
  (s.ordersIn sym).any fun o => o.side == side && s.partyOf o.holder == party

/-- Whether holding `sym` is forbidden for `h` by the same-owner rule (§3.9 rule 1). -/
def sameOwnerRestricted (s : WorldState) (h : HolderId) (sym : Symbol) : Bool :=
  if s.config.sameOwnerTrading || h == sym then false else
  match (s.holder h).kind, (s.holder h).ownerId, s.company? sym with
  | .company, some o, some c => c.ownerId == o
  | _, _, _ => false

/-- The order collar (§3.9 rule 5): `ref·(10 000 − c) ≤ limit·10 000 ≤ ref·(10 000 + c)`. -/
def withinCollar (ref limit collarBps : Nat) : Bool :=
  (ref : Int) * (10000 - (collarBps : Int)) ≤ (limit : Int) * 10000 &&
    limit * 10000 ≤ ref * (10000 + collarBps)

/-- The limit a market order is converted to (§4.2). -/
def marketLimit (ref protectionBps : Nat) : Side → Nat
  | .buy => roundDown (scaleUpFloor ref protectionBps)
  | .sell => roundUp (scaleDownCeil ref protectionBps)

/-- Maximum open orders per holder and symbol (§3.9 rule 6). -/
def maxOrdersPerSymbol : Nat := 10

/-- Minimum float (§3.9 rule 7). -/
def minFloat : Nat := 1000

/-- Validate a new order at world time `now` (§4.2). -/
def validateOrder (s : WorldState) (now : Time) (p : PlaceOrder) : Except Rejection Order := do
  let cfg := s.config
  -- 1. world, holder, symbol
  if s.status != .open then reject .worldNotOpen "the world is not open for trading"
  let some h := s.holder? p.holder | reject .notFound "unknown holder" "holder"
  if h.frozen then reject .holderFrozen "the holder is frozen"
  if h.kind == .bank then reject .forbidden "the central bank does not trade"
  if h.kind == .company then
    if let some c := s.company? p.holder then
      if c.status == .liquidated then reject .companyLiquidated "the AG is liquidated"
  let some c := s.company? p.symbol | reject .symbolNotListed "unknown symbol" "symbol"
  if c.status != .active then reject .symbolNotListed "the symbol is not listed" "symbol"
  let some inst := s.instrument? p.symbol | reject .symbolNotListed "unknown symbol" "symbol"
  if inst.halted then reject .tradingHalted "trading in this symbol is halted" "symbol"
  -- 2. formats and ranges
  if !validClientOrderId p.clientOrderId then
    reject .invalidRequest "clientOrderId must be 1–64 characters of [A-Za-z0-9._:-]" "clientOrderId"
  if s.openClientIds.contains ⟨p.holder, p.clientOrderId⟩ then
    reject .idempotencyConflict "an open order already has this clientOrderId" "clientOrderId"
  -- the founding fund's offer is exempt from the size limit and the collar (Clarification, §5.8.2)
  let fundSell := p.holder == HolderId.ipo && p.side == .sell
  let maxQty := if fundSell then c.issued else min cfg.rules.maxOrderQty c.issued
  if p.quantity < 1 || p.quantity > maxQty then
    reject .quantityOutOfRange s!"quantity must be between 1 and {maxQty}" "quantity"
  let ref := inst.refPrice
  let limit ← match p.type, p.limitPrice with
    | .limit, some l =>
      if !validPrice l then reject .invalidTick s!"{l} is not a valid price on the tick grid" "limitPrice"
      if !fundSell && !withinCollar ref l cfg.rules.orderCollarBps then
        reject .priceOutsideCollar s!"the limit must be within the collar around {ref}" "limitPrice"
      pure l
    | .limit, none => reject .invalidRequest "a limit order needs limitPrice" "limitPrice"
    | .market, none => pure (marketLimit ref cfg.rules.marketProtectionBps p.side)
    | .market, some _ => reject .invalidRequest "a market order takes no limitPrice" "limitPrice"
  -- 3. abuse rules 1–3 and 6, treasury limit and minimum float for buybacks
  if s.sameOwnerRestricted p.holder p.symbol then
    reject .sameOwnerDealing "AGs of the same owner cannot trade each other's shares" "symbol"
  let own := p.holder == p.symbol
  -- outstanding shares stay fixed while a dividend is pending (§3.6.1)
  if own && c.pendingDividend.isSome then
    reject .dividendPending "no orders in the AG's own symbol while its dividend is pending" "symbol"
  if h.kind == .company && p.side == .buy && !own then
    let held := h.position p.symbol + s.openQty p.holder p.symbol .buy + p.quantity
    if held * 10000 > c.issued * cfg.rules.maxStakeBps then
      reject .stakeLimit "the order could take the holding above the stake limit" "quantity"
    if (s.crossHeld p.symbol + p.quantity) * 10000 > c.issued * cfg.rules.maxCrossHoldingBps then
      reject .crossHoldingLimit
        s!"AGs may hold at most {cfg.rules.maxCrossHoldingBps} bps of the issued shares of {p.symbol} together, open buy orders counted"
        "quantity"
  if h.kind == .company then
    if s.partyHasSide (s.partyOf p.holder) p.symbol p.side.opposite then
      reject .twoSidedOrders "an order on the other side of this symbol is open" "side"
  let mine := s.ordersOf p.holder
  if h.kind == .company && mine.length ≥ cfg.rules.maxOpenOrders then
    reject .tooManyOrders s!"at most {cfg.rules.maxOpenOrders} open orders" none
  if (mine.filter (·.symbol == p.symbol)).length ≥ maxOrdersPerSymbol then
    reject .tooManyOrders s!"at most {maxOrdersPerSymbol} open orders per symbol" "symbol"
  if own && p.side == .buy then
    let openBuys := s.openQty p.holder p.symbol .buy
    let treasuryAfter := s.treasury p.symbol + openBuys + p.quantity
    if treasuryAfter * 10000 > c.issued * cfg.rules.maxTreasuryBps then
      reject .treasuryLimit "treasury shares would exceed the treasury limit" "quantity"
    if s.outstanding p.symbol < openBuys + p.quantity + minFloat then
      reject .minFloat s!"at least {minFloat} shares must stay outstanding" "quantity"
  -- 4. reservation
  let feeBps := cfg.economics.tradeFeeBps
  -- house funds pay no order fee: it is an anti-spam lever for agents (Clarification, §3.8)
  let orderFee : Int := if h.kind == .company then cfg.economics.orderFeeCents else 0
  let reservedCash := if p.side == .buy then p.quantity * reservePerShare feeBps limit else 0
  if p.side == .buy then
    if h.availableCash < reservedCash + orderFee then
      reject .insufficientCash
        s!"the order needs {reservedCash + orderFee} cents but {h.availableCash} are available"
        "quantity"
  else
    if h.availableShares p.symbol < p.quantity then
      reject .insufficientShares
        s!"the order needs {p.quantity} shares but {h.availableShares p.symbol} are available"
        "quantity"
    if h.availableCash < orderFee then
      reject .insufficientCash s!"the order fee of {orderFee} cents is not available" none
  return { id := s.nextIds.order, clientOrderId := p.clientOrderId, holder := p.holder,
           symbol := p.symbol, side := p.side, type := p.type, limit, quantity := p.quantity,
           tif := p.tif, acceptedAt := now, effectiveAt := now, seq := s.nextIds.accept, feeBps,
           issueFeeBps := if own && p.side == .sell then cfg.economics.issueFeeBps else 0,
           reservedCash, status := .open }

/-- Whether cancels are locked in call mode (§4.6): from `scheduledAt − cancelLockSeconds` until
the round has cleared; never for a round after the season's last one. -/
def cancelLocked (s : WorldState) (now : Time) : Bool :=
  s.config.matching.mode == .call && s.status == .open && s.callRoundRuns s.schedule.nextPhaseAt &&
    now ≥ s.schedule.nextPhaseAt - s.config.matching.call.cancelLockSeconds * 1000

end WorldState
end Agora

namespace Agora.WorldState

/-- The candidate band of the auction an instrument is in, and for opening auctions the band its
price must lie in (§4.3, §4.7.1, §4.7.5): `none` if it is not in an auction. The first component
is `none` for an opening auction (candidates between the lowest and highest limit). -/
def auctionBands (s : WorldState) (sym : Symbol) : Option (Option Band × Option Band) := do
  let inst ← s.instrument? sym
  let m := s.config.matching.continuous
  match s.phaseOf sym with
  | .callAuction => some (some (Band.around inst.refPrice s.config.matching.call.bandBps), none)
  | .openingAuction =>
    let prevClose := inst.closePrice.getD (((s.company? sym).map (·.initialPrice)).getD inst.refPrice)
    some (none, some (Band.around prevClose m.staticBandBps))
  | .closingAuction => some (some (Band.around inst.staticRef m.staticBandBps), none)
  | .volatilityAuction => (inst.volatility.map (·.band)).map fun b => (some b, none)
  | _ => none

end Agora.WorldState
