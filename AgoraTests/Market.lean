import AgoraTests.Harness

/-!
# Market microstructure (docs/design.md §4)

Scenario tests through the engine, and tests of the pure auction functions.
-/

namespace AgoraTests.Market

open Agora

def expectR [BEq α] [Repr α] (actual expected : α) (what : String) : IO Unit :=
  unless actual == expected do
    throw (IO.userError s!"{what}: expected {repr expected}, got {repr actual}")

/-- Events produced since the log had `k` entries. -/
def _root_.AgoraTests.Sim.since (sim : Sim) (k : Nat) : Array Event := sim.events.extract k sim.events.size

def orderOf (sim : Sim) (h : HolderId) (sym : Symbol) : Option Order :=
  (sim.ordersOf h).find? (·.symbol == sym)

/-- `scheduledAt(n)` of the default call world. -/
def roundAt (n : Nat) : Time := t0 + hour + n * 10 * minute

/-- Tick until round `n` has surely cleared. -/
def _root_.AgoraTests.Sim.round (sim : Sim) (n : Nat) : IO Sim := sim.tick (roundAt n + 31000)

/-- A call world with AGs `syms` (agent i founds syms[i-1], owner i), opened. -/
def callWorld (syms : List String) (cfg : WorldConfig := callConfig) : IO Sim := do
  let mut sim ← Sim.create cfg
  let mut i : Nat := 1
  for sym in syms do
    sim ← sim.found (t0 + (i : Int)) i sym
    i := i + 1
  sim.tick (t0 + hour)

def tAt (h m : Nat) (s : Nat := 0) : Time := t0 + h * hour + m * minute + s * 1000

/-- A continuous world: AAA, BBB, CCC, DDD, XXX (agents 1–5). AAA and BBB buy 2 000 XXX each in
the opening auction at 1 000, then the founding fund is frozen (its offers cancelled), so the
market in XXX is between the agents. Returns the state at 08:01. -/
def contWorld (cfg : WorldConfig := continuousConfig) : IO Sim := do
  let mut sim ← Sim.create cfg
  let syms := ["AAA", "BBB", "CCC", "DDD", "XXX"]
  let mut i : Nat := 1
  for sym in syms do
    sim ← sim.found (t0 - hour + (i : Int)) i sym
    i := i + 1
  sim ← sim.tick (t0 + hour)
  sim ← sim.place (t0 + hour) 1 "AAA" "XXX" .buy 2000 (some 1000)
  sim ← sim.place (t0 + hour) 2 "BBB" "XXX" .buy 2000 (some 1000)
  sim ← sim.tick (tAt 8 1)
  expectR (sim.pos "AAA" "XXX") 2000 "AAA bought in the opening auction"
  expectR (sim.pos "BBB" "XXX") 2000 "BBB bought in the opening auction"
  sim ← sim.ok (tAt 8 1) (.admin "adm") (.freeze "ipo" "test")
  expect (sim.s.phaseOf "XXX" == .continuous) "continuous phase at 08:01"
  return sim

/-! ## §4.1 -/

def tickTests : List Test := [
  test "§4.1 tick table and rounding at the boundaries" do
    expectR (tick 9999) 1 "tick 9 999"
    expectR (tick 10000) 5 "tick 10 000"
    expectR (tick 99995) 5 "tick 99 995"
    expectR (tick 100000) 10 "tick 100 000"
    expectR (roundUp 10001) 10005 "roundUp 10 001"
    expectR (roundDown 10001) 10000 "roundDown 10 001"
    expectR (roundDown 9999) 9999 "roundDown 9 999"
    expectR (roundUp 99996) 100000 "roundUp 99 996"
    expectR (roundDown 99999) 99995 "roundDown 99 999"
    expectR (roundDown 100009) 100000 "roundDown 100 009"
    expectR (roundUp 100001) 100010 "roundUp 100 001"
    expectR (roundUp (maxPrice + 3)) maxPrice "roundUp above the maximum"
    expectR (roundDown 0) 1 "roundDown 0"
    expect (validPrice 1 && validPrice 9999 && validPrice 10005 && validPrice maxPrice) "valid prices"
    expect (!validPrice 0 && !validPrice 10003 && !validPrice 99999 && !validPrice 100005 &&
      !validPrice (maxPrice + 10)) "invalid prices",
  test "§4.1 the engine rejects limits off the tick grid" do
    -- P₀ = 10 000, so the collar allows prices with tick 5
    let cfg := { callConfig with economics := { startingCashCents := 1000000000 } }
    let sim ← callWorld ["AAA", "BBB"] cfg
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 1 (some 10001)) .invalidTick
    let _ ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 1 (some 10005)
    pure ()
]

/-! ## §4.2 -/

def orderTests : List Test := [
  test "§4.2 market orders are converted with protection" do
    let cfg := { callConfig with economics := { startingCashCents := 1000000000 },
                                 rules := { marketProtectionBps := 333 } }
    let sim ← callWorld ["AAA", "BBB"] cfg
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 10 none
    let o := (orderOf sim "AAA" "BBB").get!
    -- ⌊10 000 · 10 333 / 10 000⌋ = 10 333, rounded down to the tick: 10 330
    expectR o.limit 10330 "converted buy limit"
    expect (o.type == .market) "type stays market"
    -- ⌈10 000 · 9 667 / 10 000⌉ = 9 667 (tick 1), shown for the founding fund's sell
    let sim ← sim.ok (t0 + hour) (.house "ipo") (placeCmd "ipo" "AAA" .sell 10 none (cid := "m"))
    let o := ((sim.ordersOf "ipo").find? (·.clientOrderId == "m")).get!
    expectR o.limit 9667 "converted sell limit",
  test "§4.2 limitPrice is required for limit and forbidden for market orders" do
    let sim ← callWorld ["AAA", "BBB"]
    let p : PlaceOrder := { holder := "AAA", clientOrderId := "a", symbol := "BBB", side := .buy,
                            type := .limit, quantity := 1 }
    sim.rejects (t0 + hour) (agent 1) (.placeOrder p) .invalidRequest
    sim.rejects (t0 + hour) (agent 1) (.placeOrder { p with type := .market, limitPrice := some 1000 })
      .invalidRequest
    sim.rejects (t0 + hour) (agent 1)
      (.placeOrder { p with clientOrderId := "", limitPrice := some 1000 }) .invalidRequest,
  test "§4.2 quantity range: at least 1, at most maxOrderQty and the issued shares" do
    let sim ← callWorld ["AAA", "BBB"]
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 0 (some 1000)) .quantityOutOfRange
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 100001 (some 1000))
      .quantityOutOfRange
    let cfg := { callConfig with rules := { callConfig.rules with maxOrderQty := 50 } }
    let sim ← callWorld ["AAA", "BBB"] cfg
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 51 (some 1000)) .quantityOutOfRange
    let _ ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 50 (some 1000)
    pure (),
  test "§3.9 rule 5 / §4.2 price collar at its exact edges" do
    let sim ← callWorld ["AAA", "BBB"]
    -- ref 1 000, collar ±50 %: [500, 1 500]
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 1 (some 499)) .priceOutsideCollar
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 1 (some 1501)) .priceOutsideCollar
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 1 (some 500)
    let _ ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 1 (some 1500)
    pure (),
  test "§4.2 reservation: insufficient cash by one cent, insufficient shares" do
    -- the limits let AAA bid for 999 of the 1 000 shares of CCC (rule 2a: 9 999 bps, possible
    -- without a treasury and a markup)
    let cfg := { callConfig with economics := { startingCashCents := 1000000, initialShares := 1000 },
                                 rules := { maxStakeBps := 10000, maxTreasuryBps := 0, maxCrossHoldingBps := 9999,
                                            maxMarkupBps := 0 } }
    let sim ← callWorld ["AAA", "BBB", "CCC"] cfg
    -- 1 share at 1 000 reserves 1 000 + ⌈1⌉ = 1 001
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 1 (some 1000)
    expectR (sim.s.holder "AAA").reservedCash 1001 "reserved for one share"
    -- 999 shares at 999 need 999 · (999 + 1) = 999 000; available is 998 999
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "CCC" .buy 999 (some 999)) .insufficientCash
    let sim ← sim.place (t0 + hour) 1 "AAA" "CCC" .buy 998 (some 999)
    expectR (sim.s.holder "AAA").availableCash 999 "available after the reservations"
    sim.rejects (t0 + hour) (agent 2) (placeCmd "BBB" "AAA" .sell 1 (some 1000)) .insufficientShares,
  test "§4.2 validation reports the first failure" do
    let sim ← callWorld ["AAA", "BBB"]
    -- a bad tick outside the collar: the tick is checked first
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 1 (some 20001)) .invalidTick
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "ZZZ" .buy 0 (some 20001)) .symbolNotListed
    -- a frozen holder with a bad order: the holder is checked first
    let sim ← sim.ok (t0 + hour) (.admin "adm") (.freeze "AAA" "test")
    sim.rejects (t0 + hour) (agent 1) (placeCmd "AAA" "BBB" .buy 0 (some 20001)) .holderFrozen
    -- before the world opens: world_not_open
    let mut sim2 ← Sim.create callConfig
    sim2 ← sim2.found t0 1 "AAA"
    sim2 ← sim2.found t0 2 "BBB"
    sim2.rejects t0 (agent 1) (placeCmd "AAA" "BBB" .buy 0 (some 20001)) .worldNotOpen,
  test "§4.2 day orders expire at the world-day boundary" do
    let sim ← callWorld ["AAA", "BBB"]
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 10 (some 900) (tif := .day)
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 10 (some 910)
    let sim ← sim.tick (t0 + day - 1)
    expectR (sim.ordersOf "AAA").length 2 "both open before the boundary"
    let k := sim.events.size
    let sim ← sim.tick (t0 + day)
    expect ((cancels (sim.since k)).any (·.2 == .expired)) "a day order expired"
    expectR (sim.ordersOf "AAA").length 1 "the gtc order stays"
    expectR (sim.s.holder "AAA").reservedCash (10 * 911) "reservation of the gtc order only",
  test "§4.2 ioc orders in call mode expire right after their auction" do
    let sim ← callWorld ["AAA", "BBB"]
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 10 (some 900) (tif := .ioc)
    let sim ← sim.place (t0 + hour) 2 "BBB" "AAA" .buy 10 (some 1000) (tif := .ioc)
    let sim ← sim.round 1
    expectR (sim.ordersOf "AAA").length 0 "unfilled ioc expired"
    expectR (sim.pos "BBB" "AAA") 10 "filled ioc"
    expectR (sim.s.holder "AAA").reservedCash 0 "reservation released",
  test "§4.2 cancel releases the reservation; a partly filled order can be cancelled" do
    let sim ← callWorld ["AAA", "BBB"]
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 100 (some 990)
    let o := (orderOf sim "AAA" "BBB").get!
    let sim ← sim.ok (t0 + hour + minute) (agent 1) (.cancelOrder "AAA" o.id)
    expectR (sim.s.holder "AAA").reservedCash 0 "released after cancel"
    -- the founding fund offers 10 000; a bid for 15 000 is filled in part
    let sim ← sim.place (t0 + hour + minute) 1 "AAA" "BBB" .buy 15000 (some 1000)
    let sim ← sim.round 1
    let o := (orderOf sim "AAA" "BBB").get!
    expectR o.filled 10000 "partly filled"
    expectR (sim.s.holder "AAA").reservedCash (5000 * 1001) "reservation of the rest"
    let k := sim.events.size
    let sim ← sim.ok (roundAt 1 + minute) (agent 1) (.cancelOrder "AAA" o.id)
    expect ((cancels (sim.since k)).any (·.2 == .user)) "cancelled"
    expectR (sim.s.holder "AAA").reservedCash 0 "released"
    expectR (sim.pos "AAA" "BBB") 10000 "the fills stay"
    sim.rejects (roundAt 1 + minute) (agent 1) (.cancelOrder "AAA" o.id) .orderNotOpen
]

/-! ## §4.3 -/

def refTests : List Test := [
  test "§4.3 band formula" do
    expectR (Band.around 1000 1000) ⟨900, 1100⟩ "±10 % around 1 000"
    expectR (Band.around 1234 1000) ⟨1111, 1357⟩ "±10 % around 1 234"
    expectR (Band.around 99995 1000) ⟨90000, 109990⟩ "±10 % around 99 995",
  test "§4.3 reference price is P₀, then the last execution; buys above the band clear at its edge" do
    let sim ← callWorld ["AAA", "BBB"]
    expectR (sim.s.instrument? "BBB").get!.refPrice 1000 "P₀"
    -- demand 20 000 at 1 500 (above the band [900, 1 100]) against the fund's 10 000 at 1 000:
    -- demand surplus on [1 000, 1 100], so the highest price of the band
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 20000 (some 1500)
    let k := sim.events.size
    let sim ← sim.round 1
    let a := (auctions (sim.since k)).filter (·.2.1 == "BBB")
    expect (a.any (·.2.2.1 == some 1100)) "cleared at 1 100"
    expectR (sim.pos "AAA" "BBB") 10000 "AAA bought the offer"
    expectR (sim.s.instrument? "BBB").get!.refPrice 1100 "new reference price"
]

/-! ## §4.4 -/

def ao (id limit qty : Nat) : Auction.AOrder := { id, limit, qty }

def exampleBuys : Array Auction.AOrder :=
  #[ao 1 1020 100, ao 2 1010 200, ao 3 1000 300, ao 4 990 100]
def exampleSells : Array Auction.AOrder :=
  #[ao 5 980 150, ao 6 1000 150, ao 7 1010 200, ao 8 1030 100]

/-- A random book of up to 10 orders with limits in `base ± spread`. -/
def randomBook (g : Prng) (base : Nat) (spread : Nat) :
    Array Auction.AOrder × Array Auction.AOrder × Prng := Id.run do
  let mut g := g
  let mut buys := #[]
  let mut sells := #[]
  let (nb, g1) := g.below 6
  let (ns, g2) := g1.below 6
  g := g2
  for i in [0:nb + ns] do
    let (d, g3) := g.below (2 * spread + 1)
    let (q, g4) := g3.below 50
    let (qq, g5) := g4.below 4
    g := g5
    let q := if qq == 0 then q + 1 else (q % 5) * 10 + 10
    let p := roundDown (base + d - spread)
    if i < nb then buys := buys.push (ao i p q) else sells := sells.push (ao i p q)
  return (buys, sells, g)

def auctionTests : List Test := [
  test "§4.4 worked example: 1 001, volume 300" do
    let b : Band := ⟨900, 1100⟩
    expectR (Auction.clearingPrice exampleBuys exampleSells b 1000) (some ⟨1001, 300⟩) "optimised"
    expectR (Auction.clearingPriceBrute exampleBuys exampleSells b 1000) (some ⟨1001, 300⟩)
      "brute force"
    expectR (Auction.demand exampleBuys 1005) 300 "D(1 005)"
    expectR (Auction.supply exampleSells 1010) 500 "Σ(1 010)",
  test "§4.4 worked example through the engine" do
    -- XAG is traded by four buyers and four sellers, all of different owners
    let mut sim ← callWorld ["XAG", "BAA", "BAB", "BAC", "BAD", "SAA", "SAB", "SAC", "SAD"]
    let sellers : List (Nat × String × Nat × Nat) :=
      [(6, "SAA", 150, 980), (7, "SAB", 150, 1000), (8, "SAC", 200, 1010), (9, "SAD", 100, 1030)]
    for (n, h, q, _) in sellers do
      sim ← sim.place (t0 + hour) n h "XAG" .buy q (some 1000)
    sim ← sim.round 1
    sim ← sim.ok (roundAt 1 + minute) (.admin "adm") (.freeze "ipo" "test")
    expectR (sim.s.instrument? "XAG").get!.refPrice 1000 "ref 1 000"
    let buyers : List (Nat × String × Nat × Nat) :=
      [(2, "BAA", 100, 1020), (3, "BAB", 200, 1010), (4, "BAC", 300, 1000), (5, "BAD", 100, 990)]
    for (n, h, q, l) in buyers do
      sim ← sim.place (roundAt 1 + minute) n h "XAG" .buy q (some l)
    for (n, h, q, l) in sellers do
      sim ← sim.place (roundAt 1 + minute) n h "XAG" .sell q (some l)
    let k := sim.events.size
    sim ← sim.round 2
    let es := sim.since k
    expect ((auctions es).any (fun a => a.2.1 == "XAG" && a.2.2.1 == some 1001 && a.2.2.2 == 300))
      "cleared at 1 001 with volume 300"
    let fs := (fills es).filter (·.2.2.2.1 == 1001)
    let qtyOf (h : String) := (fs.filter (·.2.1 == h)).foldl (fun a f => a + f.2.2.2.2.1) 0
    expectR (qtyOf "BAA") 100 "b1"
    expectR (qtyOf "BAB") 200 "b2"
    expectR (qtyOf "BAC") 0 "b3"
    expectR (qtyOf "SAA") 150 "s1"
    expectR (qtyOf "SAB") 150 "s2"
    expectR (qtyOf "SAC") 0 "s3",
  test "§4.4 optimised clearing equals the definition on random books" do
    let mut g := Prng.ofWords 42 1 2 3
    let mut n := 0
    for i in [0:3000] do
      let base := if i % 3 == 0 then 10000 else if i % 3 == 1 then 100000 else 1000
      let (buys, sells, g1) := randomBook g base 40
      let (rd, g2) := g1.below 41
      let (bsel, g3) := g2.below 3
      g := g3
      let ref := roundDown (base + rd - 20)
      let band? := if bsel == 0 then Auction.openingBand buys sells
        else some (Band.around ref (if bsel == 1 then 30 else 1000))
      if let some band := band? then
        let a := Auction.clearingPrice buys sells band ref
        let b := Auction.clearingPriceBrute buys sells band ref
        unless a == b do
          throw (IO.userError
            s!"mismatch: {repr buys} {repr sells} {repr band} ref {ref}: {repr a} vs {repr b}")
        if a.isSome then n := n + 1
    expect (n > 1000) s!"too few books clear: {n}",
  test "§4.4 market pressure and the reference tie-break" do
    let b : Band := ⟨900, 1100⟩
    expectR (Auction.clearingPrice #[ao 1 1050 100] #[ao 2 1000 50] b 1000) (some ⟨1050, 50⟩)
      "demand surplus: highest price"
    expectR (Auction.clearingPrice #[ao 1 1050 50] #[ao 2 1000 100] b 1000) (some ⟨1000, 50⟩)
      "supply surplus: lowest price"
    expectR (Auction.clearingPrice #[ao 1 1010 100] #[ao 2 990 100] b 1000) (some ⟨1000, 100⟩)
      "no surplus: the reference"
    expectR (Auction.clearingPrice #[ao 1 1010 100] #[ao 2 990 100] b 1050) (some ⟨1010, 100⟩)
      "no surplus: closest to the reference"
    let segs : Array Auction.Segment := #[⟨990, 995, 100, 0⟩, ⟨1005, 1010, 100, 0⟩]
    expectR (Auction.choose segs 1000) (some ⟨1005, 100⟩) "equally close: the higher"
    expectR (Auction.clearingPrice #[ao 1 950 100] #[ao 2 1000 100] b 1000) none "no crossing"
]

/-! ## §4.5 -/

def allocTests : List Test := [
  test "§4.5 pro-rata example: 124, 50, 25" do
    let (xs, _) := Auction.allocate true #[ao 1 1000 250, ao 2 1000 100, ao 3 1000 50] 199
      (Prng.ofWords 1 2 3 4)
    expectR (xs.map (·.a)) [124, 50, 25] "allocation",
  test "§4.5 complete levels first, nothing after the marginal level" do
    let (xs, _) := Auction.allocate true
      #[ao 1 1020 100, ao 2 1010 200, ao 3 1000 300, ao 4 1000 100, ao 5 990 50] 350
      (Prng.ofWords 1 2 3 4)
    let get (id : Nat) := ((xs.find? (·.id == id)).map (·.a)).getD 0
    expectR (get 1) 100 "level 1"
    expectR (get 2) 200 "level 2"
    expectR (get 3 + get 4) 50 "marginal level"
    expect (get 3 == 37 || get 3 == 38) "pro rata 3 : 1"
    expectR (get 5) 0 "after the marginal level"
    let (ys, _) := Auction.allocate false #[ao 1 900 100, ao 2 950 100] 100 (Prng.ofWords 1 2 3 4)
    expectR (ys.map (fun x => (x.id, x.a))) [(1, 100), (2, 0)] "sells: lowest limit first",
  test "§4.5 equal remainders are broken by the PRNG" do
    let mut seen : List (List Nat) := []
    for s in [0:30] do
      let (xs, _) := Auction.allocate true #[ao 1 1000 1, ao 2 1000 1, ao 3 1000 1] 2
        (Prng.ofSeed (seedOf (s + 1))).get!
      expectR (xs.map (·.a)).sum 2 "allocates 2"
      let winners := (xs.filter (·.a == 1)).map (·.id)
      if !seen.contains winners then seen := winners :: seen
    expect (seen.length ≥ 2) s!"the tie-break varies with the PRNG: {seen}",
  test "§4.5 allocations sum to V and never exceed an order (random books)" do
    let mut g := Prng.ofWords 7 7 7 7
    for _ in [0:2000] do
      let (buys, sells, g1) := randomBook g 1000 15
      g := g1
      let some r := Auction.clearingPrice buys sells ⟨900, 1100⟩ 1000 | continue
      for isBuy in [true, false] do
        let ex := Auction.executable isBuy (if isBuy then buys else sells) r.price
        let (xs, g2) := Auction.allocate isBuy ex r.volume g
        g := g2
        expectR (xs.map (·.a)).sum r.volume "allocated volume"
        expect (xs.all fun x => x.a ≤ x.q) "within the order quantity"
        expectR xs.length ex.size "every executable order listed"
        expectR (Auction.greedyTopUp isBuy ex r.volume) 0 "no top-up after the pro-rata steps"
        let allocs := (xs.map fun x => (x.id, x.a)).toArray
        match Invariants.checkAllocation isBuy "X" ex r.volume allocs with
        | .ok () => pure ()
        | .error e => throw (IO.userError s!"the independent §4.5 check disagrees: {e}"),
  test "§4.5/§5.7 the independent allocation check rejects what §4.5 does not allow" do
    let ex := #[ao 1 1000 250, ao 2 1000 100, ao 3 1000 50]
    let chk (as : List Nat) := Invariants.checkAllocation true "X" ex 199
      ((as.zip [1, 2, 3]).map fun (a, i) => (i, a)).toArray
    expect (chk [124, 50, 25] matches .ok ()) "the §4.5 example passes"
    expect (chk [125, 49, 25] matches .error _) "not pro rata"
    expect (chk [125, 50, 24] matches .error _) "leftover share to a smaller remainder"
    expect (chk [124, 51, 24] matches .error _) "two leftover shares to one order"
    let ex2 := #[ao 1 1010 100, ao 2 1000 300]
    let chk2 (a b : Nat) := Invariants.checkAllocation true "X" ex2 150 #[(1, a), (2, b)]
    expect (chk2 100 50 matches .ok ()) "complete level first"
    expect (chk2 90 60 matches .error _) "a complete level must be filled"
    -- more volume than the orders hold: the greedy step cannot hide it
    expect (Auction.greedyTopUp true ex2 500 > 0) "a top-up is visible",
  test "§5.7 checkStep recomputes the band and executability of auction allocations" do
    let sim ← callWorld ["AAA", "BBB", "CCC", "DDD"]
    let sim ← sim.place (t0 + hour + minute) 3 "CCC" "AAA" .buy 100 (some 1000)
    let sim ← sim.place (t0 + hour + minute) 4 "DDD" "AAA" .buy 100 (some 900)
    let dddOrder := (orderOf sim "DDD" "AAA").get!.id
    let some (es, s') := (step sim.s { time := roundAt 1 + 31000, actor := .system, command := .tick }).toOption
      | throw (IO.userError "the tick was rejected")
    let chk (es : Array Event) := Invariants.checkStep sim.s es s' WorldState.encode
    expect (chk es matches .ok ()) "the real step passes"
    let tamper (f : EventBody → EventBody) : Array Event := es.map fun e => { e with body := f e.body }
    let wide := tamper fun
      | .auctionCleared i k sym p v b c a => .auctionCleared i k sym p v { b with lo := b.lo - 10 } c a
      | b => b
    expect (chk wide matches .error _) "a band other than the prescribed one"
    let wrong := tamper fun
      | .auctionCleared i k "AAA" p v b c a =>
        .auctionCleared i k "AAA" p v b c (a.map fun (id, q) => if q == 100 && id != dddOrder then
          (if ((sim.s.order? id).map (·.side)) == some .buy then (dddOrder, q) else (id, q)) else (id, q))
      | b => b
    expect (wrong != es) "the tampered log differs"
    expect (chk wrong matches .error _) "an allocation to an order not executable at the price"
]

/-! ## §4.6 -/

def scheduleTests : List Test := [
  test "§4.6 rounds at startsAt + n·interval, cleared within the random end" do
    let mut sim ← callWorld ["AAA", "BBB"]
    expectR sim.s.schedule.nextPhaseAt (roundAt 1) "round 1 scheduled"
    for n in [1:6] do
      sim ← sim.place (roundAt (n - 1) + minute) 1 "AAA" "BBB" .buy 1 (some 1000)
      let k := sim.events.size
      sim ← sim.round n
      let es := sim.since k
      let sched := es.filterMap fun e => match e.body with
        | .auctionScheduled .call none sAt clearAt => some (e.time, sAt, clearAt)
        | _ => none
      expectR sched.size 1 "one draw per round"
      let (et, sAt, clearAt) := sched[0]!
      expectR sAt (roundAt n) "scheduledAt"
      expectR et (roundAt n) "drawn at scheduledAt"
      expect (sAt ≤ clearAt && clearAt ≤ sAt + 30000) "random end within 30 s"
      for e in es do
        if e.body matches .auctionCleared .. then
          expectR e.time clearAt "cleared at the drawn time"
      expectR sim.s.schedule.nextPhaseAt (roundAt (n + 1)) "next round",
  test "§4.6 cancel lock from scheduledAt − cancelLockSeconds until cleared" do
    let sim ← callWorld ["AAA", "BBB"]
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 1 (some 900)
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 1 (some 901)
    let o1 := (sim.ordersOf "AAA")[0]!
    let o2 := (sim.ordersOf "AAA")[1]!
    let sim ← sim.ok (roundAt 1 - 60001) (agent 1) (.cancelOrder "AAA" o1.id)
    sim.rejects (roundAt 1 - 60000) (agent 1) (.cancelOrder "AAA" o2.id) .cancelLocked
    sim.rejects (roundAt 1 - 60000) (agent 1) (.cancelAll "AAA" none) .cancelLocked
    -- new orders are accepted during the lock
    let sim ← sim.place (roundAt 1 - 1000) 1 "AAA" "BBB" .buy 1 (some 902)
    let sim ← sim.tick (roundAt 1)
    if let some c := sim.s.schedule.clearAt then
      if c > roundAt 1 then
        sim.rejects (roundAt 1) (agent 1) (.cancelOrder "AAA" o2.id) .cancelLocked
    let sim ← sim.round 1
    let _ ← sim.ok (roundAt 1 + 31000) (agent 1) (.cancelOrder "AAA" o2.id)
    pure (),
  test "§4.6 all instruments clear in one step, in ascending symbol order" do
    let sim ← callWorld ["BBB", "AAA", "CCC"]
    let sim ← sim.place (t0 + hour) 1 "BBB" "CCC" .buy 10 (some 1000)
    let sim ← sim.place (t0 + hour) 3 "CCC" "AAA" .buy 10 (some 1000)
    let sim ← sim.place (t0 + hour) 2 "AAA" "BBB" .buy 10 (some 1000)
    let k := sim.events.size
    let sim ← sim.round 1
    let syms := (auctions (sim.since k)).map (·.2.1)
    expectR syms.toList ["AAA", "BBB", "CCC"] "clearing order",
  test "§4.6 the indicative price is what the auction clears at" do
    let sim ← callWorld ["AAA", "BBB", "CCC"]
    let sim ← sim.place (t0 + hour) 1 "AAA" "CCC" .buy 300 (some 1080)
    let sim ← sim.place (t0 + hour) 2 "BBB" "CCC" .buy 20000 (some 1040)
    let some ind := MarketData.indicative sim.s "CCC" | throw (IO.userError "no indicative price")
    let k := sim.events.size
    let sim ← sim.round 1
    let a := (auctions (sim.since k)).find? (·.2.1 == "CCC")
    expectR (a.map (·.2.2.1)) (some (some ind.price)) "price"
    expectR (a.map (·.2.2.2)) (some ind.volume) "volume"
    expectR ind.price 1040 "demand surplus up to 1 040"
]

/-! ## §4.7 -/

def continuousTests : List Test := [
  test "§4.7.1 trading-day phases" do
    let mut sim ← Sim.create continuousConfig
    sim ← sim.found (t0 - hour) 1 "AAA"
    sim ← sim.tick t0
    expect (sim.s.phaseOf "AAA" == .closed) "closed at midnight"
    expectR sim.s.schedule.nextPhaseAt (tAt 7 50) "opening auction at 07:50"
    sim ← sim.tick (tAt 7 50)
    expect (sim.s.phaseOf "AAA" == .openingAuction) "opening auction"
    expectR sim.s.schedule.nextPhaseAt (tAt 8 0) "opening at 08:00"
    sim ← sim.tick (tAt 8 0 31)
    expect (sim.s.phaseOf "AAA" == .continuous) "continuous"
    expectR sim.s.schedule.nextPhaseAt (tAt 19 55) "closing auction at 19:55"
    sim ← sim.tick (tAt 19 55)
    expect (sim.s.phaseOf "AAA" == .closingAuction) "closing auction"
    sim ← sim.tick (tAt 20 0 31)
    expect (sim.s.phaseOf "AAA" == .closed) "closed after the close"
    expectR sim.s.schedule.nextPhaseAt (t0 + day + 7 * hour + 50 * minute) "next opening"
    expect ((sim.s.nextDeadline).isSome) "a next deadline",
  test "§4.7.1 opening auction without band; outside the static band it becomes a volatility auction" do
    let sim ← contWorld
    -- the day-1 opening auction cleared at 1 000 with candidates between the limits
    let op := sim.events.filterMap fun e => match e.body with
      | .auctionCleared _ .opening "XXX" p v b _ _ => some (p, v, b)
      | _ => none
    expectR op.size 1 "one opening auction"
    expectR op[0]!.1 (some 1000) "opening price"
    expectR op[0]!.2.2 ⟨1000, 1000⟩ "candidates between the lowest and the highest limit"
    -- day 2: AAA offers at 1 200, BBB bids 1 250; previous close is P₀ (no closing trade)
    let mut sim ← sim.tick (t0 + day + hour)
    sim ← sim.place (t0 + day + hour) 1 "AAA" "XXX" .sell 100 (some 1200)
    sim ← sim.place (t0 + day + hour) 2 "BBB" "XXX" .buy 100 (some 1250)
    let k := sim.events.size
    sim ← sim.tick (t0 + day + 8 * hour + 31000)
    let es := sim.since k
    expect ((auctions es).any fun a => a.1 == .opening && a.2.1 == "XXX" && a.2.2.1 == none)
      "nothing executes in the opening auction"
    expect (sim.s.phaseOf "XXX" == .volatilityAuction) "extended as a volatility auction"
    let va := (sim.s.instrument? "XXX").get!.volatility.get!
    expectR va.band ⟨800, 1200⟩ "band twice staticBandBps around the previous close"
    sim ← sim.tick (t0 + day + 8 * hour + 3 * minute)
    expect (sim.s.phaseOf "XXX" == .continuous) "continuous after the volatility auction"
    expectR (sim.s.instrument? "XXX").get!.staticRef 1200 "new static reference"
    expectR (sim.pos "BBB" "XXX") 2100 "BBB bought at 1 200"
    -- the closing auction sets the closing price
    sim ← sim.place (t0 + day + 19 * hour + 56 * minute) 1 "AAA" "XXX" .sell 50 (some 1200)
    sim ← sim.place (t0 + day + 19 * hour + 56 * minute) 3 "CCC" "XXX" .buy 50 (some 1200)
    sim ← sim.tick (t0 + day + 20 * hour + minute)
    expectR (sim.s.instrument? "XXX").get!.closePrice (some 1200) "closing price",
  test "§4.7.2 price-time priority at the resting price; ioc and gtc remainders" do
    let mut sim ← contWorld
    let t := tAt 9 0
    sim ← sim.place t 1 "AAA" "XXX" .sell 100 (some 1005)
    sim ← sim.place (t + 10000) 2 "BBB" "XXX" .sell 100 (some 1005)
    sim ← sim.place (t + 20000) 1 "AAA" "XXX" .sell 100 (some 1008)
    let k := sim.events.size
    sim ← sim.place (t + 30000) 3 "CCC" "XXX" .buy 150 (some 1010) (tif := .ioc)
    sim ← sim.tick (t + 31000)
    expectR (trades (sim.since k)).toList [("XXX", 1005, 100), ("XXX", 1005, 50)]
      "earliest first, at the resting price"
    expectR (sim.pos "CCC" "XXX") 150 "CCC bought 150"
    let k := sim.events.size
    sim ← sim.place (t + 40000) 4 "DDD" "XXX" .buy 300 (some 1008) (tif := .ioc)
    sim ← sim.tick (t + 41000)
    let es := sim.since k
    expectR (trades es).toList [("XXX", 1005, 50), ("XXX", 1008, 100)] "best price first"
    expect ((cancels es).any (·.2 == .ioc)) "ioc remainder cancelled"
    expectR (sim.ordersOf "DDD").length 0 "nothing rests"
    sim ← sim.place (t + 50000) 4 "DDD" "XXX" .buy 10 (some 1001)
    sim ← sim.tick (t + 51000)
    expectR ((orderOf sim "DDD" "XXX").map (·.status)) (some .open) "a gtc remainder rests"
    expectR (MarketData.book sim.s "XXX").bids.size 1 "in the book",
  test "§4.7.3 self-trade prevention at owner level (public world)" do
    let mut sim ← contWorld
    sim ← sim.found (tAt 8 2) 6 "SAM" (owner := 6)
    sim ← sim.found (tAt 8 2) 7 "SAN" (owner := 6)
    let s := sim.s
    let mk (id : Nat) (h : String) (side : Side) : Order :=
      { id, clientOrderId := s!"stp{id}", holder := h, symbol := "XXX", side, type := .limit,
        limit := 1000, quantity := 10, tif := .gtc, acceptedAt := s.time, effectiveAt := s.time,
        seq := 9000 + id, feeBps := 10, status := .open,
        reservedCash := if side == .buy then 10 * 1001 else 0 }
    let s := s.apply { seq := s.seq + 1, time := s.time, body := .orderAccepted (mk 9001 "SAM" .sell) }
    let s := s.apply { seq := s.seq + 1, time := s.time, body := .orderAccepted (mk 9002 "SAN" .buy) }
    let plan := planMatch s (s.order? 9002).get!
    expect (plan.toList.head? == some (.selfTrade 9001)) s!"same owner: {repr plan}"
    let s := s.apply { seq := s.seq + 1, time := s.time, body := .orderAccepted (mk 9003 "CCC" .buy) }
    let plan := planMatch s (s.order? 9003).get!
    expect (plan.toList.head? == some (.trade 9001 1000 10)) s!"different owners: {repr plan}",
  test "§4.7.3 sandbox with sameOwnerTrading: AGs of one owner trade with each other" do
    let cfg := { continuousConfig with kind := .sandbox, sandbox := some {} }
    let mut sim ← Sim.create cfg
    sim ← sim.found (t0 - hour) 1 "AAA" (owner := 1)
    sim ← sim.found (t0 - hour) 2 "BBB" (owner := 1)
    sim ← sim.found (t0 - hour) 3 "XXX"
    sim ← sim.tick (t0 + hour)
    sim ← sim.place (t0 + hour) 1 "AAA" "XXX" .buy 500 (some 1000) (owner := 1)
    sim ← sim.tick (tAt 8 1)
    sim ← sim.ok (tAt 8 1) (.admin "adm") (.freeze "ipo" "test")
    sim ← sim.place (tAt 9 0) 1 "AAA" "XXX" .sell 100 (some 1000) (owner := 1)
    let k := sim.events.size
    sim ← sim.place (tAt 9 1) 2 "BBB" "XXX" .buy 100 (some 1000) (owner := 1)
    sim ← sim.tick (tAt 9 2)
    expectR (trades (sim.since k)).toList [("XXX", 1000, 100)] "same-owner trade"
    expectR (sim.pos "BBB" "XXX") 100 "BBB holds XXX"
    -- one holder still cannot be on both sides
    sim ← sim.place (tAt 9 3) 2 "BBB" "XXX" .buy 10 (some 900) (owner := 1)
    sim.rejects (tAt 9 4) (agent 2 1) (placeCmd "BBB" "XXX" .sell 10 (some 1100) (cid := "y"))
      .twoSidedOrders,
  test "§4.7.4 speed bump: effectiveAt within the bump, pending orders are invisible" do
    let mut sim ← contWorld
    let t := tAt 9 0
    sim ← sim.place t 1 "AAA" "XXX" .sell 10 (some 1000)
    sim ← sim.place t 3 "CCC" "XXX" .buy 10 (some 1000)
    let a := (orderOf sim "AAA" "XXX").get!
    let c := (orderOf sim "CCC" "XXX").get!
    for o in [a, c] do
      expect (o.status == .pending) "pending"
      expect (t + 100 ≤ o.effectiveAt && o.effectiveAt ≤ t + 500) s!"effectiveAt {o.effectiveAt - t}"
    let bk := MarketData.book sim.s "XXX"
    expect (bk.bids.isEmpty && bk.asks.isEmpty) "pending orders are not in the book"
    expectR (sim.pos "CCC" "XXX") 0 "no match yet"
    sim ← sim.tick (t + 1000)
    expectR (sim.pos "CCC" "XXX") 10 "matched after both took effect",
  test "§4.7.4 commands of one owner take effect in acceptance order, across its AGs" do
    let mut sim ← contWorld
    sim ← sim.found (tAt 8 2) 6 "SAM" (owner := 6)
    sim ← sim.found (tAt 8 2) 7 "SAN" (owner := 6)
    let t := tAt 9 0
    let mut lastEff : Time := 0
    for i in [0:9] do
      let (n, h) := if i % 2 == 0 then (6, "SAM") else (7, "SAN")
      sim ← sim.place (t + i) n h "XXX" .buy 1 (some (900 + i)) (owner := 6)
      let o := ((sim.ordersOf h).filter (·.limit == 900 + i)).head!
      expect (o.effectiveAt ≥ lastEff) s!"order {i} takes effect after the previous one"
      lastEff := o.effectiveAt,
  test "§4.7.4 a cancel whose order filled first does nothing" do
    let cfg := { continuousConfig with
      matching := { mode := .continuous, continuous := { speedBumpMinMs := 100, speedBumpMaxMs := 100 } } }
    let mut sim ← contWorld cfg
    let t := tAt 9 0
    sim ← sim.place t 1 "AAA" "XXX" .sell 100 (some 1000)
    sim ← sim.tick (t + 1000)
    let o := (orderOf sim "AAA" "XXX").get!
    sim ← sim.place (t + 2000) 3 "CCC" "XXX" .buy 100 (some 1000)
    let k := sim.events.size
    sim ← sim.ok (t + 2001) (agent 1) (.cancelOrder "AAA" o.id)
    expect ((sim.since k).any (·.body matches .cancelRequested ..)) "cancel requested"
    sim ← sim.tick (t + 3000)
    let es := sim.since k
    expectR (trades es).toList [("XXX", 1000, 100)] "the order filled"
    expect (!(cancels es).any (·.1 == o.id)) "the cancel did nothing",
  test "§4.7.5 dynamic band: interruption, trades before it stand, volatility auction" do
    let mut sim ← contWorld
    let t := tAt 9 0
    sim ← sim.place t 1 "AAA" "XXX" .sell 50 (some 1010)
    sim ← sim.place t 2 "BBB" "XXX" .sell 100 (some 1050)
    sim ← sim.tick (t + 1000)
    let k := sim.events.size
    sim ← sim.place (t + 2000) 3 "CCC" "XXX" .buy 150 (some 1050) (tif := .ioc)
    sim ← sim.tick (t + 3000)
    let es := sim.since k
    -- 1 010 lies within ±3 % of 1 000; 1 050 lies outside ±3 % of 1 010
    expectR (trades es).toList [("XXX", 1010, 50)] "the trade before the interruption stands"
    expect (es.any (·.body matches .volatilityInterruption "XXX" 1050 _)) "interruption at 1 050"
    expect ((cancels es).any (·.2 == .ioc)) "ioc remainder cancelled"
    expect (sim.s.phaseOf "XXX" == .volatilityAuction) "volatility auction"
    let va := (sim.s.instrument? "XXX").get!.volatility.get!
    expectR va.band ⟨800, 1200⟩ "twice the static band around the static reference"
    expectR (va.scheduledAt - va.startedAt) 120000 "volatilityAuctionSeconds"
    -- a gtc bid joins the auction; it clears at 1 050
    sim ← sim.place (t + 10000) 4 "DDD" "XXX" .buy 100 (some 1050)
    let k := sim.events.size
    sim ← sim.tick (t + 4 * minute)
    expect ((auctions (sim.since k)).any fun a =>
      a.1 == .volatility && a.2.2.1 == some 1050 && a.2.2.2 == 100) "cleared at 1 050"
    expectR (sim.s.instrument? "XXX").get!.staticRef 1050 "new static reference"
    expect (sim.s.phaseOf "XXX" == .continuous) "continuous again",
  test "§4.7.5 static band interruption; a gtc remainder rests" do
    let cfg := { continuousConfig with
      matching := { mode := .continuous, continuous := { dynamicBandBps := 3000 } } }
    let mut sim ← contWorld cfg
    let t := tAt 9 0
    sim ← sim.place t 1 "AAA" "XXX" .sell 100 (some 1150)
    sim ← sim.tick (t + 1000)
    let k := sim.events.size
    sim ← sim.place (t + 2000) 3 "CCC" "XXX" .buy 100 (some 1150)
    sim ← sim.tick (t + 3000)
    expectR (trades (sim.since k)).size 0 "no trade outside the static band"
    expect (sim.s.phaseOf "XXX" == .volatilityAuction) "volatility auction"
    expectR ((orderOf sim "CCC" "XXX").map (·.status)) (some .open) "the remainder rests"
]

/-! ## §4.8 -/

def settlementTests : List Test := [
  test "§4.8 settlement: buyer, seller and bank amounts; reservation released at the limit" do
    let sim ← callWorld ["AAA", "BBB"]
    let ipo0 := sim.cash "ipo"
    let bank0 := sim.cash "bank"
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 100 (some 1050)
    expectR (sim.s.holder "AAA").reservedCash (100 * (1050 + 2)) "reservation at the limit"
    let k := sim.events.size
    let sim ← sim.round 1
    let rel := (sim.since k).filterMap fun e => match e.body with
      | .fill _ "AAA" _ _ p q f _ r => some (p, q, f, r)
      | _ => none
    -- supply surplus: clears at 1 000; notional 100 000, fee ⌈100⌉ = 100 on each side
    expectR rel.toList [(1000, 100, 100, 105200)] "buyer fill; reservation for 100 shares released"
    expectR (sim.cash "AAA") (100000000 - 100100) "buyer cash"
    expectR (sim.s.holder "AAA").reservedCash 0 "no reservation left"
    expectR (sim.cash "ipo" - ipo0) 99900 "seller cash"
    expectR (sim.cash "bank" - bank0) 200 "bank: both fees"
    expectR (sim.pos "AAA" "BBB") 100 "position",
  test "§3.8 fees are per fill and rounded up" do
    let sim ← callWorld ["AAA", "BBB"]
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 3 (some 1000)
    let k := sim.events.size
    let sim ← sim.round 1
    -- ⌈3 000 · 10 / 10 000⌉ = 3, on each side
    let fs := fills (sim.since k)
    expectR fs.size 2 "two fills"
    expect (fs.all fun f => f.2.2.2.2.2.1 == 3) "fee 3"
    expectR (fee 10 999) 1 "⌈0.999⌉ = 1"
    expectR (fee 10 0) 0 "no fee on nothing",
  test "§3.8 issue fee on sales of own treasury shares" do
    let sim ← callWorld ["AAA", "BBB", "CCC"]
    -- AAA buys back 1 000 of its own shares from the founding fund
    let sim ← sim.place (t0 + hour) 1 "AAA" "AAA" .buy 1000 (some 1000)
    let sim ← sim.round 1
    expectR (sim.s.treasury "AAA") 1000 "treasury shares"
    let cash0 := sim.cash "AAA"
    -- AAA sells 500 at 990, CCC bids 1 000: U = 0 on [990, 999], closest to 1 000 is 999
    let sim ← sim.place (roundAt 1 + minute) 1 "AAA" "AAA" .sell 500 (some 990)
    let sim ← sim.place (roundAt 1 + minute) 3 "CCC" "AAA" .buy 500 (some 1000)
    let k := sim.events.size
    let sim ← sim.round 2
    let f := (sim.since k).filterMap fun e => match e.body with
      | .fill _ "AAA" _ .sell p q fe i _ => some (p, q, fe, i)
      | _ => none
    -- notional 499 500: fee ⌈499.5⌉ = 500, issue fee ⌈4 995⌉ = 4 995
    expectR f.toList [(999, 500, 500, 4995)] "treasury sale fill"
    expectR (sim.cash "AAA" - cash0) (499500 - 5495) "seller cash"
]

/-! ## §4.9 -/

def dataTests : List Test := [
  test "§4.9 aggregated book: levels, quantities, counts, depth" do
    let sim ← callWorld ["AAA", "BBB", "CCC", "DDD"]
    let sim ← sim.place (t0 + hour) 1 "AAA" "DDD" .buy 100 (some 990)
    let sim ← sim.place (t0 + hour) 2 "BBB" "DDD" .buy 50 (some 990)
    let sim ← sim.place (t0 + hour) 3 "CCC" "DDD" .buy 30 (some 980)
    let bk := MarketData.book sim.s "DDD"
    expectR bk.bids.toList [⟨990, 150, 2⟩, ⟨980, 30, 1⟩] "bids"
    expectR bk.asks.toList [⟨1000, 10000, 1⟩] "the founding fund's offer"
    expectR (MarketData.book sim.s "DDD" 1).bids.toList [⟨990, 150, 2⟩] "depth 1",
  test "§4.9 candles from executions" do
    let ex (t : Int) (p q : Nat) : Execution := { time := t, price := p, qty := q }
    let cs := MarketData.candles
      #[ex 0 100 1, ex 30000 105 2, ex 59999 99 1, ex 61000 101 5, ex 200000 102 1] 60000
    expectR cs.size 3 "three non-empty minutes"
    let c := cs[0]!
    expect (c.start == 0 && c.open_ == 100 && c.high == 105 && c.low == 99 && c.close == 99 &&
      c.volume == 4) "first candle"
    expect (cs[1]!.start == 60000 && cs[1]!.volume == 5) "second candle"
    expect (cs[2]!.start == 180000) "aligned to the interval",
  test "§4.9 instrument summary" do
    let sim ← callWorld ["AAA", "BBB"]
    let s0 := (MarketData.summary sim.s "BBB").get!
    expect (s0.lastPrice == none && s0.refPrice == 1000 && s0.phase == .callAuction) "before trading"
    let sim ← sim.place (t0 + hour) 1 "AAA" "BBB" .buy 100 (some 1000)
    let sim ← sim.round 1
    let s1 := (MarketData.summary sim.s "BBB").get!
    expect (s1.lastPrice == some 1000 && s1.outstanding == 100000 && s1.issued == 100000)
      "after trading"
    expectR (MarketData.instruments sim.s).size 2 "two instruments"
]

def tests : List Test :=
  tickTests ++ orderTests ++ refTests ++ auctionTests ++ allocTests ++ scheduleTests ++
    continuousTests ++ settlementTests ++ dataTests

end AgoraTests.Market
