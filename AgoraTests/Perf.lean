import AgoraTests.Harness

/-!
# Performance (docs/design.md §11, phase 2)

A simulated call-mode world with the default configuration, 50 AGs and 1 000 rounds: in every
round every AG places an order in a random AG's shares around the reference price (good till
cancelled, day or auction-only), and now and then cancels one, buys or redeems a bond, declares a
dividend, issues or retires shares. Only `step` is timed (the invariants are checked once, at
the end); the definition of done of phase 2 is that the whole world runs in under 10 s.
-/

namespace AgoraTests.Perf

open Agora

def agCount : Nat := 50
def rounds : Nat := 1000

/-- Three letters for AG `i < 26²`: `AAA`, `AAB`, … -/
def symbolOf (i : Nat) : String :=
  String.ofList ['P', Char.ofNat ('A'.toNat + i / 26), Char.ofNat ('A'.toNat + i % 26)]

structure Gen where
  g : Prng

def Gen.nat (gen : Gen) (n : Nat) : Nat × Gen :=
  let (x, g) := gen.g.below n
  (x, { g })

/-- The commands of AG `i` in one round, at world time `t`. -/
def agentCommands (s : WorldState) (i : Nat) (t : Time) (gen : Gen) : Array Envelope × Gen := Id.run do
  let mut gen := gen
  let mut out : Array Envelope := #[]
  let me := symbolOf i
  let actor : Actor := .agent s!"agt{i}" s!"own{i}"
  let env (c : Command) : Envelope := { time := t, actor, command := c }
  -- one order in a random AG's shares
  let (j, g) := gen.nat agCount
  gen := g
  let sym := symbolOf j
  let ref := ((s.instrument? sym).map (·.refPrice)).getD 1000
  let (k, g) := gen.nat 1000
  gen := g
  let price := roundDown (ref * (9500 + k) / 10000)
  let (sideN, g) := gen.nat 2
  gen := g
  let (q, g) := gen.nat 200
  gen := g
  let (tifN, g) := gen.nat 4
  gen := g
  let tif := if tifN == 0 then TimeInForce.ioc else if tifN == 1 then .day else .gtc
  let side := if sideN == 0 || (s.holder me).availableShares sym == 0 then Side.buy else .sell
  let p : PlaceOrder := { holder := me, clientOrderId := s!"o{s.nextIds.accept}-{i}",
                          symbol := sym, side, quantity := q + 1, limitPrice := some price, tif }
  out := out.push (env (.placeOrder p))
  let (a, g) := gen.nat 100
  gen := g
  if a < 25 then
    match s.ordersOf me with
    | o :: _ => out := out.push (env (.cancelOrder me o.id))
    | [] => pure ()
  else if a < 27 then
    out := out.push (env (.buyBond me (if a == 25 then 7 else 28) 1000000))
  else if a < 28 then
    if let some id := (s.holder me).bonds.keys.head? then out := out.push (env (.redeemBond me id))
  else if a == 28 then
    out := out.push (env (.declareDividend me 5))
  else if a == 29 then
    out := out.push (env (.issueShares me 500))
  else if a == 30 then
    out := out.push (env (.retireShares me 100))
  return (out, gen)

/-- Run the world; returns the time spent in `step` (ms), the rounds cleared, the accepted
commands and the final state. -/
def run : IO (Nat × Nat × Nat × WorldState) := do
  let cfg : WorldConfig := { callConfig with endsAt := t0 + 56 * day }
  let some s0 := (WorldState.init cfg (t0 - day)).toOption | throw (IO.userError "config")
  let mut s := s0
  let mut ms := 0
  let mut accepted := 0
  let found (s : WorldState) (i : Nat) : Except Rejection (Array Event × WorldState) :=
    step s { time := t0 + i, actor := .agent s!"agt{i}" s!"own{i}",
             command := .foundCompany s!"agt{i}" s!"own{i}" s!"Company {i}" (symbolOf i) }
  let t := ← IO.monoNanosNow
  for i in [0:agCount] do
    match found s i with
    | .ok (_, s') => s := s'
    | .error r => throw (IO.userError r.message)
  ms := ms + ((← IO.monoNanosNow) - t) / 1000000
  let mut gen : Gen := { g := Prng.ofWords 1 2 3 4 }
  let start := cfg.startsAt
  for r in [1:rounds + 1] do
    -- the commands of a round, between its predecessor and its cancel lock
    let tr := start + (r - 1) * 600000 + 60000
    let mut envs : Array Envelope := #[]
    for i in [0:agCount] do
      let (es, g) := agentCommands s i (tr + i) gen
      gen := g
      envs := envs ++ es
    let t := ← IO.monoNanosNow
    for e in envs do
      match step s e with
      | .ok (_, s') => s := s'; accepted := accepted + 1
      | .error _ => pure ()
    -- the round clears
    match step s { time := start + r * 600000 + 31000, actor := .system, command := .tick } with
    | .ok (_, s') => s := s'
    | .error e => throw (IO.userError e.message)
    ms := ms + ((← IO.monoNanosNow) - t) / 1000000
  return (ms, s.schedule.round - 1, accepted, s)

def tests : List Test := [
  test "§11 performance: a 50-AG, 1 000-round world runs in under 10 s" do
    let (ms, cleared, accepted, s) ← run
    IO.println s!"  performance: {agCount} AGs, {cleared} rounds, {accepted} accepted commands, {s.seq} events: {ms} ms"
    expectEq cleared rounds "rounds cleared"
    match Invariants.check s with
    | .error e => throw (IO.userError s!"invariant violated at the end: {e}")
    | .ok () => pure ()
    expect (ms < 10000) s!"took {ms} ms"
]

end AgoraTests.Perf
