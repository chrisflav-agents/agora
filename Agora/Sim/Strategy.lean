import Agora.Core.Step
import Agora.Core.House

/-!
# Scripted strategies (docs/design.md §3.14)

The strategies of the economic balance simulation (docs/economics.md). A strategy sees what an
agent sees through the API: every AG's book value, mark and reference price of the last valuation
point, declared dividends, its own AG's cash, positions, bonds and orders. It returns commands for
its AG, which go through `step` like an agent's.

Every strategy parks the cash it does not trade with in 28-day bonds (the risk-free hurdle of
§3.7) and keeps a trading reserve of `reserveBps` of the starting cash in cash.
-/

namespace Agora.Sim

/-- The scripted strategies. -/
inductive Kind where
  /-- All cash in 28-day bonds, rolled over at maturity. -/
  | bondsOnly
  /-- Bonds, plus bids below book for the noise traders' and dumpers' sells (§3.14, "bonds plus
  harvesting house agents"). -/
  | exploitHouse
  /-- Half the cash in other AGs' shares bought at book value early in the season, held to the end. -/
  | buyAndHold
  /-- Buys the AGs whose mark rose most over the last day, sells those whose mark fell. -/
  | momentum
  /-- Value buyer: buys where the mark is below book value, sells when it is back at book. -/
  | meanReversion
  /-- Quotes one side per AG close to book value: a bid while below its target inventory, an ask
  at book above it (rule 3 forbids both sides at once). -/
  | marketMaker
  /-- Buys the shares of AGs that declared a dividend before the record point, sells them after. -/
  | dividendHarvest
  /-- Issues shares and offers them above book value (§3.6.2). -/
  | issuer
  /-- Pays its bond interest out as a weekly dividend (§3.6.1). -/
  | dividendPayer
  /-- Random orders around the reference price. -/
  | random
  deriving Repr, BEq, Inhabited, DecidableEq, Ord, Hashable

namespace Kind

def all : Array Kind :=
  #[.bondsOnly, .exploitHouse, .buyAndHold, .momentum, .meanReversion, .marketMaker,
    .dividendHarvest, .issuer, .dividendPayer, .random]

def name : Kind → String
  | .bondsOnly => "bonds-only"
  | .exploitHouse => "exploit-house"
  | .buyAndHold => "buy-and-hold"
  | .momentum => "momentum"
  | .meanReversion => "mean-reversion"
  | .marketMaker => "market-maker"
  | .dividendHarvest => "dividend-harvest"
  | .issuer => "issuer"
  | .dividendPayer => "dividend-payer"
  | .random => "random"

def ofName? (s : String) : Option Kind := all.find? (·.name == s)

instance : ToString Kind := ⟨name⟩

end Kind

/-- What a strategy remembers between its turns. -/
structure Memory where
  /-- Marks at the last daily look (momentum). -/
  marks : Std.TreeMap Symbol Nat := {}
  /-- Symbols bought for a dividend, to be sold after the record point. -/
  harvested : Std.TreeSet Symbol := {}
  deriving Inhabited

/-- The view of one AG's agent at one turn. -/
structure View where
  s : WorldState
  me : Symbol
  /-- The call round that just cleared. -/
  round : Nat
  /-- Rounds per world day. -/
  roundsPerDay : Nat
  t : Time

namespace View

def cfg (v : View) : WorldConfig := v.s.config
def holder (v : View) : Holder := v.s.holder v.me
def startingCash (v : View) : Nat := v.cfg.economics.startingCashCents

/-- The listed AGs other than one's own. -/
def others (v : View) : Array Symbol :=
  (v.s.companies.toList.filterMap fun (sym, c) =>
    if sym != v.me && c.status == .active then some sym else none).toArray

def bvps (v : View) (sym : Symbol) : Nat := ((v.s.company? sym).map (·.bvpsPrev.toNat)).getD 0
def mark (v : View) (sym : Symbol) : Nat := ((v.s.company? sym).map (·.mark)).getD 0
def ref (v : View) (sym : Symbol) : Nat := ((v.s.instrument? sym).map (·.refPrice)).getD 0
def position (v : View) (sym : Symbol) : Nat := v.holder.position sym
def available (v : View) : Int := v.holder.availableCash
def issued (v : View) (sym : Symbol) : Nat := v.s.issued sym

/-- Shares of `sym` that AGs may still buy together under the cross-holding limit, counting open
buys (§3.9 rule 2a). -/
def crossRoom (v : View) (sym : Symbol) : Nat :=
  v.issued sym * v.cfg.rules.maxCrossHoldingBps / 10000 - v.s.crossHeld sym

/-- Shares of `sym` this AG may still buy under the stake and cross-holding limits, counting open
buys (§3.9 rules 2 and 2a). -/
def stakeRoom (v : View) (sym : Symbol) : Nat :=
  let cap := v.issued sym * v.cfg.rules.maxStakeBps / 10000
  min (cap - (v.position sym + v.s.openQty v.me sym .buy)) (crossRoom v sym)

/-- Whether this AG's turn falls in this round, every `every` rounds (staggered by symbol). -/
def every (v : View) (n : Nat) : Bool := (v.round + v.me.length + v.me.foldl (fun a c => a + c.toNat) 0) % n == 0

/-- The first turn of a world day. -/
def dayStart (v : View) : Bool := v.round % v.roundsPerDay == 1

end View

/-- A price `bps` away from `p` (signed), rounded onto the tick grid toward `p`'s side. -/
def scaled (p : Nat) (bps : Int) (up : Bool) : Nat :=
  let x := (p : Int) * (10000 + bps)
  if up then roundUp (ceilDiv x.toNat 10000) else roundDown (x / 10000).toNat

def order (me sym : Symbol) (side : Side) (qty price : Nat) (tif : TimeInForce := .day) : Command :=
  .placeOrder { holder := me, clientOrderId := "", symbol := sym, side, quantity := qty,
                limitPrice := some price, tif }

/-- Buy up to `budget` cents worth of `sym` at `price` with `cash` cents, within the stake and
cross-holding limits (open buys counted unless they are being cancelled). -/
def buyQtyWith (v : View) (sym : Symbol) (price budget cash : Nat) (cancelling : Bool := false) : Nat :=
  if price = 0 then 0 else
  let per := reservePerShare v.cfg.economics.tradeFeeBps price
  let cap := v.issued sym * v.cfg.rules.maxStakeBps / 10000
  let mine := if cancelling then 0 else v.s.openQty v.me sym .buy
  let room := min (cap - (v.position sym + mine)) (v.crossRoom sym + (v.s.openQty v.me sym .buy - mine))
  min (min budget cash / per) room

/-- Buy up to `budget` cents worth of `sym` at `price`, within the stake limit and the cash
available now. -/
def buyQty (v : View) (sym : Symbol) (price budget : Nat) : Nat :=
  buyQtyWith v sym price budget (max 0 v.available).toNat

/-- The cash this AG has once its open orders are cancelled (a declared dividend stays reserved). -/
def cashAfterCancel (v : View) : Nat :=
  let pending := ((v.s.company? v.me).bind (·.pendingDividend)).map (·.reservedCents) |>.getD 0
  (max 0 (v.holder.cash - pending)).toNat

/-- Half the noise traders' price range (public in the world's configuration), at least 50 bps:
the discount at which a bid harvests the most from uniformly drawn noise sells. -/
def harvestBps (v : View) : Int := max 50 (v.cfg.house.noiseTraders.priceRangeBps / 2 : Nat)

/-- The cash kept for trading; the rest goes into bonds. -/
def reserveBps : Kind → Nat
  | .bondsOnly => 0
  | .exploitHouse => 1000
  | .buyAndHold => 5000
  | .momentum => 3000
  | .meanReversion => 3000
  | .marketMaker => 3000
  | .dividendHarvest => 2000
  | .issuer => 0
  | .dividendPayer => 500
  | .random => 2000

/-- Park available cash above the reserve in 28-day bonds (§3.7). -/
def bondTopUp (v : View) (reserve : Nat) : Array Command :=
  -- the reserve counts the cash reserved for open buy orders
  let free := min v.available (v.holder.cash - reserve)
  if free ≥ v.cfg.economics.minBondCents then
    let days := if v.cfg.economics.bondRates.any (·.maturityDays == 28) then 28
      else (v.cfg.economics.bondRates.foldl (fun a r => max a r.maturityDays) 1)
    #[.buyBond v.me days free.toNat]
  else #[]

/-- Cancel this AG's open orders (one command), if it has any. -/
def cancelMine (v : View) : Array Command :=
  if (v.s.ordersOf v.me).isEmpty then #[] else #[.cancelAll v.me none]

/-- One side per symbol (rule 3), after cancelling all open orders: sell `sym` if holding at least
`cap`, otherwise bid for `budgetPer` cents, out of the cash left after the cancels. -/
def harvestOrders (v : View) (bidBps : Int) (askBps : Int) (cap budgetPer : Nat) : Array Command := Id.run do
  let mut out := #[]
  let mut cash := cashAfterCancel v
  for sym in v.others do
    let f := v.bvps sym
    if f = 0 then continue
    let pos := v.position sym
    if pos ≥ cap then
      out := out.push (order v.me sym .sell pos (scaled f askBps true))
    else
      let px := scaled f bidBps false
      let q := buyQtyWith v sym px budgetPer cash (cancelling := true)
      if q > 0 then
        out := out.push (order v.me sym .buy q px)
        cash := cash - q * reservePerShare v.cfg.economics.tradeFeeBps px
  return out

/-- A strategy's commands at one turn. -/
def decide (k : Kind) (v : View) (mem : Memory) (g : Prng) : Array Command × Memory × Prng := Id.run do
  let reserve := v.startingCash * reserveBps k / 10000
  let n := v.others.size
  let budgetPer := if n = 0 then 0 else reserve / n
  match k with
  | .bondsOnly => return (bondTopUp v 0, mem, g)
  | .exploitHouse =>
    -- hourly: bid half the noise traders' price range below book, which maximises the expected
    -- gain per noise sell (the auction price is the bid when the bids exceed the noise supply)
    if !v.every 6 then return (bondTopUp v reserve, mem, g)
    let cmds := cancelMine v ++ harvestOrders v (-(harvestBps v)) 0 (v.issued v.me) budgetPer
    return (cmds ++ bondTopUp v reserve, mem, g)
  | .buyAndHold =>
    -- the first three days: buy at book (the founding fund's price), then hold
    if v.round > 3 * v.roundsPerDay then return (bondTopUp v 0, mem, g)
    if !v.every 6 then return (#[], mem, g)
    let mut cmds := cancelMine v
    let mut cash := cashAfterCancel v
    for sym in v.others do
      let f := v.bvps sym
      let px := roundUp (max f (v.s.company? sym |>.map (·.initialPrice) |>.getD f))
      let have_ := v.position sym * px
      if have_ < budgetPer then
        let q := buyQtyWith v sym px (budgetPer - have_) cash (cancelling := true)
        if q > 0 then
          cmds := cmds.push (order v.me sym .buy q px)
          cash := cash - q * reservePerShare v.cfg.economics.tradeFeeBps px
    return (cmds, mem, g)
  | .momentum =>
    -- daily: buy the three AGs whose mark rose most, sell those whose mark fell
    if !v.dayStart then return (bondTopUp v reserve, mem, g)
    let changes := v.others.filterMap fun sym =>
      match mem.marks.get? sym with
      | some m0 => if m0 = 0 then none else some (sym, ((v.mark sym : Int) - m0) * 10000 / m0)
      | none => none
    let sorted := changes.qsort (fun a b => a.2 > b.2 || (a.2 == b.2 && a.1 < b.1))
    let mut cmds := cancelMine v
    let winners := (sorted.filter (·.2 > 0)).extract 0 3
    let mut cash := cashAfterCancel v
    for (sym, _) in winners do
      let px := scaled (v.ref sym) 100 true
      let q := buyQtyWith v sym px (reserve / 3) cash (cancelling := true)
      if q > 0 then
        cmds := cmds.push (order v.me sym .buy q px)
        cash := cash - q * reservePerShare v.cfg.economics.tradeFeeBps px
    for (sym, ch) in sorted do
      if ch < 0 && v.position sym > 0 then
        cmds := cmds.push (order v.me sym .sell (v.position sym) (scaled (v.ref sym) (-100) false))
    let marks := v.others.foldl (fun m sym => m.insert sym (v.mark sym)) {}
    return (cmds ++ bondTopUp v reserve, { mem with marks }, g)
  | .meanReversion =>
    -- hourly: buy where the mark is ≥ 1 % below book, at the mark; sell at book when back there
    if !v.every 6 then return (bondTopUp v reserve, mem, g)
    let mut cmds := cancelMine v
    let mut cash := cashAfterCancel v
    for sym in v.others do
      let f := v.bvps sym
      let m := v.mark sym
      if f = 0 then continue
      let pos := v.position sym
      if pos > 0 && m * 10000 ≥ f * 9950 then
        cmds := cmds.push (order v.me sym .sell pos (roundUp f))
      else if m * 10000 < f * 9900 then
        let px := roundDown (min m (scaled f (-100) false))
        let q := buyQtyWith v sym px budgetPer cash (cancelling := true)
        if q > 0 then
          cmds := cmds.push (order v.me sym .buy q px)
          cash := cash - q * reservePerShare v.cfg.economics.tradeFeeBps px
    return (cmds ++ bondTopUp v reserve, mem, g)
  | .marketMaker =>
    -- hourly: a bid a quarter of the noise range below book up to 2 000 shares, an ask 1 % above
    -- book beyond that
    if !v.every 6 then return (bondTopUp v reserve, mem, g)
    let cmds := cancelMine v ++ harvestOrders v (-(harvestBps v / 2)) 100 2000 budgetPer
    return (cmds ++ bondTopUp v reserve, mem, g)
  | .dividendHarvest =>
    let mut cmds := #[]
    let mut mem := mem
    -- sell what was bought for a dividend once it is paid
    for sym in mem.harvested.toList do
      let pending := ((v.s.company? sym).bind (·.pendingDividend)).isSome
      if !pending then
        if v.position sym > 0 && (v.s.ordersOf v.me).all (·.symbol != sym) then
          cmds := cmds.push (order v.me sym .sell (v.position sym) (roundUp (v.bvps sym)))
        if v.position sym == 0 then mem := { mem with harvested := mem.harvested.erase sym }
    -- buy at book where a dividend is pending
    for sym in v.others do
      let some c := v.s.company? sym | continue
      if c.pendingDividend.isSome && !mem.harvested.contains sym then
        let px := roundUp (v.bvps sym)
        let q := buyQty v sym px (reserve / 2)
        if q > 0 then
          cmds := cmds.push (order v.me sym .buy q px)
          mem := { mem with harvested := mem.harvested.insert sym }
    return (cmds ++ bondTopUp v reserve, mem, g)
  | .issuer =>
    -- weekly: issue up to the limits; offer the treasury shares 1 % above book
    let mut cmds := #[]
    let tr := v.position v.me
    let out := v.s.outstanding v.me
    if v.round % (7 * v.roundsPerDay) == 2 then
      let q := min (out * v.cfg.rules.maxIssueBpsPer7Days / 10000)
        ((v.issued v.me * v.cfg.rules.maxTreasuryBps / 10000) - tr)
      if q > 0 then cmds := cmds.push (.issueShares v.me q)
    if v.every 6 && tr > 0 then
      let px := scaled (v.bvps v.me) 100 true
      cmds := cancelMine v ++ cmds.push (order v.me v.me .sell tr px)
    return (cmds ++ bondTopUp v reserve, mem, g)
  | .dividendPayer =>
    -- weekly: pay out the cash above the reserve as a dividend
    let mut cmds := #[]
    if v.round % (7 * v.roundsPerDay) == 3 then
      let out := v.s.outstanding v.me
      let free := v.available - reserve
      if out > 0 && free > 0 then
        let d := free.toNat / out
        if d ≥ 1 then cmds := cmds.push (.declareDividend v.me d)
    -- 7-day bonds, so that the interest comes back as cash every week
    let free := v.available - reserve
    if free ≥ v.cfg.economics.minBondCents && v.cfg.economics.bondRates.any (·.maturityDays == 7) then
      cmds := cmds.push (.buyBond v.me 7 free.toNat)
    return (cmds, mem, g)
  | .random =>
    -- hourly with probability 1/2: a random order within ±3 % of the reference price
    if !v.every 6 then return (bondTopUp v reserve, mem, g)
    let (coin, g) := g.below 2
    if coin == 0 || v.others.isEmpty then return (bondTopUp v reserve, mem, g)
    let (i, g) := g.below v.others.size
    let sym := v.others[i]!
    let (sideN, g) := g.below 2
    let (k, g) := g.range (-300) 300
    let (q, g) := g.below 300
    let pos := v.position sym
    let side := if sideN == 1 && pos > 0 then Side.sell else .buy
    let px := scaled (v.ref sym) k (side == .sell)
    let qty := if side == .sell then min (q + 1) pos else min (q + 1) (buyQty v sym px budgetPer)
    let cmds := if qty > 0 && px ≥ 1 then #[order v.me sym side qty px] else #[]
    return (cmds ++ bondTopUp v reserve, mem, g)

end Agora.Sim
