import AgoraTests.Market

/-!
# House agents (docs/design.md §5.8) and the strategy simulation (§3.14)

The market maker's quotes, the noise traders' orders and the fundamental trader's targets with
hand-computed numbers; their budgets and the market maker's loss limit; a world with only house
agents and idle AGs, which must trade in every round; a 30-day season with scripted strategies in
which the house funds stay within their budgets; and a short run of the simulation protocol (the
smoke version CI also runs as `agora simulate --smoke`).
-/

namespace AgoraTests.House

open Agora
open AgoraTests.Market (roundAt callWorld)

/-- The default house agents (§5.8), as a world without configuration gets them. -/
def houseConfig (seed : Nat := 1) : WorldConfig := { callConfig seed with house := {} }

def ordersOf (sim : Sim) (h : HolderId) (sym : Symbol) (side : Side) : List Order :=
  (sim.s.ordersOf h).filter fun o => o.symbol == sym && o.side == side

def budgets (es : Array Event) : Array (HolderId × Nat) :=
  es.filterMap fun e => match e.body with
    | .cashTransferred src dst amt .houseBudget => if src == HolderId.bank then some (dst, amt) else none
    | _ => none

def unitTests : List Test := [
  test "§5.8 the house funds exist from the start and are funded at opening and per AG" do
    let mut sim ← Sim.create (houseConfig)
    let ids := sim.s.holders.toList.filterMap fun (id, h) => if h.kind == .house then some id else none
    expectEq ids ["fundamental", "ipo", "mm", "noise-1", "noise-2", "noise-3", "noise-4", "noise-5"]
      "house funds"
    sim ← sim.found (t0 + 1) 1 "AAA"
    sim ← sim.found (t0 + 2) 2 "BBB"
    -- the market maker's and the noise traders' budgets come with each AG
    let perAG := #[("mm", 20000000), ("noise-1", 1000000), ("noise-2", 1000000), ("noise-3", 1000000),
      ("noise-4", 1000000), ("noise-5", 1000000)]
    expectEq (budgets sim.events) (perAG ++ perAG) "budgets per AG"
    let k := sim.events.size
    sim ← sim.tick (t0 + hour)
    let b := budgets (sim.events.extract k sim.events.size)
    expectEq b #[("noise-1", 5000000), ("noise-2", 5000000), ("noise-3", 5000000), ("noise-4", 5000000),
      ("noise-5", 5000000), ("fundamental", 50000000)] "budgets at opening"
    expectEq (sim.s.house.funded.getD "mm" 0) 40000000 "recorded budget"
    expectEq (sim.s.house.funded.getD "noise-1" 0) 7000000 "recorded budget of a noise trader"
    expectEq sim.s.house.mmDayStartNav 40000000 "the day starts with the budget",
  test "§5.8.1 the market maker quotes BVPS ± spread/2 for quoteQty shares, no ask without shares" do
    let sim ← callWorld ["AAA", "BBB"] (houseConfig)
    let bid := ordersOf sim "mm" "AAA" .buy
    expectEq (bid.map (·.limit)) [940] "bid at 1 000 · (1 − 6 %)"
    expectEq (bid.map (·.quantity)) [200] "quoteQty"
    expectEq (ordersOf sim "mm" "AAA" .sell).length 0 "no ask without shares",
  test "§5.8.1 quotes: inventory skew, inventory limit, cash" do
    let cfg : MarketMakerConfig := {}
    let sim ← callWorld ["AAA", "BBB"] (houseConfig)
    -- without the founding fund's offer, which caps the ask (see the next test)
    let s := { sim.s with orders := sim.s.orders.filter fun _ o => o.holder != HolderId.ipo }
    let h0 := s.holder "mm"
    -- 2 500 shares = half of the inventory limit (5 % of 100 000): both quotes 50 bps lower
    let h := h0.setPosition "AAA" 2500
    let (b, a) := MarketMaker.quotes cfg s "AAA" h 100000000
    expectEq (b.map (·.limit)) (some 935) "bid 1 000 · (1 − 6 % − 0.5 %)"
    expectEq (a.map (·.limit)) (some 1055) "ask 1 000 · (1 + 6 % − 0.5 %)"
    expectEq (a.map (·.quantity)) (some 200) "ask quoteQty"
    -- at the inventory limit: no bid
    let (b, a) := MarketMaker.quotes cfg s "AAA" (h0.setPosition "AAA" 5000) 100000000
    expect b.isNone "no bid at the inventory limit"
    expectEq (a.map (·.limit)) (some 1050) "ask skewed by 100 bps"
    -- little cash: a smaller bid
    let (b, _) := MarketMaker.quotes cfg s "AAA" h0 (100 * 941)
    expectEq (b.map (·.quantity)) (some 100) "as many shares as the cash covers (price plus fee)",
  test "§5.8.1 the market maker's ask stays a tick below the founding fund's offer" do
    let cfg : MarketMakerConfig := {}
    let sim ← callWorld ["AAA", "BBB"] (houseConfig)
    expectEq (sim.s.fundOffer? "AAA") (some 1000) "the fund offers at book value"
    let h := (sim.s.holder "mm").setPosition "AAA" 2500
    let (b, a) := MarketMaker.quotes cfg sim.s "AAA" h 100000000
    expectEq (b.map (·.limit)) (some 935) "the bid is unchanged"
    expectEq (a.map (·.limit)) (some 999) "ask min(1 055, 1 000 − 1 tick)",
  test "§5.8.1 the market maker stops for the day at its daily loss limit and resumes the next day" do
    let mut sim ← callWorld ["AAA", "BBB"] (houseConfig)
    -- a loss of more than 2 % of its NAV: move cash out of the market maker
    let nav := sim.s.house.mmDayStartNav
    let loss := (nav * 201 / 10000).toNat
    sim := { sim with s := sim.s.modifyHolder "mm" (fun h => { h with cash := h.cash - loss })
                                |>.modifyHolder HolderId.bank (fun h => { h with cash := h.cash + loss }) }
    let k := sim.events.size
    sim ← sim.round 1
    let es := sim.events.extract k sim.events.size
    expect (es.any fun e => match e.body with | .marketMakerStopped _ => true | _ => false) "stopped"
    expectEq (sim.s.ordersOf "mm").length 0 "all quotes cancelled"
    expect sim.s.house.mmStopped "stopped for the day"
    sim ← sim.round 2
    expectEq (sim.s.ordersOf "mm").length 0 "still stopped"
    -- the next world day: quoting again
    sim ← sim.tick (t0 + day + 11 * minute)
    expect (!sim.s.house.mmStopped) "a new day"
    expect ((sim.s.ordersOf "mm").length > 0) "quoting again",
  test "§5.8.3 noise traders: ioc orders within ±10 % of BVPS, at most maxQty shares, 6 per turn" do
    let mut sim ← callWorld ["AAA", "BBB", "CCC"] (houseConfig)
    for n in [1:20] do sim ← sim.round n
    let os := sim.events.filterMap fun e => match e.body with
      | .orderAccepted o => if o.holder.startsWith "noise-" then some o else none
      | _ => none
    expect (os.size ≥ 5) s!"noise orders were placed ({os.size})"
    for o in os do
      expect (o.tif == .ioc) "time in force ioc"
      expect (o.quantity ≥ 1 && o.quantity ≤ 100) "quantity in [1, maxQty]"
      expect (o.limit ≥ 900 && o.limit ≤ 1100) s!"limit {o.limit} within ±10 % of BVPS 1 000"
    -- 864 orders a day over 144 rounds: 6 per trader and turn, at the opening turn and 19 rounds
    expect (os.size ≤ 5 * 6 * 20) s!"at most six orders per trader and turn ({os.size})"
    expect (os.size ≥ 5 * 6 * 10) s!"most draws give an order ({os.size})"
    -- ioc: only the orders of the last turn wait for the next auction; older ones expired
    let open_ := sim.s.orders.values.filter (·.holder.startsWith "noise-")
    expect (open_.length ≤ 5 * 6) s!"only the last turn's noise orders are open ({open_.length})",
  test "§5.8.3 noise traders sell with the share of their NAV held in shares, below the fund's offer" do
    let cfg : NoiseTradersConfig := {}
    let sim ← callWorld ["AAA", "BBB"] (houseConfig)
    -- without noise-1's open orders, which would block draws on the other side
    let s := { sim.s with orders := sim.s.orders.filter fun _ o => o.holder != "noise-1" }
    let syms := #["AAA", "BBB"]
    let draws (h : Holder) : Array PlaceOrder := Id.run do
      let mut g := Prng.ofWords 1 2 3 4
      let mut out := #[]
      for _ in [0:400] do
        let (p, g') := NoiseTrader.draw cfg s syms h g
        g := g'
        if let some p := p then out := out.push p
      return out
    -- only cash: only buys
    let h0 := { (s.holder "noise-1") with cash := 1000000, reservedCash := 0, positions := {}, reservedShares := {} }
    expectEq (NoiseTrader.sellBps s h0) 0 "no shares"
    expect ((draws h0).all (·.side == .buy)) "only buys"
    -- 3 000 AAA at 1 000 and A$ 10 000 cash: 75 % of the NAV in shares
    let h1 := h0.setPosition "AAA" 3000
    expectEq (NoiseTrader.sellBps s h1) 7500 "75 % in shares"
    let ds := draws h1
    let sells := ds.filter (·.side == .sell)
    expect (sells.size * 100 ≥ ds.size * 65 && sells.size * 100 ≤ ds.size * 85)
      s!"about 75 % sells ({sells.size} of {ds.size})"
    expect (sells.all (·.symbol == "AAA")) "sells only what it holds"
    expect (sells.all fun p => p.limitPrice.getD 0 ≤ 999) "sells a tick below the fund's offer at 1 000"
    -- over half in shares, it buys only from others: below the fund's offer as well
    expect ((ds.filter (·.side == .buy)).all fun p => p.limitPrice.getD 0 ≤ 999) "buys below the offer"
    -- a buy never asks for more than its cash covers
    let h2 := { h0 with cash := 5000 }
    expect ((draws h2).all fun p => p.quantity * p.limitPrice.getD 0 ≤ 5000) "within its cash",
  test "§5.8.3 a noise trader never draws against its own open order in an AG" do
    let cfg : NoiseTradersConfig := {}
    let mut sim ← callWorld ["AAA"] (houseConfig)
    -- noise-1 has an open buy in AAA and shares to sell: every draw in AAA is a buy or nothing
    let h := ((sim.s.holder "noise-1").setPosition "AAA" 100000)
    let o0 : Order := default
    let o : Order :=
      { o0 with id := 999999, holder := "noise-1", symbol := "AAA", side := .buy, limit := 950, quantity := 1 }
    let s := { sim.s with orders := sim.s.orders.insert o.id o }
    let mut g := Prng.ofWords 5 6 7 8
    let mut n := 0
    for _ in [0:200] do
      let (p, g') := NoiseTrader.draw cfg s #["AAA"] h g
      g := g'
      if let some p := p then
        expect (p.side == .buy) "no sell next to its own open buy"
        n := n + 1
    expect (n > 0) "buys are still drawn",
  test "§5.8.3 noise traders are topped up to their base budget each day, within the season cap" do
    -- no noise orders, so that only the test moves the trader's cash
    let cfg := { houseConfig with house := { noiseTraders := { topUpCapBps := 5000, ordersPerDay := 0 } } }
    let mut sim ← callWorld ["AAA", "BBB"] cfg
    -- base budget 5 000 000 + 2 · 1 000 000; cap 50 % of it
    let base : Nat := 7000000
    sim := { sim with s := sim.s.modifyHolder "noise-1" (fun h => { h with cash := h.cash - 2000000 })
                               |>.modifyHolder HolderId.bank (fun h => { h with cash := h.cash + 2000000 }) }
    let c1 := sim.cash "noise-1"
    sim ← sim.tick (t0 + day + minute)
    let topUps := (budgets sim.events).filter (·.1 == "noise-1")
    expectEq (topUps.back?.map (·.2)) (some ((base : Int) - c1).toNat) "topped up to the base budget"
    sim := { sim with s := sim.s.modifyHolder "noise-1" (fun h => { h with cash := h.cash - 3000000 })
                               |>.modifyHolder HolderId.bank (fun h => { h with cash := h.cash + 3000000 }) }
    let k := sim.events.size
    sim ← sim.tick (t0 + 2 * day + minute)
    let b := (budgets (sim.events.extract k sim.events.size)).filter (·.1 == "noise-1")
    let first := (topUps.back?.map (·.2)).getD 0
    expectEq (b.map (·.2)) #[base / 2 - first] "what is left of the cap"
    expectEq (sim.s.house.funded.getD "noise-1" 0) (base + base / 2) "the season's top-ups at the cap",
  test "§5.8.3 noise traders: ordersPerDay = 2 · turnsPerDay gives every trader two orders a turn" do
    let cfg := { houseConfig with house := { noiseTraders := { ordersPerDay := 288 } } }
    let mut sim ← callWorld ["AAA", "BBB"] cfg
    let k := sim.events.size
    sim ← sim.round 1
    let n := ((sim.events.extract k sim.events.size).filter fun e => match e.body with
      | .orderAccepted o => o.holder.startsWith "noise-"
      | _ => false).size
    -- 288 / 144 = 2 orders per trader and turn (some may be rejected and dropped)
    expect (n ≥ 6 && n ≤ 10) s!"two orders per trader in a turn, {n} accepted",
  test "§5.8.4 the fundamental trader bids at 85 % of book while the mark is below it, within 1 % a day" do
    let cfg : FundamentalConfig := {}
    let sim ← callWorld ["AAA", "BBB"] (houseConfig)
    let s := sim.s
    let h := s.holder "fundamental"
    let (b, a) := Fundamental.targets cfg s "AAA" h 50000000
    expect b.isNone "no bid while the mark is at book"
    expect a.isNone "nothing to sell"
    let s' := s.modifyCompany "AAA" ({ · with mark := 840 })
    let (b, _) := Fundamental.targets cfg s' "AAA" h 50000000
    expectEq (b.map (·.limit)) (some 850) "threshold 1 000 · 85 %"
    expectEq (b.map (·.quantity)) (some 1000) "1 % of 100 000 outstanding"
    let s'' := { s' with house := { s'.house with fundamentalBought := ({} : Std.TreeMap Symbol Nat).insert "AAA" 600 } }
    let (b, _) := Fundamental.targets cfg s'' "AAA" h 50000000
    expectEq (b.map (·.quantity)) (some 400) "what is left of today's quota"
    let (_, a) := Fundamental.targets cfg s "AAA" (h.setPosition "AAA" 300) 0
    expectEq (a.map fun t => (t.limit, t.quantity)) (some (1000, 300)) "sells its holdings at book",
  test "§5.8 every house agent can be disabled" do
    let sim ← callWorld ["AAA", "BBB"]
    let ids := sim.s.holders.toList.filterMap fun (id, h) => if h.kind == .house then some id else none
    expectEq ids ["ipo"] "only the founding fund"
    expectEq (budgets sim.events).size 0 "no budgets"]

/-- Rounds with at least one execution, out of the rounds that ran. -/
def tradedRounds (sim : Sim) : Nat × Nat := Id.run do
  let mut byAuction : Std.TreeMap Nat Bool := {}
  for e in sim.events do
    match e.body with
    | .auctionCleared id .call _ _ v _ _ _ => byAuction := byAuction.insert id (v > 0)
    | _ => pure ()
  -- one auction per AG and round: group by round time
  let mut rounds : Std.TreeMap Int Bool := {}
  for e in sim.events do
    match e.body with
    | .auctionCleared id .call _ _ _ _ _ _ =>
      rounds := rounds.insert e.time ((rounds.getD e.time false) || byAuction.getD id false)
    | _ => pure ()
  return (rounds.values.filter id |>.length, rounds.size)

def worldTests : List Test := [
  test "§11 a world with only house agents and 10 idle AGs trades every round of a 30-day season" do
    let syms := ["AAA", "BBB", "CCC", "DDD", "EEE", "FFF", "GGG", "HHH", "III", "JJJ"]
    let mut sim ← callWorld syms (houseConfig 3)
    -- a whole 30-day season of rounds, a day at a time
    for d in [1:31] do
      let k := sim.events.size
      sim ← sim.tick (t0 + hour + d * day + minute)
      let es := sim.events.extract k sim.events.size
      let (traded, total) := tradedRounds { sim with events := es }
      expect (total ≥ 143) s!"day {d}: {total} rounds ran"
      expectEq traded total s!"day {d}: rounds with an execution"
      expectEq (selfTrades es).size 0 s!"day {d}: executions with the same holder on both sides"
    -- the noise traders' cash cycles: their top-ups stay within the season cap
    let cfg : NoiseTradersConfig := {}
    let base := cfg.cashCents + cfg.cashCentsPerCompany * syms.length
    for i in [1:cfg.count + 1] do
      let id := HolderId.noise i
      let funded := sim.s.house.funded.getD id 0
      expect (funded ≤ base + base * cfg.topUpCapBps / 10000) s!"{id}: funded {funded} within the cap"
      let loss : Int := funded - sim.s.houseNav (sim.s.holder id) (t0 + hour + 30 * day + minute)
      expect (loss ≤ funded) s!"{id}: loss {loss} within its budget {funded}",
  test "§11 house losses stay within their budgets in a 30-day season with scripted strategies" do
    let kinds := Sim.Kind.all ++ Sim.Kind.all
    match Sim.runSeason { houseConfig with house := {} } 30 7 kinds with
    | .error e => throw (IO.userError e)
    | .ok r =>
      -- most rounds trade (the strategies' bids are the noise traders' main counterparty)
      expect (r.tradedRounds * 4 ≥ r.rounds * 3) s!"{r.tradedRounds} of {r.rounds} rounds traded"
      for h in r.house do
        let loss : Int := h.funded - h.nav
        expect (h.nav ≥ 0) s!"{h.holder}: NAV {h.nav} ≥ 0"
        expect (loss ≤ h.funded) s!"{h.holder}: loss {loss} within its budget {h.funded}"
      -- the market maker's daily loss limit (200 bps), plus at most one round of fills
      let lim : Int := (({} : MarketMakerConfig).dailyLossLimitBps : Int)
      expect (r.mmWorstDayLossBps ≤ lim + 50)
        s!"the market maker lost at most its daily limit plus one round: {r.mmWorstDayLossBps} bps"
      let total : Int := r.house.foldl (fun a h => a + ((h.funded : Int) - h.nav)) 0
      let budget : Int := r.house.foldl (fun a h => a + (h.funded : Int)) 0
      expect (total ≤ budget) s!"the house lost {total} of {budget}",
  test "§3.14 simulation smoke run: every strategy plays, invariants hold every round, reproducible" do
    let kinds := Sim.Kind.all
    let base : WorldConfig := { houseConfig with house := {} }
    let r1 ← IO.ofExcept ((Sim.runSeason base 3 1 kinds (check := true)).mapError IO.userError)
    let r2 ← IO.ofExcept ((Sim.runSeason base 3 1 kinds).mapError IO.userError)
    expectEq (r1.scores.map (·.2)) (r2.scores.map (·.2)) "the same seed gives the same scores"
    expect (r1.fills > 100) s!"{r1.fills} fills"
    let mixes := Sim.mixes kinds
    expectEq mixes.size (1 + kinds.size + (kinds.size - 1)) "uniform, one against the field, equilibrium"
    -- one against the field: the strategy on AG 0, the others drawn from the rest
    let a := Sim.assignment kinds 20 (.oneAgainstField .momentum) 5
    expect (a[0]! == .momentum && (a.extract 1 20).all (· != .momentum)) "one against the field"
    let e := Sim.assignment kinds 20 (.equilibrium .bondsOnly) 5
    expect (e[0]! == .bondsOnly && (e.extract 1 20).all (· == Sim.equilibriumKind)) "equilibrium",
  test "§3.14 bootstrap intervals contain the mean and shrink with the sample" do
    let xs : Array Float := #[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    let (lo, hi) := Sim.bootstrap xs
    expect (lo < 5.5 && 5.5 < hi) s!"[{lo}, {hi}] contains 5.5"
    let ys := xs ++ xs ++ xs ++ xs
    let (lo', hi') := Sim.bootstrap ys
    expect (hi' - lo' < hi - lo) "a larger sample gives a narrower interval"]

def tests : List Test := unitTests ++ worldTests

end AgoraTests.House
