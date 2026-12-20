import Agora.Core.Step

/-!
# Invariants (docs/design.md §5.7)

`check` tests the invariants of one state that concern cash, shares and orders (I1–I6, I8, I9
for orders). `checkStep` tests what can only be seen across a step: fills balance and auction
allocations follow §4.5, recomputed from the orders (I7), executions lie within the band in
force and go to executable orders (I9), monotonic time and sequence (I10) and replay (I11).
The tests run both after every step. I8's rules for corporate actions (retirements,
liquidation distributions) are added with those actions.
-/

namespace Agora

open Std

namespace Invariants

def fail {α} (msg : String) : Except String α := .error msg

def ensure (cond : Bool) (msg : String) : Except String Unit :=
  if cond then pure () else fail msg

/-- I1: the sum of all cash, the bank's included, is zero. -/
def totalCash (s : WorldState) : Int := s.holders.foldl (fun acc _ h => acc + h.cash) 0

/-- Σ_h position h X. -/
def totalShares (s : WorldState) (sym : Symbol) : Nat :=
  s.holders.foldl (fun acc _ h => acc + h.position sym) 0

def check (s : WorldState) : Except String Unit := do
  -- I1
  ensure (totalCash s == 0) s!"I1: total cash is {totalCash s}, not 0"
  -- I2
  for (sym, c) in s.companies do
    ensure (totalShares s sym == c.issued)
      s!"I2: {sym}: positions sum to {totalShares s sym}, issued is {c.issued}"
  -- I3, I4
  for (hid, h) in s.holders do
    if h.kind != .bank then
      ensure (0 ≤ h.reservedCash && h.reservedCash ≤ h.cash)
        s!"I3: {hid}: reserved cash {h.reservedCash}, cash {h.cash}"
    else ensure (h.reservedCash == 0) "I3: the bank reserves no cash"
    for (sym, r) in h.reservedShares do
      ensure (r ≤ h.position sym) s!"I3: {hid}: reserves {r} shares of {sym}, holds {h.position sym}"
    let mine := s.ordersOf hid
    let resCash := mine.foldl (fun acc o => if o.side == .buy then acc + o.reservedCash else acc) 0
    let pendingDiv := ((s.company? hid).bind (·.pendingDividend)).map (·.reservedCents) |>.getD 0
    ensure (h.reservedCash == (resCash + pendingDiv : Nat))
      s!"I4: {hid}: reserved cash {h.reservedCash}, orders reserve {resCash}"
    let syms := (mine.map (·.symbol)) ++ h.reservedShares.keys
    for sym in syms.eraseDups do
      let q := mine.foldl (fun acc o => if o.side == .sell && o.symbol == sym then acc + o.remaining else acc) 0
      ensure (h.reserved sym == q) s!"I4: {hid}: reserves {h.reserved sym} of {sym}, orders {q}"
    -- positions are positive or absent
    for (sym, p) in h.positions do
      ensure (p > 0) s!"{hid}: zero position entry for {sym}"
  -- I5
  for (id, o) in s.orders do
    ensure (o.id == id) s!"I5: order {id} stored under the wrong id"
    ensure (o.filled < o.quantity) s!"I5: order {id}: filled {o.filled} of {o.quantity}"
    if o.side == .buy then
      ensure (o.reservedCash == o.remaining * reservePerShare o.feeBps o.limit)
        s!"I5: order {id}: reservation {o.reservedCash} does not match its remaining quantity"
    ensure (s.openClientIds.get? ⟨o.holder, o.clientOrderId⟩ == some id)
      s!"I5: order {id}: client id not indexed"
    let some inst := s.instrument? o.symbol | fail s!"I5: order {id}: unknown symbol"
    let inBook := match o.side with
      | .buy => inst.bids.get? (BookKey.ofOrder o) == some id
      | .sell => inst.asks.get? (BookKey.ofOrder o) == some id
    match o.status with
    | .open => ensure inBook s!"I5: open order {id} is not in its book"
    | .pending =>
      ensure (!inBook) s!"I5: pending order {id} is in the book"
      ensure (s.pending.get? ⟨o.effectiveAt, o.seq⟩ == some (.activate id))
        s!"I5: pending order {id} is not queued"
    -- I9 (orders)
    ensure (validPrice o.limit) s!"I9: order {id} has an invalid limit {o.limit}"
  ensure (s.openClientIds.size == s.orders.size) "I5: client id index out of sync"
  for (_, a) in s.pending do
    match a with
    | .activate id =>
      let ok := match s.order? id with
        | some o => o.status == .pending
        | none => false
      ensure ok s!"I5: queued activation of order {id}, which is not pending"
    | .cancel id => ensure (s.orders.contains id) s!"I5: queued cancel of unknown order {id}"
  for (sym, inst) in s.instruments do
    for (_, id) in inst.bids do
      let ok := match s.order? id with
        | some o => o.status == .open && o.side == .buy && o.symbol == sym
        | none => false
      ensure ok s!"I5: book {sym} has bid {id}, which is not an open buy order"
    for (_, id) in inst.asks do
      let ok := match s.order? id with
        | some o => o.status == .open && o.side == .sell && o.symbol == sym
        | none => false
      ensure ok s!"I5: book {sym} has ask {id}, which is not an open sell order"
    -- I6
    if s.phaseOf sym == .continuous then
      ensure (!inst.crossed) s!"I6: the book of {sym} is crossed in the continuous phase"
  -- I8
  let cfg := s.config
  for (hid, h) in s.holders do
    if h.kind != .company then continue
    for (sym, c) in s.companies do
      let pos := h.position sym
      let buys := s.openQty hid sym .buy
      if sym != hid then
        ensure ((pos + buys) * 10000 ≤ c.issued * cfg.rules.maxStakeBps)
          s!"I8: {hid} holds {pos} (+{buys} bid) of {sym}, above the stake limit"
        if s.sameOwnerRestricted hid sym then
          ensure (pos == 0 && (s.ordersOf hid).all (·.symbol != sym))
            s!"I8: {hid} deals in {sym}, an AG of the same owner"
      else
        ensure ((pos + buys) * 10000 ≤ c.issued * cfg.rules.maxTreasuryBps)
          s!"I8: {hid}: treasury {pos} (+{buys} bid) above the treasury limit"
        ensure (s.outstanding sym ≥ buys + WorldState.minFloat)
          s!"I8: {hid}: outstanding {s.outstanding sym} (−{buys} bid) below the minimum float"
  for (sym, _) in s.companies do
    let os := s.ordersIn sym
    for o in os do
      if s.isHouseOrBank o.holder then continue
      let p := s.partyOf o.holder
      ensure (!(os.any fun x => x.side != o.side && s.partyOf x.holder == p))
        s!"I8: two-sided orders of one party in {sym}"

/-- §4.5 recomputed from the rule, independently of `Auction.allocate`: `allocs` gives `v`
shares to one side's orders `exec` (those executable at the clearing price) by priority: complete
levels in full, the marginal level `⌊qᵢ · R / Q⌋` each plus one share to `R − Σ⌊…⌋` of its
orders with the largest remainders `qᵢ · R mod Q` (the order among equal remainders is the
PRNG's, and not checked), later levels nothing. This also bounds every allocation by its order's
remaining quantity. -/
def checkAllocation (isBuy : Bool) (sym : Symbol) (exec : Array Auction.AOrder) (v : Nat)
    (allocs : Array (OrderId × Nat)) : Except String Unit := do
  let side := if isBuy then "buy" else "sell"
  let got (id : OrderId) : Nat := allocs.foldl (fun acc (i, q) => if i == id then acc + q else acc) 0
  let mut r := v
  for lvl in Auction.levels isBuy exec do
    let total := (lvl.map (·.qty)).sum
    if total ≤ r then
      for o in lvl do
        ensure (got o.id == o.qty)
          s!"I7: auction in {sym}: {side} order {o.id} of a complete level gets {got o.id} of {o.qty}"
      r := r - total
    else
      let floors := lvl.map fun o => (o, o.qty * r / total, o.qty * r % total)
      let k := r - (floors.map (·.2.1)).sum
      let mut plus := 0
      let mut minPlus := total
      let mut maxRest := 0
      for (o, f, rem) in floors do
        let a := got o.id
        if a == f + 1 then
          plus := plus + 1
          minPlus := min minPlus rem
        else
          ensure (a == f)
            s!"I7: auction in {sym}: {side} order {o.id} at the marginal level gets {a}, pro rata {f}"
          maxRest := max maxRest rem
      ensure (plus == k)
        s!"I7: auction in {sym}: {plus} {side} orders get a leftover share, {k} leftover shares"
      ensure (plus == 0 || plus == floors.length || minPlus ≥ maxRest)
        s!"I7: auction in {sym}: leftover {side} shares not given to the largest remainders"
      r := 0
  ensure (Auction.greedyTopUp isBuy exec v == 0)
    s!"I7: auction in {sym}: the {side} allocation needed a top-up of {Auction.greedyTopUp isBuy exec v}"

/-- I7, I9 (executions), I10 and I11 across one step from `before` with `events` to `after`. -/
def checkStep (before : WorldState) (events : Array Event) (after : WorldState)
    (encode : WorldState → String) : Except String Unit := do
  -- I10
  let mut seq := before.seq
  let mut time := before.time
  for e in events do
    ensure (e.seq == seq + 1) s!"I10: event seq {e.seq} after {seq}"
    ensure (e.time ≥ time) s!"I10: event time {e.time} before {time}"
    seq := e.seq
    time := e.time
  -- I7 and I9, event by event on the replayed state
  let mut s := before
  let mut feeIncome : Int := 0
  let mut i := 0
  while i < events.size do
    let e := events[i]!
    match e.body with
    | .auctionCleared _ kind sym price vol band _ allocs =>
      -- the band is the one §4.3, §4.7.1 and §4.7.5 prescribe for the instrument's phase
      let open_ := (s.ordersIn sym).filter (·.status == .open)
      let buys := (open_.filter (·.side == .buy)).toArray.map Engine.toAOrder
      let sells := (open_.filter (·.side == .sell)).toArray.map Engine.toAOrder
      let phaseKind := match s.phaseOf sym with
        | .callAuction => some AuctionKind.call
        | .openingAuction => some .opening
        | .closingAuction => some .closing
        | .volatilityAuction => some .volatility
        | _ => none
      ensure (phaseKind == some kind) s!"I9: {repr kind} auction in {sym} outside its phase"
      match s.auctionBands sym with
      | some (some b, _) => ensure (band == b) s!"I9: auction in {sym} with band {repr band}, not {repr b}"
      | some (none, chk) =>
        let b := (Auction.openingBand buys sells).getD ⟨0, 0⟩
        ensure (band == b) s!"I9: opening auction in {sym} with band {repr band}, not {repr b}"
        if let (some p, some c) := (price, chk) then
          ensure (c.contains p) s!"I9: opening price {p} of {sym} outside the static band"
      | none => fail s!"I9: auction in {sym}, which is not in an auction"
      if let some p := price then
        ensure (validPrice p) s!"I9: auction price {p} is not on the grid"
        ensure (band.contains p) s!"I9: auction price {p} of {sym} outside its band"
      let mut bought := 0
      let mut sold := 0
      for (id, q) in allocs do
        match s.order? id with
        | some o =>
          ensure (o.symbol == sym && o.status == .open) s!"I7: allocation to order {id}, not open in {sym}"
          ensure (q ≤ o.remaining) s!"I7: order {id} allocated {q} of its remaining {o.remaining}"
          let ok := match price, o.side with
            | some p, .buy => o.limit ≥ p
            | some p, .sell => o.limit ≤ p
            | none, _ => false
          ensure ok s!"I9: allocation to order {id}, which is not executable at the clearing price"
          if o.side == .buy then bought := bought + q else sold := sold + q
        | none => fail s!"I7: allocation to unknown order {id}"
      ensure (bought == vol && sold == vol)
        s!"I7: auction in {sym}: volume {vol}, bought {bought}, sold {sold}"
      if let some p := price then
        checkAllocation true sym (Auction.executable true buys p) vol allocs
        checkAllocation false sym (Auction.executable false sells p) vol allocs
    | .tradeExecuted _ sym p q b sl =>
      let some inst := s.instrument? sym | fail "I9: trade in an unknown symbol"
      ensure (s.phaseOf sym == .continuous) s!"I9: trade in {sym} outside the continuous phase"
      ensure (withinBands s inst inst.refPrice p) s!"I9: trade at {p} in {sym} outside the bands"
      ensure (validPrice p) s!"I9: trade price {p} is not on the grid"
      -- the two fills follow the trade
      match events[i+1]?, events[i+2]? with
      | some { body := .fill b' _ _ .buy p1 q1 .., .. }, some { body := .fill s' _ _ .sell p2 q2 .., .. } =>
        ensure (b' == b && s' == sl && p1 == p && p2 == p && q1 == q && q2 == q)
          "I7: the fills of a trade do not match it"
      | _, _ => fail "I7: a trade is not followed by its two fills"
    | .fill _ _ _ _ _ _ fee issueFee _ => feeIncome := feeIncome + fee + issueFee
    | .cashTransferred src dst amt _ =>
      if dst == HolderId.bank then feeIncome := feeIncome + amt
      if src == HolderId.bank then feeIncome := feeIncome - amt
    | _ => pure ()
    s := s.apply e
    i := i + 1
  let bankDelta := (after.holder HolderId.bank).cash - (before.holder HolderId.bank).cash
  ensure (bankDelta == feeIncome) s!"I7: the bank's cash changed by {bankDelta}, fees and transfers say {feeIncome}"
  -- I11
  ensure (encode s == encode after) "I11: replaying the events does not reproduce the state"

end Invariants
end Agora
