import Agora.Core.Apply
import Agora.Core.Rules
import Agora.Core.Continuous
import Agora.Core.Schedule
import Agora.Core.Auction
import Agora.Core.Corporate
import Agora.Core.Valuation
import Agora.Core.House

/-!
# Deciding commands (§5.1, §5.4)

`decide` turns a command into events. It first does everything that was due up to the
envelope's time (as `Tick` would), then the command, then whatever became due at that same time
(a speed bump of 0 ms). Every event is applied as soon as it is produced, so later decisions of
the same step see its effect; `step` returns the events and the resulting state, and folding
`apply` over the events reproduces that state (invariant I11).

Random draws come from a copy of the PRNG; a step that drew ends with one `PrngAdvanced` event.
-/

namespace Agora

open Std

/-- The context of a decision in progress. -/
structure Ctx where
  st : WorldState
  events : Array Event := #[]
  prng : Prng
  now : Time

abbrev M := StateM Ctx

namespace Engine

def state : M WorldState := return (← get).st
def now : M Time := return (← get).now

def emit (b : EventBody) : M Unit :=
  modify fun c =>
    let e : Event := { seq := c.st.seq + 1, time := c.now, body := b }
    { c with st := c.st.apply e, events := c.events.push e }

/-- A uniform draw from `[lo, hi]`. -/
def draw (lo hi : Int) : M Int := do
  let c ← get
  let (x, g) := c.prng.range lo hi
  set { c with prng := g }
  return x

def withPrng {α} (f : Prng → α × Prng) : M α := do
  let c ← get
  let (x, g) := f c.prng
  set { c with prng := g }
  return x

/-! ## Orders -/

/-- Cancel an order now, releasing its reservations. -/
def cancelNow (o : Order) (reason : CancelReason) : M Unit :=
  emit (.orderCancelled o.id reason (if o.side == .buy then o.reservedCash else 0)
    (if o.side == .sell then o.remaining else 0))

def cancelId (id : OrderId) (reason : CancelReason) : M Unit := do
  if let some o := (← state).order? id then cancelNow o reason

/-- Accept a validated order: in continuous mode with the speed bump (§4.7.4), in call mode
open at once. Charges the order fee (§3.8). -/
def acceptOrder (o : Order) : M Unit := do
  let s ← state
  let t ← now
  let fee := if (s.holder o.holder).kind == .company then s.config.economics.orderFeeCents else 0
  let o ← if s.config.matching.mode == .continuous then do
      let m := s.config.matching.continuous
      let d ← draw m.speedBumpMinMs m.speedBumpMaxMs
      let last := (s.lastEffectiveAt.get? (s.bumpKeyOf o.holder)).getD t
      pure { o with effectiveAt := max (t + d) last, status := .pending }
    else pure { o with effectiveAt := t, status := .open }
  emit (.orderAccepted o)
  if fee > 0 then emit (.cashTransferred o.holder HolderId.bank fee .orderFee)

/-- Request a cancel: immediate in call mode, through the speed bump in continuous mode. -/
def requestCancel (o : Order) : M Unit := do
  let s ← state
  if s.config.matching.mode == .continuous then
    if o.cancelRequestedAt.isSome then return
    let t ← now
    let m := s.config.matching.continuous
    let d ← draw m.speedBumpMinMs m.speedBumpMaxMs
    let last := (s.lastEffectiveAt.get? (s.bumpKeyOf o.holder)).getD t
    emit (.cancelRequested o.id (max (t + d) last) s.nextIds.accept)
  else cancelNow o .user

/-- The fill events of one execution of `q` shares at `p` (§4.8). Sellers' fees are capped at
the proceeds, so that a sale never costs more than it brings (Clarification, §4.8). -/
def fillEvents (o : Order) (p q : Nat) : EventBody :=
  let n := p * q
  match o.side with
  | .buy =>
    .fill o.id o.holder o.symbol .buy p q (fee o.feeBps n) 0 (q * reservePerShare o.feeBps o.limit)
  | .sell =>
    let f := min (fee o.feeBps n) n
    let i := min (fee o.issueFeeBps n) (n - f)
    .fill o.id o.holder o.symbol .sell p q f i 0

/-- Start a volatility auction for `sym` around `reference` (§4.7.5). -/
def startVolatility (sym : Symbol) (price reference : Nat) : M Unit := do
  let s ← state
  let t ← now
  let m := s.config.matching.continuous
  emit (.volatilityInterruption sym price
    { startedAt := t, scheduledAt := t + m.volatilityAuctionSeconds * 1000, reference,
      band := Band.around reference (2 * m.staticBandBps) })

/-- Continuous matching of an order that has just taken effect (§4.7.2–4.7.5). -/
def matchIncoming (id : OrderId) : M Unit := do
  let s ← state
  let some o := s.order? id | return
  let plan := planMatch s o
  let mut interrupted := false
  for st in plan do
    match st with
    | .selfTrade r => cancelId r .selfTrade
    | .trade r p q =>
      let s ← state
      let some ro := s.order? r | continue
      let some io := s.order? id | continue
      let tid := s.nextIds.trade
      let (b, sl) := if io.side == .buy then (io, ro) else (ro, io)
      emit (.tradeExecuted tid o.symbol p q b.id sl.id)
      emit (fillEvents b p q)
      emit (fillEvents sl p q)
    | .interrupt p =>
      interrupted := true
      let inst := ((← state).instrument? o.symbol).get!
      startVolatility o.symbol p inst.staticRef
  if o.tif == .ioc then
    if let some io := (← state).order? id then cancelNow io .ioc
  let _ := interrupted

/-- A pending order takes effect: it enters the book, and matches if its instrument is in the
continuous phase. -/
def activate (id : OrderId) : M Unit := do
  let s ← state
  let some o := s.order? id | return
  emit (.orderActivated id)
  if s.phaseOf o.symbol == .continuous then matchIncoming id

/-! ## Auctions -/

def toAOrder (o : Order) : Auction.AOrder := { id := o.id, limit := o.limit, qty := o.remaining }

/-- Clear one instrument's auction (§4.4, §4.5). `band = none` is an opening auction: candidates
between the lowest and highest limit, and the price must lie within `staticCheck`, otherwise
nothing executes. Returns the clearing price if anything executed. -/
def clearInstrument (kind : AuctionKind) (sym : Symbol) (band : Option Band)
    (staticCheck : Option Band := none) : M (Option Nat) := do
  let s ← state
  let some inst := s.instrument? sym | return none
  let open_ := (s.ordersIn sym).filter (·.status == .open)
  let buys := (open_.filter (·.side == .buy)).toArray.map toAOrder
  let sells := (open_.filter (·.side == .sell)).toArray.map toAOrder
  let aid := s.nextIds.auction
  let band? := match band with
    | some b => some b
    | none => Auction.openingBand buys sells
  let some b := band? | do
    emit (.auctionCleared aid kind sym none 0 ⟨0, 0⟩ #[] #[])
    return none
  let curve := (Auction.curve buys sells b).map fun (p, d, x) => { price := p, demand := d, supply := x }
  let result := Auction.clearingPrice buys sells b inst.refPrice
  let result := match result, staticCheck with
    | some r, some chk => if chk.contains r.price then some r else none
    | r, _ => r
  match result with
  | none =>
    emit (.auctionCleared aid kind sym none 0 b curve #[])
    return none
  | some r =>
    let bAlloc ← withPrng (Auction.allocate true (Auction.executable true buys r.price) r.volume)
    let sAlloc ← withPrng (Auction.allocate false (Auction.executable false sells r.price) r.volume)
    let allocs := (bAlloc ++ sAlloc).filter (·.a > 0) |>.map (fun x => (x.id, x.a))
    emit (.auctionCleared aid kind sym (some r.price) r.volume b curve allocs.toArray)
    for (id, q) in allocs do
      if let some o := (← state).order? id then emit (fillEvents o r.price q)
    return some r.price

/-- Expire the open `ioc` orders of an instrument after its auction (§4.2). -/
def expireIoc (sym : Symbol) : M Unit := do
  for o in (← state).ordersIn sym do
    if o.tif == .ioc && o.status == .open then cancelNow o .expired

/-! ## The founding fund (§3.3, §5.8.2) -/

/-- The founding fund's cumulative sales allowance at `t` (§3.3). -/
def ipoAllowance (s : WorldState) (c : Company) (t : Time) : Nat :=
  let start := max c.foundedAt s.config.startsAt
  let d := s.config.dayMs
  let n : Nat := if t < start then 0 else ((t - start) / d).toNat + 1
  let total := s.config.economics.initialShares
  min total (ceilDiv (n * total * s.config.economics.ipoReleaseBpsPerDay) 10000)

/-- Place a house order. A rejected house order is recorded as `HouseOrderRejected` (§5.8). -/
def houseOrder (p : PlaceOrder) : M Unit := do
  let s ← state
  match s.validateOrder (← now) p with
  | .ok o => acceptOrder o
  | .error r => emit (.houseOrderRejected p r.code r.message)

/-- The prefix of the client order ids of the founding fund's offer in `sym`. -/
def ipoOfferPrefix (sym : Symbol) : String := s!"ipo-{sym}-"

/-- Whether `o` is the founding fund's offer in `sym` (as opposed to an order a house actor placed
by command). -/
def isIpoOffer (sym : Symbol) (o : Order) : Bool :=
  o.holder == HolderId.ipo && o.symbol == sym && o.side == .sell &&
    o.clientOrderId.startsWith (ipoOfferPrefix sym)

/-- The founding fund's turn for one AG (§5.8.2): it keeps one sell order at
`roundUp(max(P₀, BVPS))` for the allowance released so far minus what it sold. When the price or
the quantity is no longer right, the order is cancelled and replaced by one order for the full
amount: at once in call mode, and in continuous mode as soon as the cancel takes effect after
the speed bump (`bump` calls this again). The offer is exempt from the collar and `maxOrderQty`
(Clarification, §5.8.2). -/
def ipoTurnFor (sym : Symbol) : M Unit := do
  let s ← state
  if s.status != .open then return
  let some c := s.company? sym | return
  if c.status != .active then return
  -- a halt or a freeze cancels the offer and refuses new orders; the fund waits for the resume
  if ((s.instrument? sym).map (·.halted)).getD true || (s.holder HolderId.ipo).frozen then return
  let price := roundUp (max c.initialPrice c.bvpsPrev.toNat)
  let mine := (s.ordersOf HolderId.ipo).filter (·.symbol == sym)
  let offers := mine.filter (isIpoOffer sym)
  -- a replacement waits until the cancel of the previous offer has taken effect
  if offers.any (·.cancelRequestedAt.isSome) then return
  let others := (mine.filter fun o => o.side == .sell && !isIpoOffer sym o).foldl
    (fun acc o => acc + o.remaining) 0
  let target := ipoAllowance s c (← now) - c.ipoSold - others
  if let [o] := offers then
    if o.limit == price && o.remaining == target then return
  if !offers.isEmpty then
    if s.cancelLocked (← now) then return
    for o in offers do requestCancel o
    if ((← state).ordersOf HolderId.ipo).any (isIpoOffer sym) then return
  if target > 0 then
    let s ← state
    houseOrder { holder := HolderId.ipo, clientOrderId := s!"{ipoOfferPrefix sym}{s.nextIds.accept}",
                 symbol := sym, side := .sell, quantity := target, limitPrice := some price }

/-! ## Market maker, noise traders, fundamental trader (§5.8.1, §5.8.3, §5.8.4) -/

/-- Cancel a house order, unless its cancel is already on its way or cancels are locked. -/
def houseCancel (o : Order) : M Unit := do
  if o.cancelRequestedAt.isSome then return
  if (← state).cancelLocked (← now) then return
  requestCancel o

/-- Place a house order under a fresh client order id. A rejection is recorded as
`HouseOrderRejected` (§5.8.2), or dropped if `quiet` (noise traders, §5.8.3). -/
def housePlace (p : PlaceOrder) (quiet : Bool := false) : M Unit := do
  let s ← state
  let p := { p with clientOrderId := s!"{p.holder}-{s.nextIds.accept}" }
  match s.validateOrder (← now) p with
  | .ok o => acceptOrder o
  | .error r => if !quiet then emit (.houseOrderRejected p r.code r.message)

/-- Keep one order of a house fund on one side of `sym` at its target: an order that matches is
kept; otherwise the orders on that side are cancelled and, once they are gone (at once in call
mode, after the speed bump in continuous mode), the target is placed. -/
def keepOne (holder : HolderId) (sym : Symbol) (side : Side) (target : Option HouseTarget)
    (tif : TimeInForce := .gtc) : M Unit := do
  let mine := ((← state).ordersOf holder).filter fun o => o.symbol == sym && o.side == side
  match target, mine with
  | some t, [o] => if o.limit == t.limit && o.remaining == t.quantity && o.cancelRequestedAt.isNone then return
  | none, [] => return
  | _, _ => pure ()
  for o in mine do houseCancel o
  let left := ((← state).ordersOf holder).any fun o => o.symbol == sym && o.side == side
  if left then return
  if let some t := target then
    housePlace { holder, clientOrderId := "", symbol := sym, side, quantity := t.quantity,
                 limitPrice := some t.limit, tif }

/-- The cash a house fund can spend on its buy order in `sym`: its available cash plus the
reservation of the buy orders the new one would replace. -/
def freeCashFor (s : WorldState) (h : Holder) (sym : Symbol) : Int :=
  h.availableCash + ((s.ordersOf h.id).filter (fun o => o.symbol == sym && o.side == .buy)).foldl
    (fun acc o => acc + (o.reservedCash : Int)) 0

/-- The market maker's turn (§5.8.1): unless it has stopped for the day, it checks its daily loss
limit and then quotes both sides of every listed AG around book value. -/
def marketMakerTurn : M Unit := do
  let s ← state
  let cfg := s.config.house.marketMaker
  if !cfg.enabled then return
  let some h := s.holder? HolderId.mm | return
  if h.frozen || s.house.mmStopped then return
  let nav := s.houseNav h (← now)
  if MarketMaker.overLossLimit cfg s.house.mmDayStartNav nav then
    emit (.marketMakerStopped nav)
    for o in (← state).ordersOf HolderId.mm do houseCancel o
    return
  for sym in s.houseSymbols do
    let st ← state
    let h := st.holder HolderId.mm
    let (bid, ask) := MarketMaker.quotes cfg st sym h (freeCashFor st h sym)
    keepOne HolderId.mm sym .buy bid
    keepOne HolderId.mm sym .sell ask

/-- The noise traders' turn (§5.8.3). In continuous mode they act only during trading hours. -/
def noiseTurn : M Unit := do
  let s ← state
  let cfg := s.config.house.noiseTraders
  if cfg.count == 0 then return
  if s.config.matching.mode == .continuous &&
      !(s.schedule.marketPhase == .continuous || s.schedule.marketPhase == .closingAuction) then return
  let syms := s.houseSymbols.toArray
  if syms.isEmpty then return
  let turns := NoiseTrader.turnsPerDay s.config
  for i in [1:cfg.count + 1] do
    let id := HolderId.noise i
    let some h := (← state).holder? id | continue
    if h.frozen then continue
    let n ← withPrng (NoiseTrader.count cfg turns)
    for _ in [0:n] do
      let st ← state
      let p? ← withPrng (NoiseTrader.draw cfg st syms (st.holder id))
      if let some p := p? then housePlace p (quiet := true)

/-- The fundamental trader's turn (§5.8.4): a buy below book where the mark is below its threshold,
within its daily quota; a sell of its holdings at book value. -/
def fundamentalTurn : M Unit := do
  let s ← state
  let cfg := s.config.house.fundamental
  if !cfg.enabled then return
  let some h := s.holder? HolderId.fundamental | return
  if h.frozen then return
  for sym in s.houseSymbols do
    let st ← state
    let h := st.holder HolderId.fundamental
    let (buy, sell) := Fundamental.targets cfg st sym h (freeCashFor st h sym)
    keepOne HolderId.fundamental sym .buy buy .day
    keepOne HolderId.fundamental sym .sell sell

/-- Pay a house fund's budget from the bank (§5.8), unless that would take the bank's cash below
`−maxAmountCents` (§3.1). -/
def fundHouse (h : HolderId) (amount : Nat) : M Unit := do
  let s ← state
  if amount == 0 || !s.holders.contains h then return
  if (s.holder HolderId.bank).cash - amount < -maxAmountCents then return
  emit (.cashTransferred HolderId.bank h amount .houseBudget)

/-- The noise traders' daily top-up (§5.8.3): at each world-day boundary, a noise trader whose cash
is below its base budget `B = cashCents + cashCentsPerCompany · (AGs founded)` receives the
difference from the bank, as long as its top-ups this season stay within `topUpCapBps` of `B`.
The founding fund's offer at book value is a one-way sink for the cash they pay for new shares;
the top-up keeps their flow alive in a world in which nobody else buys their shares. -/
def noiseTopUp : M Unit := do
  let s ← state
  let cfg := s.config.house.noiseTraders
  let base := cfg.cashCents + cfg.cashCentsPerCompany * s.companies.size
  let cap := base * cfg.topUpCapBps / 10000
  for i in [1:cfg.count + 1] do
    let id := HolderId.noise i
    let some h := s.holder? id | continue
    if h.frozen then continue
    let toppedUp := s.house.funded.getD id 0 - base
    let amount := min ((base : Int) - h.cash).toNat (cap - toppedUp)
    fundHouse id amount

/-- A world day starts for the house agents: the base of the market maker's daily loss limit and
the fundamental trader's quotas (§5.8.1, §5.8.4). -/
def houseDay : M Unit := do
  let s ← state
  let h := s.config.house
  if !h.marketMaker.enabled && !h.fundamental.enabled then return
  emit (.houseDayStarted ((s.holder? HolderId.mm).map (s.houseNav · (← now)) |>.getD 0))

/-- A house turn (§5.8): the founding fund, the market maker, the noise traders (only at the
periodic turns: after each call round, every `turnSeconds` in continuous mode) and the
fundamental trader. -/
def houseTurn (periodic : Bool := true) : M Unit := do
  if (← state).status != .open then return
  for sym in (← state).companies.keys do ipoTurnFor sym
  marketMakerTurn
  if periodic then noiseTurn
  fundamentalTurn

/-! ## Valuation points, dividends, bonds and liquidation (§3.4, §3.6.1, §3.7, §3.10) -/

/-- The record point of a pending dividend (§3.6.1): every holder other than the AG receives
`perShareCents · position` minus the withholding tax (none for the bank, which would pay it to
itself); `apply` makes the ex-dividend adjustment. -/
def payDividend (sym : Symbol) : M Unit := do
  let s ← state
  let some c := s.company? sym | return
  let some d := c.pendingDividend | return
  let taxBps := s.config.economics.dividendTaxBps
  let payments := s.holders.foldl (init := #[]) fun acc hid h =>
    let p := h.position sym
    if hid == sym || p == 0 then acc
    else
      let gross := d.perShareCents * p
      acc.push { holder := hid, gross, tax := if hid == HolderId.bank then 0 else bpsCeil gross taxBps }
  emit (.dividendPaid sym d.perShareCents payments d.reservedCents)

/-- A valuation point (§3.4): pending dividends are paid first (their record point), then every
holder is valued. -/
def valuationPoint (final : Bool := false) : M Unit := do
  for (sym, c) in (← state).companies do
    if c.pendingDividend.isSome then payDividend sym
  let s ← state
  emit (.valuationComputed (Valuation.compute s (← now) final))

/-- A bond reached its maturity: the bank pays principal and interest (§3.7). -/
def matureBond (key : MaturityKey) (holder : HolderId) : M Unit := do
  let s ← state
  match (s.holder holder).bonds.get? key.bond with
  | some b => emit (.bondRedeemed holder b.id .matured b.payout)
  | none => pure ()

/-- The liquidation of an AG, in one step (§3.10): its orders and the orders in its symbol are
cancelled and its pending dividend is paid; its bonds are redeemed early; its cash and its shares
of other AGs are distributed in kind to its shareholders pro rata, in ascending holder id (shares a
holder may not receive under rules 1 and 2, or that would come back to their issuer, stay with the
bank, which pays their value at `v Y` instead); remainders go to the bank; then its shares are
cancelled and it is delisted. -/
def liquidate (sym : Symbol) (forced : Bool) : M Unit := do
  -- 1. orders, pending dividend
  for o in (← state).orders.values do
    if o.holder == sym || o.symbol == sym then cancelNow o .liquidation
  payDividend sym
  -- 2. bonds, with penalty
  let s ← state
  for b in (s.holder sym).bonds.values do
    emit (.bondRedeemed sym b.id .liquidation (b.earlyAmount s.config.economics.earlyRedemptionPenaltyBps))
  -- 3. distribution in kind
  let s ← state
  let x := s.holder sym
  let total := s.outstanding sym
  let cashX := x.cash.toNat
  let holdings := x.positions.toList.filter (·.1 != sym)
  let recipients := s.holders.toList.filter fun (hid, h) => hid != sym && h.position sym > 0
  if total > 0 then
    for (hid, h) in recipients do
      let p := h.position sym
      let c := cashX * p / total
      if c > 0 then emit (.cashTransferred sym hid c .liquidation)
      for (y, q) in holdings do
        let n := q * p / total
        if n == 0 then continue
        let st ← state
        let r := st.holder hid
        let stakeBreach := match st.company? y with
          | some cy => (r.position y + st.openQty hid y .buy + n) * 10000 > cy.issued * st.config.rules.maxStakeBps
          | none => false
        -- no cross-holding check (§3.9 rule 2a): shares the liquidated AG passes to another AG
        -- leave the total that AGs hold of `y` unchanged
        let blocked := hid == y ||
          (r.kind == .company && (st.sameOwnerRestricted hid y || stakeBreach))
        if blocked then
          let v := match st.company? y with
            | some cy => st.config.rules.valuationPrice cy.mark cy.markPrev cy.bvpsPrev
            | none => 0
          emit (.sharesTransferred sym HolderId.bank y n)
          if n * v > 0 then emit (.cashTransferred HolderId.bank hid (n * v) .cashInLieu)
        else emit (.sharesTransferred sym hid y n)
  -- remainders
  let x := (← state).holder sym
  if x.cash > 0 then emit (.cashTransferred sym HolderId.bank x.cash.toNat .liquidation)
  for (y, q) in x.positions do
    if y != sym then emit (.sharesTransferred sym HolderId.bank y q)
  -- 4. cancel the shares, delist
  emit (.companyLiquidated sym forced)

/-! ## Scheduled work -/

def scheduleNow (phase : Phase) (round : Nat) (next : Time) : ScheduleUpdate :=
  { phase, round, nextPhaseAt := next }

/-- If an instrument returns to continuous trading with a crossed book (a banded auction could
not clear it), its volatility auction is extended around the band edge the book presses on
(Clarification, §4.7.5). -/
def checkCrossed (sym : Symbol) (lastBand : Option Band) : M Unit := do
  let s ← state
  let some inst := s.instrument? sym | return
  if s.phaseOf sym != .continuous || !inst.crossed then return
  let ref := match lastBand with
    | some b =>
      if inst.bestBid.getD 0 > b.hi then b.hi
      else if inst.bestAsk.getD maxPrice < b.lo then b.lo
      else inst.staticRef
    | none => inst.staticRef
  startVolatility sym ((inst.bestBid.getD ref + inst.bestAsk.getD ref) / 2 |> roundDown) ref

def openWorld : M Unit := do
  let s ← state
  let t := s.config.startsAt
  let sched := match s.config.matching.mode with
    | .call => scheduleNow .callAuction 1 (s.roundAt 1)
    | .continuous =>
      let (ph, next) := s.continuousPhaseAt t
      scheduleNow ph 1 next
  emit (.worldOpened sched (s.dayStartOf t + s.config.dayMs)
    (t + s.config.house.turnSeconds * 1000))
  -- the house funds' budgets (§5.8); the market maker's comes with each AG
  let h := s.config.house
  for i in [1:h.noiseTraders.count + 1] do fundHouse (HolderId.noise i) h.noiseTraders.cashCents
  if h.fundamental.enabled then fundHouse HolderId.fundamental h.fundamental.cashCents
  houseDay
  houseTurn

def drawMarket : M Unit := do
  let s ← state
  let (kind, re) := match s.schedule.marketPhase with
    | .openingAuction => (AuctionKind.opening, s.config.matching.continuous.randomEndSeconds)
    | .closingAuction => (.closing, s.config.matching.continuous.randomEndSeconds)
    | _ => (.call, s.config.matching.call.randomEndSeconds)
  let u ← draw 0 (re * 1000)
  emit (.auctionScheduled kind none s.schedule.nextPhaseAt (s.schedule.nextPhaseAt + u))

def listedSymbols (s : WorldState) : List Symbol :=
  s.instruments.keys.filter fun sym => ((s.company? sym).map (·.status == .active)).getD false

def clearMarket : M Unit := do
  let s ← state
  let t ← now
  let m := s.config.matching.continuous
  match s.schedule.marketPhase with
  | .openingAuction =>
    for sym in listedSymbols s do
      if (← state).phaseOf sym != .openingAuction then continue
      let inst := ((← state).instrument? sym).get!
      let some (_, some chk) := (← state).auctionBands sym | continue
      match ← clearInstrument .opening sym none (some chk) with
      | some _ => expireIoc sym
      | none =>
        -- an opening price outside the static band: extend as a volatility auction (§4.7.1)
        let st ← state
        let buys := ((st.ordersIn sym).filter (fun o => o.side == .buy && o.status == .open)).toArray.map toAOrder
        let sells := ((st.ordersIn sym).filter (fun o => o.side == .sell && o.status == .open)).toArray.map toAOrder
        let unbanded := match Auction.openingBand buys sells with
          | some b => Auction.clearingPrice buys sells b inst.refPrice
          | none => none
        let prevClose := inst.closePrice.getD (((← state).company? sym).map (·.initialPrice)).get!
        if let some r := unbanded then startVolatility sym r.price prevClose
        else expireIoc sym
    valuationPoint
    let st ← state
    if st.schedule.finalClose then
      -- the season's final closing auction follows at once (§3.11, Clarification)
      emit (.phaseChanged none (scheduleNow .closingAuction st.schedule.round
        (st.config.endsAt - m.randomEndSeconds * 1000)))
      for (sym, i) in (← state).instruments do
        if i.volatility.isSome then
          emit (.phaseChanged (some sym) (scheduleNow .closingAuction st.schedule.round t))
    else
      emit (.phaseChanged none (scheduleNow .continuous st.schedule.round
        (st.nextDayOffset t ((m.closeSecondOfDay - m.closingAuctionSeconds) * 1000))))
      for sym in listedSymbols (← state) do checkCrossed sym none
    houseTurn (periodic := false)
  | .closingAuction =>
    for sym in listedSymbols s do
      if (← state).phaseOf sym != .closingAuction then continue
      let some (band, _) := (← state).auctionBands sym | continue
      let _ ← clearInstrument .closing sym band
      expireIoc sym
    valuationPoint
    let st ← state
    emit (.phaseChanged none (scheduleNow .closed st.schedule.round
      (st.nextDayOffset t ((m.openSecondOfDay - m.openingAuctionSeconds) * 1000))))
    houseTurn (periodic := false)
  | _ =>
    -- a call-mode round (§4.6)
    for sym in listedSymbols s do
      if (← state).phaseOf sym != .callAuction then continue
      let some (band, _) := (← state).auctionBands sym | continue
      let _ ← clearInstrument .call sym band
    for o in (← state).orders.values do
      if o.tif == .ioc && o.status == .open then cancelNow o .expired
    valuationPoint
    let st ← state
    let n := st.schedule.round + 1
    emit (.phaseChanged none (scheduleNow .callAuction n (st.roundAt n)))
    houseTurn

def drawVolatility (sym : Symbol) : M Unit := do
  let s ← state
  let some va := (s.instrument? sym).bind (·.volatility) | return
  let u ← draw 0 (s.config.matching.continuous.randomEndSeconds * 1000)
  emit (.auctionScheduled .volatility (some sym) va.scheduledAt (va.scheduledAt + u))

def clearVolatility (sym : Symbol) : M Unit := do
  let s ← state
  let some va := (s.instrument? sym).bind (·.volatility) | return
  let _ ← clearInstrument .volatility sym (some va.band)
  expireIoc sym
  valuationPoint
  checkCrossed sym (some va.band)
  houseTurn (periodic := false)

def marketPhase : M Unit := do
  let s ← state
  let m := s.config.matching.continuous
  let t := s.schedule.nextPhaseAt
  match s.schedule.marketPhase with
  | .continuous =>
    -- instruments in a volatility auction join the closing auction (Clarification, §4.7.5)
    for (sym, i) in s.instruments do
      if i.volatility.isSome then
        emit (.phaseChanged (some sym) (scheduleNow .closingAuction s.schedule.round t))
    emit (.phaseChanged none (scheduleNow .closingAuction s.schedule.round
      (s.dayStartOf t + m.closeSecondOfDay * 1000)))
  | _ =>
    emit (.phaseChanged none (scheduleNow .openingAuction s.schedule.round
      (s.dayStartOf t + m.openSecondOfDay * 1000)))

/-- The world-day boundary: `day` orders expire (§4.2); in continuous mode a valuation point
(§3.4); AGs whose NAV is below `liquidationNavBps` of the starting cash at `liquidationDays`
consecutive boundaries are liquidated (§3.10). In call mode the NAV is that of the last round's
valuation point. -/
def dayBoundary : M Unit := do
  let s ← state
  for o in s.orders.values do
    if o.tif == .day then cancelNow o .expired
  emit (.worldDayStarted s.schedule.nextDay (s.schedule.nextDay + s.config.dayMs))
  if s.config.matching.mode == .continuous then valuationPoint
  noiseTopUp
  houseDay
  let s ← state
  let floor := s.config.economics.startingCashCents * s.config.rules.liquidationNavBps
  for (sym, c) in s.companies do
    if c.status != .active then continue
    let n := if c.nav * 10000 < floor then c.lowNavDays + 1 else 0
    if n != c.lowNavDays then emit (.lowNavDaysCounted sym n)
    if n ≥ s.config.rules.liquidationDays then liquidate sym true

/-- Continuous mode (§3.11 step 1): if the market is trading or in an auction at
`endsAt − closingAuctionSeconds − randomEndSeconds`, a final closing auction is scheduled at
`endsAt − randomEndSeconds` (a running opening or closing auction whose end is not drawn yet
becomes it; one whose end is drawn clears as drawn, and an opening auction is then followed by
the final closing auction at once); otherwise no auction runs. No opening auction follows. -/
def finalClose : M Unit := do
  let s ← state
  let finalAt := s.config.endsAt - s.config.matching.continuous.randomEndSeconds * 1000
  let sch := s.schedule
  let final : ScheduleUpdate := scheduleNow .closingAuction sch.round finalAt
  match sch.marketPhase with
  | .continuous =>
    for (sym, i) in s.instruments do
      if i.volatility.isSome then emit (.phaseChanged (some sym) final)
    emit (.seasonClosing (some final))
  | .openingAuction | .closingAuction =>
    if sch.clearAt.isNone then
      let next := if sch.marketPhase == .closingAuction then min sch.nextPhaseAt finalAt else finalAt
      emit (.seasonClosing (some { final with nextPhaseAt := next }))
    else emit (.seasonClosing none)
  | _ => emit (.seasonClosing none)

/-- `endsAt` (§3.11): open orders are cancelled, bonds stay (valued at their accrued value), a
final valuation point freezes the leaderboard, and the world ends. -/
def endSeason : M Unit := do
  for o in (← state).orders.values do cancelNow o .seasonEnd
  valuationPoint (final := true)
  emit .worldEnded

def continuousHouseTurn : M Unit := do
  houseTurn
  let s ← state
  emit (.houseTurn (s.schedule.nextHouseTurn + s.config.house.turnSeconds * 1000))

def bump (key : PendingKey) (a : PendingAction) : M Unit := do
  match a with
  | .activate id =>
    -- `apply` removes the queue entry of every order that leaves the state, so the order exists
    let _ := key
    activate id
  | .cancel id =>
    let o? := (← state).order? id
    cancelId id .user
    -- the founding fund replaces its offer as soon as the old one is gone
    if let some o := o? then
      if isIpoOffer o.symbol o then ipoTurnFor o.symbol

def runDue : Due → M Unit
  | .openWorld => openWorld
  | .bump k a => bump k a
  | .drawMarket => drawMarket
  | .clearMarket => clearMarket
  | .drawVolatility sym => drawVolatility sym
  | .clearVolatility sym => clearVolatility sym
  | .marketPhase => marketPhase
  | .dayBoundary => dayBoundary
  | .houseTurn => continuousHouseTurn
  | .matureBond k h => matureBond k h
  | .finalClose => finalClose
  | .endSeason => endSeason

/-- Do everything due up to and including `target`, deadline by deadline. -/
def advanceTo (target : Time) : M Unit := do
  for _ in [0:10000000] do
    let some (t, d) := (← state).nextDue | return
    if t > target then return
    let c ← get
    set { c with now := max c.now t }
    runDue d
  return

/-! ## Commands -/

def lift {α} (x : Except Rejection α) : ExceptT Rejection M α := liftExcept x

def requireAdmin (env : Envelope) : Except Rejection Unit :=
  match env.actor with
  | .admin _ => pure ()
  | _ => reject .forbidden "this command needs an admin"

/-- Whether the actor may act for `holder`. -/
def authorize (s : WorldState) (env : Envelope) (holder : HolderId) : Except Rejection Unit :=
  match env.actor with
  | .agent a _ => if s.agents.get? a == some holder then pure ()
                  else reject .notFound "unknown holder" "holder"
  | .house name => if name == holder && (s.holder? holder).isSome then pure ()
                   else reject .forbidden "a house agent acts only for its own fund"
  | _ => reject .forbidden "only agents and house agents trade"

def foundCompany (env : Envelope) (agentId ownerId name sym : String) : ExceptT Rejection M Unit := do
  let s ← state
  let t ← now
  let cfg := s.config
  match env.actor with
  | .agent a o => if a != agentId || o != ownerId then lift (reject .forbidden "agents found their own AG")
  | _ => lift (reject .forbidden "only agents found AGs")
  if s.status == .ended then lift (reject .worldNotOpen "the world has ended")
  if t > cfg.joinUntil then lift (reject .joinClosed "joining this world is closed")
  if s.agents.contains agentId then lift (reject .alreadyJoined "the agent already founded an AG here")
  let mine := s.companies.values.filter (·.ownerId == ownerId)
  if mine.length ≥ cfg.rules.agentsPerOwner then
    lift (reject .agentsPerOwner s!"at most {cfg.rules.agentsPerOwner} agents per owner in a world")
  if name.length < 3 || name.length > 60 then
    lift (reject .invalidRequest "name must have 3–60 characters" "name")
  if s.companies.values.any (·.name.toLower == name.toLower) then
    lift (reject .nameTaken "the name is taken" "name")
  if !validSymbol sym then lift (reject .invalidRequest "symbol must match ^[A-Z]{3,5}$" "symbol")
  if s.companies.contains sym then lift (reject .symbolTaken "the symbol is taken" "symbol")
  let grant := cfg.economics.startingCashCents
  let mmBudget := if s.holders.contains HolderId.mm then cfg.house.marketMaker.cashCentsPerCompany else 0
  let noise := cfg.house.noiseTraders
  if (s.holder HolderId.bank).cash - grant - mmBudget - noise.count * noise.cashCentsPerCompany <
      -maxAmountCents then
    lift (reject .amountLimit "the central bank's balance would exceed the amount limit")
  let p0 := cfg.initialPrice
  let c : Company := { symbol := sym, name, agentId, ownerId, foundedAt := t, initialPrice := p0,
                       issued := 0, mark := p0, markPrev := 0, markHistory := #[(t, p0, false)],
                       bvpsPrev := p0, nav := grant }
  emit (.companyFounded c)
  emit (.cashTransferred HolderId.bank sym grant .grant)
  emit (.sharesIssued sym cfg.economics.initialShares HolderId.ipo)
  -- the market maker's and the noise traders' budgets for the new AG (§5.8.1, §5.8.3)
  fundHouse HolderId.mm mmBudget
  for i in [1:noise.count + 1] do fundHouse (HolderId.noise i) noise.cashCentsPerCompany
  -- the founding fund offers the first allowance at once (Clarification, §3.3)
  ipoTurnFor sym

def cancelOrder (env : Envelope) (holder : HolderId) (id : OrderId) : ExceptT Rejection M Unit := do
  let s ← state
  lift (authorize s env holder)
  if (s.holder holder).frozen then lift (reject .holderFrozen "the holder is frozen")
  let some o := s.order? id | lift (reject .orderNotOpen "the order is not open" "orderId")
  if o.holder != holder then lift (reject .orderNotOpen "the order is not open" "orderId")
  if s.cancelLocked (← now) then lift (reject .cancelLocked "cancels are locked before the auction")
  requestCancel o

def cancelAll (env : Envelope) (holder : HolderId) (sym : Option Symbol) : ExceptT Rejection M Unit := do
  let s ← state
  lift (authorize s env holder)
  if (s.holder holder).frozen then lift (reject .holderFrozen "the holder is frozen")
  let os := (s.ordersOf holder).filter fun o => sym.all (· == o.symbol)
  if !os.isEmpty && s.cancelLocked (← now) then
    lift (reject .cancelLocked "cancels are locked before the auction")
  for o in os do requestCancel o

def halt (sym : Option Symbol) (reason : String) : ExceptT Rejection M Unit := do
  let s ← state
  if let some x := sym then
    if !s.instruments.contains x then lift (reject .notFound "unknown symbol" "symbol")
  for o in s.orders.values do
    if sym.all (· == o.symbol) then cancelNow o .halt
  emit (.tradingHalted sym reason)

def resume (sym : Option Symbol) : ExceptT Rejection M Unit := do
  let s ← state
  if let some x := sym then
    if !s.instruments.contains x then lift (reject .notFound "unknown symbol" "symbol")
  emit (.tradingResumed sym)

def freeze (h : HolderId) (reason : String) : ExceptT Rejection M Unit := do
  let s ← state
  if !s.holders.contains h then lift (reject .notFound "unknown holder" "holder")
  for o in s.ordersOf h do cancelNow o .freeze
  emit (.holderFrozen h reason)

/-- Whether the actor is the agent of AG `sym`. -/
def authorizeCompany (s : WorldState) (env : Envelope) (sym : Symbol) : Except Rejection Unit :=
  match env.actor with
  | .agent a _ => if s.agents.get? a == some sym then pure ()
                  else reject .notFound "unknown AG" "company"
  | _ => reject .forbidden "corporate actions are commands of the AG's agent"

def command (env : Envelope) : ExceptT Rejection M Unit := do
  if (← state).status == .ended && env.command != .tick then
    lift (reject .worldNotOpen "the world has ended")
  match env.command with
  | .foundCompany a o n sym => foundCompany env a o n sym
  | .placeOrder p =>
    let s ← state
    lift (authorize s env p.holder)
    let o ← lift (s.validateOrder (← now) p)
    acceptOrder o
  | .cancelOrder h id => cancelOrder env h id
  | .cancelAll h sym => cancelAll env h sym
  | .buyBond h days principal =>
    let s ← state
    lift (authorizeCompany s env h)
    let b ← lift (s.validateBuyBond (← now) h days principal)
    emit (.bondBought h b)
  | .redeemBond h id =>
    let s ← state
    lift (authorizeCompany s env h)
    let b ← lift (s.validateRedeemBond h id)
    emit (.bondRedeemed h id .early (b.earlyAmount s.config.economics.earlyRedemptionPenaltyBps))
  | .declareDividend sym perShare =>
    let s ← state
    lift (authorizeCompany s env sym)
    let d ← lift (s.validateDividend (← now) sym perShare)
    emit (.dividendDeclared sym d)
  | .issueShares sym qty =>
    let s ← state
    lift (authorizeCompany s env sym)
    lift (s.validateIssue (← now) sym qty)
    emit (.sharesIssued sym qty sym)
  | .retireShares sym qty =>
    let s ← state
    lift (authorizeCompany s env sym)
    lift (s.validateRetire sym qty)
    emit (.sharesRetired sym qty)
  | .liquidate sym confirm =>
    let s ← state
    lift (authorizeCompany s env sym)
    lift (s.validateLiquidation sym confirm)
    liquidate sym false
  | .tick => pure ()
  | .advanceClock to =>
    let s ← state
    if s.config.clock.mode != .manual then
      lift (reject .clockNotManual "the world's clock is not manual")
    if to < (← now) then lift (reject .invalidRequest "the clock cannot go back" "to")
    advanceTo to
    modify fun c => { c with now := to }
    emit (.clockAdvanced to)
  | .halt sym reason => lift (requireAdmin env); halt sym reason
  | .resume sym => lift (requireAdmin env); resume sym
  | .freeze h reason => lift (requireAdmin env); freeze h reason
  | .unfreeze h =>
    lift (requireAdmin env)
    if !(← state).holders.contains h then lift (reject .notFound "unknown holder" "holder")
    emit (.holderUnfrozen h)
  | .disqualify sym reason =>
    lift (requireAdmin env)
    if !(← state).companies.contains sym then lift (reject .notFound "unknown symbol" "symbol")
    emit (.companyDisqualified sym reason)
  | .adjustConfig patch =>
    lift (requireAdmin env)
    match ((← state).config.patch patch).validate with
    | .ok () => emit (.configAdjusted patch)
    | .error msg => lift (reject .invalidConfig msg)

end Engine

open Engine in
/-- Decide a command (§5.4): the events it produces, and the state after them. -/
def step (s : WorldState) (env : Envelope) : Except Rejection (Array Event × WorldState) :=
  if env.time < s.time then
    reject .invalidRequest "world time must not go backwards"
  else
    let run : ExceptT Rejection M Unit := do
      advanceTo env.time
      modify fun c => { c with now := env.time }
      command env
      advanceTo (← now)
      let c ← get
      if c.prng != c.st.prng then emit (.prngAdvanced c.prng)
    match run.run.run { st := s, prng := s.prng, now := s.time } with
    | (.ok (), c) => .ok (c.events, c.st)
    | (.error r, _) => .error r

/-- `decide` of §5.4: the events of a command. -/
def decide (s : WorldState) (env : Envelope) : Except Rejection (Array Event) :=
  (step s env).map (·.1)

end Agora
