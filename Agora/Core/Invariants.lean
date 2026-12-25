import Agora.Core.Step

/-!
# Invariants (docs/design.md §5.7)

`check` tests the invariants of one state that concern cash, shares and orders (I1–I6, I8, I9
for orders). `checkStep` tests what can only be seen across a step: fills balance and auction
allocations follow §4.5, recomputed from the orders (I7), executions lie within the band in
force and go to executable orders (I9), monotonic time and sequence (I10) and replay (I11).
The tests run both after every step. I8 is checked on the state after every step, so it also
covers what retirements and liquidation distributions do to other holders (§3.6.3, §3.10).
Beyond the table of §5.7, `check` tests the bookkeeping of the later sections: bonds and their
maturity index (§3.7), pending dividends (§3.6.1) and liquidated AGs (§3.10); `checkStep`
recomputes every valuation point (§3.4, §3.5) independently of `Valuation.compute`.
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
      if c.status != .active then continue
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
  -- I8, rule 2a: the AGs holding an AG together stay within the cross-holding limit
  for (sym, c) in s.companies do
    if c.status != .active then continue
    let cross := s.crossHeld sym
    ensure (cross * 10000 ≤ c.issued * cfg.rules.maxCrossHoldingBps)
      s!"I8: AGs hold {cross} (bids counted) of {sym}, above the cross-holding limit"
  for (sym, _) in s.companies do
    let os := s.ordersIn sym
    for o in os do
      if s.isHouseOrBank o.holder then continue
      let p := s.partyOf o.holder
      ensure (!(os.any fun x => x.side != o.side && s.partyOf x.holder == p))
        s!"I8: two-sided orders of one party in {sym}"
  -- bonds (§3.7): at most maxBonds per AG, every bond indexed by maturity under its holder
  let mut bonds := 0
  for (hid, h) in s.holders do
    if h.kind == .company then
      ensure (h.bonds.size ≤ cfg.rules.maxBonds) s!"§3.7: {hid} has {h.bonds.size} bonds"
    for (id, b) in h.bonds do
      ensure (b.id == id) s!"§3.7: bond {id} stored under the wrong id"
      ensure (s.maturities.get? ⟨b.maturesAt cfg.dayMs, id⟩ == some hid)
        s!"§3.7: bond {id} of {hid} is not in the maturity index"
      bonds := bonds + 1
  ensure (s.maturities.size == bonds) "§3.7: the maturity index lists bonds nobody holds"
  for (sym, c) in s.companies do
    -- pending dividends (§3.6.1): the reservation covers the frozen outstanding shares
    if let some d := c.pendingDividend then
      ensure (d.reservedCents == d.perShareCents * s.outstanding sym)
        s!"§3.6.1: {sym}: dividend reservation {d.reservedCents} for {s.outstanding sym} shares"
      ensure ((s.ordersOf sym).all (·.symbol != sym))
        s!"§3.6.1: {sym} has orders in its own symbol while its dividend is pending"
    -- liquidated AGs (§3.10): delisted, nothing left, no shares anywhere
    if c.status == .liquidated then
      let h := s.holder sym
      ensure (c.issued == 0 && totalShares s sym == 0) s!"§3.10: shares of liquidated {sym} remain"
      ensure (h.cash == 0 && h.reservedCash == 0 && h.positions.isEmpty && h.bonds.isEmpty)
        s!"§3.10: liquidated {sym} still holds cash, shares or bonds"
      ensure ((s.ordersOf sym).isEmpty && (s.ordersIn sym).isEmpty)
        s!"§3.10: orders of or in liquidated {sym} remain"
      ensure c.pendingDividend.isNone s!"§3.10: liquidated {sym} has a pending dividend"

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

/-- A valuation point recomputed from §3.4 and §3.5 on the state `s` it was computed on, written
independently of `Valuation.compute`: per holder `cash + bonds + Σ_{X ≠ h} position · v` with `v` the
mark (above `BVPS_prev` at most the mark an hour ago), clamped between `maxMarkdownBps` below and
`maxMarkupBps` above `BVPS_prev`, BVPS, score, the leaderboard order with competition ranks, and that exactly the
active, not disqualified AGs are ranked. -/
def checkValuation (s : WorldState) (t : Time) (v : Valuation) : Except String Unit := do
  ensure (v.asOf == t) "§3.4: valuation at the wrong time"
  let cfg := s.config
  for cv in v.companies do
    let some c := s.company? cv.symbol | fail s!"§3.4: valuation of unknown {cv.symbol}"
    if c.status != .active then
      ensure (cv.score == c.score && cv.nav == c.nav && cv.bvps == c.bvpsPrev && cv.markPrev == c.markPrev)
        s!"§3.5: liquidated {cv.symbol} must keep its last figures"
      continue
    ensure (cv.mark == Valuation.markOf s c t) s!"§3.4.1: mark of {cv.symbol}"
    ensure (cv.markSet == (Valuation.markSetOf s c t).isSome) s!"§3.4.1: whether volume set the mark of {cv.symbol}"
    -- §3.4.2: the mark an hour ago, from the last point before t − w if volume set both marks;
    -- kept from the last point if the mark is stale
    let hourAgo := t - cfg.rules.markWindowSeconds * 1000
    let last := c.markHistory.foldl (init := none) fun acc e => if e.1 < hourAgo then some e else acc
    let mp := if !cv.markSet then c.markPrev
      else match last with
        | some (_, x, true) => x
        | _ => 0
    ensure (cv.markPrev == mp) s!"§3.4.2: mark an hour ago of {cv.symbol} is {cv.markPrev}, recomputed {mp}"
    let h := s.holder cv.symbol
    let mut nav : Int := h.cash
    for (_, b) in h.bonds do nav := nav + b.valueAt cfg.dayMs t
    for (y, cy) in s.companies do
      if y == cv.symbol || cy.status != .active then continue
      let cvy := v.companies.find? (·.symbol == y)
      let my := (cvy.map (·.mark)).getD cy.mark
      let mp := (cvy.map (·.markPrev)).getD cy.markPrev
      -- §3.4.2: the mark; above BVPS_prev at most the mark an hour ago and maxMarkupBps above
      -- BVPS_prev; at least maxMarkdownBps below BVPS_prev
      let b := cy.bvpsPrev.toNat
      let floor := b * (10000 - min 10000 cfg.rules.maxMarkdownBps) / 10000
      let cap := b * (10000 + cfg.rules.maxMarkupBps) / 10000
      let vy := if my > b && my > mp then (if mp > b then mp else b) else my
      let vy := if vy > cap then cap else vy
      let vy := if vy < floor then floor else vy
      nav := nav + (h.position y : Int) * (vy : Nat)
    ensure (cv.nav == nav) s!"§3.4.2: NAV of {cv.symbol} is {cv.nav}, recomputed {nav}"
    let out := s.outstanding cv.symbol
    ensure (cv.outstanding == out) s!"§3.4.2: outstanding of {cv.symbol}"
    ensure (out > 0 && cv.bvps == nav / out) s!"§3.4.2: BVPS of {cv.symbol}"
    ensure (cv.score == (cv.bvps + c.cumDividendsPerShare) * 10000 / c.initialPrice)
      s!"§3.5: score of {cv.symbol}"
  ensure (v.companies.size == s.companies.size) "§3.4: a valuation covers every AG"
  -- the leaderboard
  let board := v.leaderboard
  ensure (board.size == s.companies.size) "§3.5: the leaderboard lists every AG"
  let mut prev : Option LeaderboardEntry := none
  let mut i := 0
  for e in board do
    i := i + 1
    let some c := s.company? e.symbol | fail s!"§3.5: unknown {e.symbol} on the leaderboard"
    let ranked := c.status == .active && !c.disqualified
    ensure (ranked == e.rank.isSome) s!"§3.5: {e.symbol} ranked {e.rank}, status {repr c.status}"
    if let some p := prev then
      if p.rank.isSome && e.rank.isSome then
        ensure (p.score > e.score || (p.score == e.score && p.nav ≥ e.nav))
          "§3.5: the leaderboard is not sorted by score and NAV"
        let expect := if p.score == e.score && p.nav == e.nav then p.rank else some i
        ensure (e.rank == expect) s!"§3.5: {e.symbol} has rank {e.rank}, expected {expect}"
      else if e.rank.isSome then fail "§3.5: a ranked entry after an unranked one"
      else if p.rank.isNone then
        ensure (p.score > e.score || (p.score == e.score && (p.nav > e.nav ||
            (p.nav == e.nav && p.symbol < e.symbol))))
          "§3.5: unranked entries are not ordered by score, NAV and symbol"
    else if e.rank.isSome then ensure (e.rank == some 1) "§3.5: the first rank is 1"
    prev := some e
  -- owners: each owner with a ranked AG appears once, with its best one, ranked among owners
  let mut j := 0
  let mut prevO : Option (OwnerEntry × LeaderboardEntry) := none
  for o in v.owners do
    j := j + 1
    let mine := board.filter (fun e => e.ownerId == o.ownerId && e.rank.isSome)
    let some best := mine[0]? | fail s!"§3.5: owner {o.ownerId} has no ranked AG"
    ensure (best.symbol == o.symbol && best.score == o.score) s!"§3.5: owner {o.ownerId}'s best AG"
    let expect := match prevO with
      | some (po, pe) => if pe.score == best.score && pe.nav == best.nav then po.rank else j
      | none => 1
    ensure (o.rank == expect) s!"§3.5: owner {o.ownerId} has rank {o.rank}, expected {expect}"
    prevO := some (o, best)
  let owners := (board.filter (·.rank.isSome)).map (·.ownerId) |>.toList.eraseDups
  ensure (owners.length == v.owners.size) "§3.5: the owner table lists every owner with a ranked AG"

/-- What an event moves into (positive) or out of the bank. -/
def bankFlow (e : EventBody) : Int :=
  match e with
  | .fill _ _ _ _ _ _ fee issueFee _ => fee + issueFee
  | .cashTransferred src dst amt _ =>
    (if dst == HolderId.bank then (amt : Int) else 0) - (if src == HolderId.bank then (amt : Int) else 0)
  | .bondBought _ b => b.principal
  | .bondRedeemed _ _ _ amt => -(amt : Int)
  | .dividendPaid _ _ ps _ =>
    ps.foldl (init := (0 : Int)) fun acc p =>
      acc + (p.tax : Int) + (if p.holder == HolderId.bank then (p.gross : Int) - p.tax else 0)
  | _ => 0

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
    | .valuationComputed v => checkValuation s e.time v
    | _ => pure ()
    feeIncome := feeIncome + bankFlow e.body
    s := s.apply e
    i := i + 1
  let bankDelta := (after.holder HolderId.bank).cash - (before.holder HolderId.bank).cash
  ensure (bankDelta == feeIncome)
    s!"I7: the bank's cash changed by {bankDelta}, fees, transfers, bonds and dividends say {feeIncome}"
  -- I11
  ensure (encode s == encode after) "I11: replaying the events does not reproduce the state"

end Invariants
end Agora
