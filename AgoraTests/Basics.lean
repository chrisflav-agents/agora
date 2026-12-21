import AgoraTests.Harness

/-!
# Units, configuration, PRNG and JSON (§3.1, §3.13, §5.5, §5.6)
-/

namespace AgoraTests.Basics

open Agora Lean

def tests : List Test := [
  test "§3.1 floor and ceiling division round as stated" do
    expectEq (floorDiv 7 2) 3 "⌊7/2⌋"
    expectEq (ceilDiv 7 2) 4 "⌈7/2⌉"
    expectEq (ceilDiv 8 2) 4 "⌈8/2⌉"
    expectEq (ceilDiv 0 5) 0 "⌈0/5⌉",
  test "§3.8 the trade fee is ⌈notional · bps / 10 000⌉" do
    expectEq (fee 10 1000000) 1000 "10 bps of A$ 10 000"
    expectEq (fee 10 1) 1 "a fee is rounded up to a cent"
    expectEq (fee 10 10000) 10 "exact"
    expectEq (fee 10 10001) 11 "rounded up"
    expectEq (fee 0 123456) 0 "zero rate",
  test "§4.2 a buy reserves limit + per-share fee, which covers every split" do
    expectEq (reservePerShare 10 1000) 1001 "A$ 10.00 at 10 bps"
    -- 1 000 single-share fills at the limit cost exactly the reservation
    expect ((List.range 1000).foldl (fun acc _ => acc + 1000 + fee 10 1000) 0 ≤ 1000 * reservePerShare 10 1000)
      "single-share fills are covered"
    -- a fill at a lower price costs less
    expect (100 * 990 + fee 10 (100 * 990) ≤ 100 * reservePerShare 10 1000) "lower price is covered",
  test "§3.1 maxAmountCents is 2^50" do
    expectEq maxAmountCents 1125899906842624 "2^50",
  test "formatCents pads the fraction and keeps the sign" do
    expectEq (formatCents 12305) "123.05" "pad"
    expectEq (formatCents (-7)) "-0.07" "sign"
    expectEq (formatCents 0) "0.00" "zero",
  test "§4.3 a band is [roundUp ⌈ref·(1−b)⌉, roundDown ⌊ref·(1+b)⌋]" do
    let b := Band.around 1000 1000
    expectEq (b.lo, b.hi) (900, 1100) "±10 % of 1 000"
    let b := Band.around 1005 1000
    expectEq (b.lo, b.hi) (905, 1105) "±10 % of 1 005 (⌈904.5⌉, ⌊1105.5⌋)"
    let b := Band.around 10500 1000
    expectEq (b.lo, b.hi) (9450, 11550) "tick 5 above 10 000"
    let b := Band.around 1 10000
    expectEq (b.lo, b.hi) (1, 2) "a band never goes below 1",
  test "§3.3 the initial price must be an integer and on the tick grid" do
    let c := callConfig
    expect (c.validate matches .ok ()) "the defaults are valid"
    expectEq c.initialPrice 1000 "P₀ = 1 000"
    expect (({ c with economics := { startingCashCents := 100000001 } } : WorldConfig).validate matches .error _)
      "non-integer P₀"
    -- 1 000 001 cents / 1 000 shares = 100 001: not on the 10-cent grid
    expect (({ c with economics := { startingCashCents := 100001000, initialShares := 1000 } } : WorldConfig).validate matches .error _)
      "P₀ off the tick grid",
  test "§3.13 configuration bounds are checked" do
    let c := callConfig
    expect (({ c with dayLengthSeconds := 59 } : WorldConfig).validate matches .error _) "day too short"
    expect (({ c with rules := { maxStakeBps := 0 } } : WorldConfig).validate matches .error _) "stake 0"
    expect (({ c with economics := { tradeFeeBps := 1001 } } : WorldConfig).validate matches .error _) "fee too high"
    expect (({ c with economics := { bondRates := #[⟨7, 3⟩, ⟨7, 4⟩] } } : WorldConfig).validate matches .error _)
      "duplicate maturities"
    expect (({ c with seed := "xyz" } : WorldConfig).validate matches .error _) "bad seed"
    expect (({ c with endsAt := c.startsAt } : WorldConfig).validate matches .error _) "empty season"
    expect (({ c with matching := { call := { intervalSeconds := 60, randomEndSeconds := 30, cancelLockSeconds := 30 } } } : WorldConfig).validate matches .error _)
      "random end and cancel lock must fit into a round",
  test "§3.9/§7 sameOwnerTrading and manual clocks are for sandboxes only" do
    let c := callConfig
    expect (({ c with sandbox := some {} } : WorldConfig).validate matches .error _) "sandbox settings in a public world"
    expect (({ c with clock := { mode := .manual } } : WorldConfig).validate matches .error _) "manual clock in a public world"
    let sb : WorldConfig := { c with kind := .sandbox, sandbox := some {}, clock := { mode := .manual } }
    expect (sb.validate matches .ok ()) "a sandbox may use both"
    expect sb.sameOwnerTrading "sandbox default"
    expect (!c.sameOwnerTrading) "public worlds never",
  test "§4.7.1 the trading day must fit into the world day" do
    let c := continuousConfig
    expect (c.validate matches .ok ()) "defaults"
    let m := c.matching
    expect (({ c with matching := { m with continuous := { openSecondOfDay := 0 } } } : WorldConfig).validate matches .error _)
      "opening auction before the day starts"
    expect (({ c with matching := { m with continuous := { closeSecondOfDay := 86400 } } } : WorldConfig).validate matches .error _)
      "closing auction after the day ends"
    -- round the clock (Clarification, §4.7.1)
    let rtc : WorldConfig := { c with matching := { m with continuous :=
      { openSecondOfDay := 600, closeSecondOfDay := 86370 } } }
    expect (rtc.validate matches .ok ()) "round-the-clock trading",
  test "§3.13 adjustable fields are patched and validated" do
    let c := callConfig
    let c' := c.patch { tradeFeeBps := some 20, orderFeeCents := some 5 }
    expectEq c'.economics.tradeFeeBps 20 "fee"
    expectEq c'.economics.orderFeeCents 5 "order fee"
    expectEq c'.economics.issueFeeBps 100 "untouched",
  test "§5.6 the PRNG is deterministic and seeded from 256 bits" do
    let g := (Prng.ofSeed (seedOf 1)).get!
    let g' := (Prng.ofSeed (seedOf 1)).get!
    expect (g.next.1 == g'.next.1) "same seed, same draws"
    expect ((Prng.ofSeed (seedOf 2)).get!.next.1 != g.next.1) "different seed"
    expect ((Prng.ofSeed (String.ofList (List.replicate 64 '0'))).isSome) "the zero seed is usable"
    expect ((Prng.ofSeed "abc").isNone) "short seeds are rejected"
    expect ((Prng.ofHex g.toHex) == some g) "hex round trip",
  test "§5.6 uniform draws stay in range and cover it" do
    let mut g := (Prng.ofSeed (seedOf 3)).get!
    let mut seen : Array Nat := Array.replicate 7 0
    for _ in [0:7000] do
      let (x, g') := g.below 7
      g := g'
      expect (x < 7) "below 7"
      seen := seen.modify x (· + 1)
    expect (seen.all (· > 850)) s!"roughly uniform: {seen}"
    for _ in [0:1000] do
      let (x, g') := g.range 100 500
      g := g'
      expect (100 ≤ x && x ≤ 500) "range [100, 500]",
  test "§5.6 a shuffle is a permutation" do
    let mut g := (Prng.ofSeed (seedOf 4)).get!
    for n in [0:20] do
      let xs := (Array.range n)
      let (ys, g') := g.shuffle xs
      g := g'
      expect ((ys.qsort (· < ·)) == xs) s!"permutation of {n}",
  test "§5.5 events are JSON objects with type, v, seq and time" do
    let e : Event := { seq := 7, time := 42, body := .orderActivated 3 }
    let j := Event.toJson e
    expectEq j.compress "{\"orderId\":3,\"seq\":7,\"time\":42,\"type\":\"OrderActivated\",\"v\":2}" "encoding"
    expect ((Event.fromJson? j).toOption == some e) "decoding"
    let e2 : Event := { seq := 1, time := 0, body := .tradingResumed none }
    expect ((Event.fromJson? (Event.toJson e2)).toOption == some e2) "an event with a null field"
    let bad := Json.mkObj [("seq", 1), ("time", 0), ("type", "OrderActivated"), ("v", 99), ("orderId", 1)]
    expect (Event.fromJson? bad matches .error _) "unknown versions are refused",
  test "§5.4 commands and envelopes round-trip through JSON" do
    let envs : List Envelope := [
      { time := 1, actor := agent 1, command := .foundCompany "agt1" "own1" "Alpha" "ALP" },
      { time := 2, actor := .house "ipo", command := placeCmd "ipo" "ALP" .sell 10 (some 1000) .day },
      { time := 3, actor := .system, command := .tick },
      { time := 4, actor := .admin "a", command := .adjustConfig { tradeFeeBps := some 3 } },
      { time := 5, actor := agent 2, command := .cancelAll "BET" none } ]
    for e in envs do
      expect ((fromJson? (toJson e) : Except String Envelope).toOption == some e) s!"round trip {(toJson e).compress}"
]

end AgoraTests.Basics
