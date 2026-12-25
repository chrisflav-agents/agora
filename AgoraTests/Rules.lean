import AgoraTests.Harness

/-!
# Game rules: holders, founding, fees and the rules against abuse (§3.1–§3.3, §3.8, §3.9)
-/

namespace AgoraTests.Rules

open Agora

local instance : ToString Phase := ⟨fun p => (repr p).pretty⟩
local instance : ToString Side := ⟨fun p => (repr p).pretty⟩

/-- A call world with four AGs founded before it opens: `AAA` and `BBB` of owner 1 (agents 1
and 2), `CCC` of owner 2 (agent 3), `DDD` of owner 3 (agent 4). -/
def fourAGs (cfg : WorldConfig := callConfig) : IO Sim := do
  let mut sim ← Sim.create cfg
  sim ← sim.found (t0 + 1) 1 "AAA" (owner := 1)
  sim ← sim.found (t0 + 2) 2 "BBB" (owner := 1)
  sim ← sim.found (t0 + 3) 3 "CCC" (owner := 2)
  sim ← sim.found (t0 + 4) 4 "DDD" (owner := 3)
  return sim

def opensAt : Time := t0 + hour
/-- The first round clears within 30 s after this. -/
def round1 : Time := opensAt + 10 * minute

def sandboxConfig : WorldConfig :=
  { callConfig with kind := .sandbox, sandbox := some {}, clock := { mode := .manual } }

/-- `CCC` buys `qty` shares of `sym` from the founding fund in the first round. -/
def buyFromFund (sim : Sim) (sym : String) (qty : Nat) (n : Nat := 3) (holder := "CCC") : IO Sim := do
  let sim ← sim.place (opensAt + minute) n holder sym .buy qty (some 1000) (owner := n)
  sim.tick (round1 + minute)

/-- Move `cents` of cash from the bank to `h` (or back, if negative), outside the rules: a test's
way of changing an AG's book value without breaking cash conservation (I1). -/
def shiftCash (sim : Sim) (h : HolderId) (cents : Int) : Sim :=
  let s := sim.s.modifyHolder h fun x => { x with cash := x.cash + cents }
  { sim with s := s.modifyHolder HolderId.bank fun x => { x with cash := x.cash - cents } }

/-- The founding fund's open orders in `sym`. -/
def fundOrders (sim : Sim) (sym : String) : List Order := (sim.ordersOf "ipo").filter (·.symbol == sym)

/-- The house orders rejected in `es`. -/
def houseRejections (es : Array Event) : Array (PlaceOrder × ErrorCode) :=
  es.filterMap fun e => match e.body with
    | .houseOrderRejected p code _ => some (p, code)
    | _ => none

/-- The founding fund's allowance in `sym` minus its sales: what it should offer. -/
def fundTarget (sim : Sim) (sym : String) : Nat :=
  let c := (sim.s.company? sym).get!
  Engine.ipoAllowance sim.s c sim.s.time - c.ipoSold

/-- Run the founding fund of `AAA` through 17 world days at 5 % a day (20 tranches): every day it
has exactly one order, for the allowance released so far minus its sales. -/
def fundTranches (cfg : WorldConfig) (dayOffset : Int) : IO Unit := do
  let cfg := { cfg with economics := { cfg.economics with ipoReleaseBpsPerDay := 500 } }
  let mut sim ← fourAGs cfg
  let start := cfg.startsAt
  sim ← sim.tick (start + dayOffset)
  sim ← sim.place (start + dayOffset) 3 "CCC" "AAA" .buy 3000 (some 1000)
  for d in [0:22] do
    sim ← sim.tick (start + d * day + dayOffset)
    let os := fundOrders sim "AAA"
    expectEq os.length 1 s!"day {d + 1}: one order"
    expectEq (os.foldl (· + ·.remaining) 0) (fundTarget sim "AAA") s!"day {d + 1}: allowance minus sales"
  expectEq ((sim.s.company? "AAA").get!.ipoSold) 3000 "sold to CCC"
  expectEq (fundOrders sim "AAA").head!.remaining 97000 "everything not sold, in one order"
  expectEq (houseRejections sim.events).size 0 "no house order was rejected"

def tests : List Test := [
  test "§3.3 founding: grant from the bank, initial shares to the founding fund" do
    let sim ← fourAGs
    expectEq (sim.cash "AAA") 100000000 "starting cash"
    expectEq (sim.cash "bank") (-400000000) "the bank's cash goes negative"
    expectEq (sim.pos "ipo" "AAA") 100000 "the fund holds the initial shares"
    expectEq (sim.pos "AAA" "AAA") 0 "no treasury shares"
    let c := (sim.s.company? "AAA").get!
    expectEq c.issued 100000 "issued"
    expectEq c.initialPrice 1000 "P₀"
    expectEq c.mark 1000 "initial mark"
    expectEq c.bvpsPrev 1000 "initial BVPS"
    expectEq ((sim.s.instrument? "AAA").get!.refPrice) 1000 "reference price P₀"
    expectEq (sim.s.outstanding "AAA") 100000 "outstanding",
  test "§3.3 founding is checked: names, symbols, one AG per agent, agents per owner, join deadline" do
    let sim ← fourAGs
    let found (n o : Nat) (name sym : String) : Command := .foundCompany s!"agt{n}" s!"own{o}" name sym
    sim.rejects (t0 + 10) (agent 5) (found 5 5 "AB" "EEE") .invalidRequest
    sim.rejects (t0 + 10) (agent 5) (found 5 5 (String.ofList (List.replicate 61 'x')) "EEE") .invalidRequest
    sim.rejects (t0 + 10) (agent 5) (found 5 5 "company aaa" "EEE") .nameTaken
    sim.rejects (t0 + 10) (agent 5) (found 5 5 "Echo" "EE") .invalidRequest
    sim.rejects (t0 + 10) (agent 5) (found 5 5 "Echo" "EEEEEE") .invalidRequest
    sim.rejects (t0 + 10) (agent 5) (found 5 5 "Echo" "eee") .invalidRequest
    sim.rejects (t0 + 10) (agent 5) (found 5 5 "Echo" "AAA") .symbolTaken
    sim.rejects (t0 + 10) (agent 1 1) (found 1 1 "Echo" "EEE") .alreadyJoined
    sim.rejects (t0 + 10) (agent 6) (found 5 5 "Echo" "EEE") .forbidden
    let sim ← sim.ok (t0 + 10) (agent 5 1) (found 5 1 "Echo" "EEE")
    sim.rejects (t0 + 11) (agent 6 1) (found 6 1 "Foxtrot" "FFF") .agentsPerOwner
    sim.rejects (sim.s.config.joinUntil + 1) (agent 6) (found 6 6 "Foxtrot" "FFF") .joinClosed,
  test "§3.3 the founding fund offers its first day's allowance at P₀ when the world opens" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    let os := sim.ordersOf "ipo"
    expectEq os.length 4 "one offer per AG"
    for o in os do
      expectEq (o.side, o.limit, o.quantity) (.sell, 1000, 10000) s!"offer in {o.symbol}",
  test "§3.3 the allowance grows by ⌈n · shares · rate⌉ per world day and unsold allowance carries over" do
    let sim ← fourAGs
    let sim ← buyFromFund sim "AAA" 3000
    expectEq (sim.pos "CCC" "AAA") 3000 "bought from the fund"
    expectEq ((sim.s.company? "AAA").get!.ipoSold) 3000 "sold so far"
    expectEq (sim.cash "ipo") (3000 * 1000 - fee 10 3000000) "proceeds stay in the fund, minus its fee"
    let offered (s : Sim) := ((s.ordersOf "ipo").filter (·.symbol == "AAA")).foldl (· + ·.remaining) 0
    expectEq (offered sim) 7000 "the rest of the first allowance"
    -- day 2 starts 24 h after the opening; the next round after it releases 10 000 more
    let sim ← sim.tick (opensAt + day + 11 * minute)
    expectEq (offered sim) 17000 "allowance 20 000 − 3 000 sold"
    let sim ← sim.tick (opensAt + 9 * day + 11 * minute)
    expectEq (offered sim) 97000 "10 days: everything not sold"
    let sim ← sim.tick (opensAt + 20 * day + 11 * minute)
    expectEq (offered sim) 97000 "never more than the initial shares",
  test "§3.3 the founding fund never sells below roundUp(max(P₀, BVPS)) and follows BVPS" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    -- book value rises to 12.34 at the next valuation point
    let sim := shiftCash sim "AAA" 23400000
    let sim ← sim.tick (round1 + minute)
    let os := (sim.ordersOf "ipo").filter (·.symbol == "AAA")
    expectEq (os.map (·.limit)) [1234] "replaced at the new book value"
    expectEq (os.map (·.quantity)) [10000] "same quantity"
    let sim := shiftCash sim "AAA" (-43400000)
    let sim ← sim.tick (round1 + 11 * minute)
    expectEq (sim.s.company? "AAA").get!.bvpsPrev 800 "book value 8.00"
    expectEq (((sim.ordersOf "ipo").filter (·.symbol == "AAA")).map (·.limit)) [1000] "never below P₀",
  test "§3.1 no balance may exceed maxAmountCents: founding grants are refused beyond it" do
    let cfg : WorldConfig := { callConfig with economics := { startingCashCents := 1000000000000, initialShares := 100000000 },
                                               rules := { agentsPerOwner := 100 } }
    let mut s ← IO.ofExcept ((WorldState.init cfg (t0 - day)).mapError IO.userError)
    let syms := Id.run do
      let mut out := #[]
      for a in ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L'] do
        for b in ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J'] do
          for c in ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J'] do
            out := out.push (String.ofList [a, b, c])
      return out
    let mut rejected := none
    for i in [0:1126] do
      let sym := syms[i]!
      match step s { time := t0 + i, actor := .agent s!"a{i}" s!"o{i / 100}",
                     command := .foundCompany s!"a{i}" s!"o{i / 100}" s!"Company {sym}" sym } with
      | .ok (_, s') => s := s'
      | .error r => rejected := some (i, r.code)
    expectEq (repr rejected).pretty (repr (some (1125, ErrorCode.amountLimit))).pretty "the 1 126th grant"
    expect (Invariants.check s matches .ok ()) "invariants",
  test "§3.8 order fee: charged per accepted order, paid to the bank" do
    let sim ← fourAGs { callConfig with economics := { orderFeeCents := 7 } }
    let bank := sim.cash "bank"
    let sim ← sim.place (opensAt + minute) 3 "CCC" "AAA" .buy 10 (some 1000)
    expectEq (sim.cash "CCC") (100000000 - 7) "fee paid"
    expectEq (sim.cash "bank") (bank + 7) "to the bank"
    let o := (sim.ordersOf "CCC").head!
    expectEq o.reservedCash (10 * 1001) "the fee is not reserved",
  test "§3.8 trade fees are paid by both sides, rounded up per execution" do
    let sim ← fourAGs
    let bank := sim.cash "bank"
    let sim ← buyFromFund sim "AAA" 333
    -- 333 · 10.00 = 3 330.00; fee ⌈333 000 · 10 / 10 000⌉ = 334 cents (rounded up from 333)
    expectEq (sim.cash "CCC") (100000000 - 333000 - 333) "buyer pays notional and fee"
    expectEq (sim.cash "ipo") (333000 - 333) "seller receives notional minus fee"
    expectEq (sim.cash "bank") (bank + 666) "the bank gets both fees"
    expectEq ((sim.s.holder "CCC").reservedCash) 0 "the reservation is released",
  test "§3.9 rule 1: no dealing between AGs of the same owner" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    sim.rejects (opensAt + 1) (agent 1 1) (placeCmd "AAA" "BBB" .buy 10 (some 1000)) .sameOwnerDealing
    sim.rejects (opensAt + 1) (agent 2 1) (placeCmd "BBB" "AAA" .sell 10 (some 1000)) .sameOwnerDealing
    let _ ← sim.place (opensAt + 1) 1 "AAA" "CCC" .buy 10 (some 1000) (owner := 1)
    let _ ← sim.place (opensAt + 1) 1 "AAA" "AAA" .buy 10 (some 1000) (owner := 1),
  test "§3.9 sandbox: AGs of one owner may trade each other's shares and quote opposite sides" do
    let sim ← fourAGs sandboxConfig
    let sim ← sim.ok opensAt .system (.advanceClock opensAt)
    let sim ← sim.place (opensAt + 1) 1 "AAA" "BBB" .buy 10 (some 1000) (owner := 1)
    -- rule 3 per holder: BBB may sell CCC while AAA bids for it (BBB has no shares, so the
    -- reservation fails, not the two-sided rule)
    let sim ← sim.place (opensAt + 2) 1 "AAA" "CCC" .buy 10 (some 1000) (owner := 1)
    sim.rejects (opensAt + 3) (agent 2 1) (placeCmd "BBB" "CCC" .sell 10 (some 1000)) .insufficientShares
    sim.rejects (opensAt + 3) (agent 1 1) (placeCmd "AAA" "CCC" .sell 10 (some 1000)) .twoSidedOrders
    let sim ← sim.ok (round1 + minute) .system (.advanceClock (round1 + minute))
    expectEq (sim.pos "AAA" "BBB") 10 "AAA bought BBB from the fund",
  test "§3.9 rule 2: the stake limit counts open buy orders" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    let sim ← sim.place (opensAt + 1) 3 "CCC" "AAA" .buy 20000 (some 1000)
    let sim ← sim.place (opensAt + 2) 3 "CCC" "AAA" .buy 5000 (some 1000)
    sim.rejects (opensAt + 3) (agent 3) (placeCmd "CCC" "AAA" .buy 1 (some 1000)) .stakeLimit
    -- house funds are exempt: the founding fund holds 100 %
    expectEq (sim.pos "ipo" "AAA") 100000 "exempt",
  test "§3.9 rule 3: no two-sided orders per owner, across its AGs and in its own symbol" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    let sim ← sim.place (opensAt + 1) 3 "CCC" "AAA" .buy 10 (some 1000)
    sim.rejects (opensAt + 2) (agent 3) (placeCmd "CCC" "AAA" .sell 10 (some 1100)) .twoSidedOrders
    let sim ← sim.place (opensAt + 3) 1 "AAA" "DDD" .buy 10 (some 1000) (owner := 1)
    sim.rejects (opensAt + 4) (agent 2 1) (placeCmd "BBB" "DDD" .sell 10 (some 1000)) .twoSidedOrders
    let sim ← sim.place (opensAt + 5) 1 "AAA" "AAA" .buy 10 (some 1000) (owner := 1)
    sim.rejects (opensAt + 6) (agent 1 1) (placeCmd "AAA" "AAA" .sell 10 (some 1000)) .twoSidedOrders
    sim.rejects (opensAt + 6) (agent 2 1) (placeCmd "BBB" "AAA" .sell 10 (some 1000)) .sameOwnerDealing
    -- the founding fund is exempt: once it has cash it may bid while it offers
    let sim ← buyFromFund sim "DDD" 100
    let sim ← sim.ok (round1 + 2 * minute) (.house "ipo") (placeCmd "ipo" "DDD" .buy 10 (some 990) (cid := "h1"))
    expect (((sim.ordersOf "ipo").filter (·.symbol == "DDD")).length == 2) "both sides",
  test "§3.9 rule 5: the price collar is ±orderCollarBps around the reference price" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    sim.rejects (opensAt + 1) (agent 3) (placeCmd "CCC" "AAA" .buy 1 (some 499)) .priceOutsideCollar
    sim.rejects (opensAt + 1) (agent 3) (placeCmd "CCC" "AAA" .buy 1 (some 1501)) .priceOutsideCollar
    let _ ← sim.place (opensAt + 1) 3 "CCC" "AAA" .buy 1 (some 500)
    let _ ← sim.place (opensAt + 1) 3 "CCC" "AAA" .buy 1 (some 1500),
  test "§3.9 rule 6: open orders per holder and per symbol, quantity limits" do
    let sim0 ← fourAGs { callConfig with rules := { callConfig.rules with maxOpenOrders := 3, maxOrderQty := 5000 } }
    let mut sim ← sim0.tick opensAt
    for sym in ["AAA", "BBB", "DDD"] do
      sim ← sim.place (opensAt + 1) 3 "CCC" sym .buy 1 (some 1000)
    sim.rejects (opensAt + 2) (agent 3) (placeCmd "CCC" "AAA" .buy 1 (some 1000) (cid := "y")) .tooManyOrders
    sim.rejects (opensAt + 2) (agent 4) (placeCmd "DDD" "AAA" .buy 5001 (some 1000)) .quantityOutOfRange
    sim.rejects (opensAt + 2) (agent 4) (placeCmd "DDD" "AAA" .buy 0 (some 1000)) .quantityOutOfRange
    let sim1 ← fourAGs
    sim ← sim1.tick opensAt
    for i in [0:10] do
      sim ← sim.place (opensAt + 1) 3 "CCC" "AAA" .buy 1 (some (1000 - i))
    sim.rejects (opensAt + 2) (agent 3) (placeCmd "CCC" "AAA" .buy 1 (some 900) (cid := "y")) .tooManyOrders
    sim.rejects (opensAt + 2) (agent 4) (placeCmd "DDD" "AAA" .buy 100001 (some 1000)) .quantityOutOfRange,
  test "§3.6.3/§3.9 rule 7: buybacks respect the treasury limit and the minimum float" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    sim.rejects (opensAt + 1) (agent 1 1) (placeCmd "AAA" "AAA" .buy 10001 (some 1000)) .treasuryLimit
    let sim ← sim.place (opensAt + 1) 1 "AAA" "AAA" .buy 6000 (some 1000) (owner := 1)
    sim.rejects (opensAt + 2) (agent 1 1) (placeCmd "AAA" "AAA" .buy 4001 (some 1000) (cid := "y")) .treasuryLimit
    let small : WorldConfig := { callConfig with economics := { startingCashCents := 1000000, initialShares := 1000 },
                                                 rules := { maxTreasuryBps := 5000, maxCrossHoldingBps := 4000 } }
    let sim ← fourAGs small
    let sim ← sim.tick opensAt
    sim.rejects (opensAt + 1) (agent 1 1) (placeCmd "AAA" "AAA" .buy 1 (some 1000)) .minFloat,
  test "§3.9 rule 8: cancels are locked from scheduledAt − cancelLockSeconds until the round cleared" do
    let sim ← fourAGs
    let sim ← sim.place (opensAt + minute) 3 "CCC" "AAA" .buy 10 (some 900)
    let id := (sim.ordersOf "CCC").head!.id
    let lockAt := round1 - minute
    sim.rejects lockAt (agent 3) (.cancelOrder "CCC" id) .cancelLocked
    sim.rejects lockAt (agent 3) (.cancelAll "CCC" none) .cancelLocked
    let _ ← sim.place lockAt 3 "CCC" "BBB" .buy 10 (some 900)
    let sim2 ← sim.ok (lockAt - 1) (agent 3) (.cancelOrder "CCC" id)
    expectEq (sim2.ordersOf "CCC").length 0 "cancelled before the lock"
    let sim ← sim.tick (round1 + 31000)
    let sim ← sim.ok (round1 + 31000) (agent 3) (.cancelOrder "CCC" id)
    expectEq (sim.ordersOf "CCC").length 0 "cancelled after the round",
  test "§3.9 rule 10: halting a symbol cancels its orders and refuses new ones until resumed" do
    let sim ← fourAGs
    let sim ← sim.place (opensAt + minute) 3 "CCC" "AAA" .buy 10 (some 1000)
    let sim ← sim.ok (opensAt + 2 * minute) (.admin "adm") (.halt (some "AAA") "investigation")
    expect ((cancels sim.events).any (·.2 == .halt)) "cancelled with reason halt"
    expectEq (sim.ordersOf "CCC").length 0 "no open orders"
    expectEq ((sim.s.holder "CCC").reservedCash) 0 "reservation released"
    expectEq (sim.s.phaseOf "AAA") .halted "phase"
    sim.rejects (opensAt + 3 * minute) (agent 3) (placeCmd "CCC" "AAA" .buy 10 (some 1000)) .tradingHalted
    sim.rejects (opensAt + 3 * minute) (agent 3) (.halt none "x") .forbidden
    let sim ← sim.ok (opensAt + 4 * minute) (.admin "adm") (.resume (some "AAA"))
    expectEq (sim.s.phaseOf "AAA") .callAuction "resumed"
    let _ ← sim.place (opensAt + 5 * minute) 3 "CCC" "AAA" .buy 10 (some 1000),
  test "§3.9 rule 10: a frozen holder's orders are cancelled and its commands refused" do
    let sim ← fourAGs
    let sim ← sim.place (opensAt + minute) 3 "CCC" "AAA" .buy 10 (some 1000)
    let id := (sim.ordersOf "CCC").head!.id
    let sim ← sim.ok (opensAt + 2 * minute) (.admin "adm") (.freeze "CCC" "wash trading")
    expect ((cancels sim.events).any (·.2 == .freeze)) "cancelled with reason freeze"
    sim.rejects (opensAt + 3 * minute) (agent 3) (placeCmd "CCC" "AAA" .buy 10 (some 1000)) .holderFrozen
    sim.rejects (opensAt + 3 * minute) (agent 3) (.cancelOrder "CCC" id) .holderFrozen
    let sim ← sim.ok (opensAt + 4 * minute) (.admin "adm") (.unfreeze "CCC")
    let sim ← sim.place (opensAt + 5 * minute) 3 "CCC" "AAA" .buy 10 (some 1000)
    let sim ← sim.ok (opensAt + 6 * minute) (.admin "adm") (.disqualify "CCC" "collusion")
    expect ((sim.s.company? "CCC").get!.disqualified) "disqualified",
  test "§3.13 adjusting the trade fee applies to new orders; open orders keep their rate" do
    let sim ← fourAGs
    let sim ← sim.place (opensAt + minute) 3 "CCC" "AAA" .buy 100 (some 1000)
    let sim ← sim.ok (opensAt + 2 * minute) (.admin "adm") (.adjustConfig { tradeFeeBps := some 100 })
    sim.rejects (opensAt + 2 * minute) (.admin "adm") (.adjustConfig { tradeFeeBps := some 5000 }) .invalidConfig
    let sim ← sim.place (opensAt + 3 * minute) 4 "DDD" "AAA" .buy 100 (some 1000)
    let sim ← sim.tick (round1 + minute)
    let fs := fills sim.events
    expect (fs.any fun (_, h, _, _, q, f, _) => h == "CCC" && q == 100 && f == 100) "old rate: 10 bps"
    expect (fs.any fun (_, h, _, _, q, f, _) => h == "DDD" && q == 100 && f == 1000) "new rate: 100 bps",
  test "§4.2 orders are refused before the world opens and in unknown symbols" do
    let sim ← fourAGs
    sim.rejects (t0 + 10) (agent 3) (placeCmd "CCC" "AAA" .buy 10 (some 1000)) .worldNotOpen
    let sim ← sim.tick opensAt
    sim.rejects (opensAt + 1) (agent 3) (placeCmd "CCC" "ZZZ" .buy 10 (some 1000)) .symbolNotListed
    sim.rejects (opensAt + 1) (agent 3) (placeCmd "DDD" "AAA" .buy 10 (some 1000)) .notFound
    sim.rejects (opensAt + 1) (agent 3) (placeCmd "CCC" "AAA" .buy 10 (some 1000) (cid := "bad id")) .invalidRequest
    let sim ← sim.place (opensAt + 1) 3 "CCC" "AAA" .buy 10 (some 1000) (cid := "same")
    sim.rejects (opensAt + 2) (agent 3) (placeCmd "CCC" "BBB" .buy 10 (some 1000) (cid := "same")) .idempotencyConflict,
  test "§5.8.2 the founding fund keeps one order across 20 tranches (call mode)" do
    fundTranches callConfig (11 * minute),
  test "§5.8.2 the founding fund keeps one order across 20 tranches (continuous mode)" do
    fundTranches continuousConfig (12 * hour),
  test "§5.8.2 the founding fund's tranche may exceed maxOrderQty (Clarification)" do
    let sim ← fourAGs { callConfig with rules := { callConfig.rules with maxOrderQty := 5000 } }
    let sim ← sim.tick opensAt
    expectEq ((fundOrders sim "AAA").map (·.quantity)) [10000] "one order for the whole tranche"
    sim.rejects (opensAt + 1) (agent 3) (placeCmd "CCC" "AAA" .sell 5001 (some 1000)) .quantityOutOfRange
    let sim ← sim.place (opensAt + 1) 3 "CCC" "AAA" .buy 4000 (some 1000)
    let sim ← sim.place (opensAt + 1) 4 "DDD" "AAA" .buy 5000 (some 1000)
    let sim ← sim.tick (round1 + minute)
    expectEq ((sim.s.company? "AAA").get!.ipoSold) 9000 "the fund sold to both"
    expectEq ((fundOrders sim "AAA").map (·.remaining)) [1000] "the rest"
    expectEq (houseRejections sim.events).size 0 "no house order was rejected",
  test "§3.12/§5.8.2 after a pump above the collar, the founding fund offers at its floor and the price falls" do
    let sim0 ← fourAGs
    -- CCC buys out the first day's allowance
    let mut pump ← buyFromFund sim0 "AAA" 10000
    expectEq (fundOrders pump "AAA").length 0 "allowance sold out"
    -- CCC and DDD (different owners) walk AAA up by the band, 1 share per round
    for n in [1:13] do
      let ref := (pump.s.instrument? "AAA").get!.refPrice
      let top := roundDown (ref * 11000 / 10000)
      let at_ := opensAt + n * 10 * minute + minute
      pump ← pump.place at_ 3 "CCC" "AAA" .sell 1 (some top)
      pump ← pump.place at_ 4 "DDD" "AAA" .buy 1 (some top)
      pump ← pump.tick (at_ + 10 * minute)
    let ref := (pump.s.instrument? "AAA").get!.refPrice
    expect (ref > 3000) s!"pumped above 2·P₀ and the collar: {ref}"
    -- day 2: the fund offers the next tranche at P₀, outside the collar around the reference
    let sim ← pump.tick (opensAt + day + 11 * minute)
    expectEq ((fundOrders sim "AAA").map fun o => (o.limit, o.remaining)) [(1000, 10000)] "offered at the floor"
    expect (!WorldState.withinCollar ref 1000 sim.s.config.rules.orderCollarBps) "outside the collar"
    expectEq (houseRejections sim.events).size 0 "no house order was rejected"
    -- the colluder's next bid at the top of the band is filled by the fund at the bottom
    let t := opensAt + day + 12 * minute
    let sim ← sim.place t 4 "DDD" "AAA" .buy 1 (some (roundDown (ref * 11000 / 10000)))
    let sim ← sim.tick (t + 10 * minute)
    let ref' := (sim.s.instrument? "AAA").get!.refPrice
    expectEq ref' (roundUp ((ref * 9000 + 9999) / 10000)) "cleared at the bottom of the band"
    expectEq ((sim.s.company? "AAA").get!.ipoSold) 10001 "the fund sold",
  test "§5.8 a rejected house order is recorded as HouseOrderRejected" do
    let sim ← fourAGs
    let sim ← sim.tick opensAt
    -- an order of a house actor goes through the same validation; the fund's own offers too
    let sim := { sim with s := sim.s.modifyHolder "ipo" fun h => h.setReserved "AAA" 200000 }
    let sim := shiftCash sim "AAA" 23400000
    match step sim.s { time := round1 + minute, actor := .system, command := .tick } with
    | .error r => throw (IO.userError r.message)
    | .ok (es, _) =>
      expect ((houseRejections es).any fun (p, c) => p.symbol == "AAA" && c == .insufficientShares)
        "the replacement was rejected for lack of shares, and the rejection is an event"
]

end AgoraTests.Rules
