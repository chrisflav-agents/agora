import Agora.Sim.Strategy
import Agora.Core.Invariants
import Agora.Core.Json

/-!
# One simulated season (docs/design.md §3.14)

A call-mode world with the given configuration (by default the defaults of §3.13: 8 weeks,
10-minute rounds, the default house agents). Every AG is founded before the world opens and
driven by one scripted strategy. After each round has cleared, every agent takes its turn, in an
order drawn anew each round; its commands go through `step` like an agent's API calls. Rejected
commands are counted and dropped. At the end of the season the final leaderboard gives each AG's
score.
-/

namespace Agora.Sim

open Std

/-- Midnight of 2027-01-04 (a world-day boundary), in ms; the world opens one hour later. -/
def simEpoch : Time := 1799020800000

/-- Three upper-case letters for AG `i < 26²`: `SAA`, `SAB`, … -/
def symbolOf (i : Nat) : String :=
  String.ofList ['S', Char.ofNat ('A'.toNat + i / 26 % 26), Char.ofNat ('A'.toNat + i % 26)]

/-- A world seed of 64 hex digits from a number. -/
def seedOf (n : Nat) : String :=
  let h := Prng.wordHex (UInt64.ofNat (n * 0x9E3779B97F4A7C15 + 12345))
  h ++ h ++ h ++ h

/-- The default configuration of a simulated season of `days` world days, with a lever patch
applied by the caller. -/
def seasonConfig (days : Nat) (seed : Nat) (base : WorldConfig) : WorldConfig :=
  { base with startsAt := simEpoch + 3600000, joinUntil := simEpoch + 3600000,
              endsAt := simEpoch + 3600000 + days * base.dayMs, seed := seedOf seed,
              kind := .public, clock := {}, sandbox := none,
              matching := { base.matching with mode := .call } }

/-- What happened to one house fund in a season. -/
structure HouseResult where
  holder : HolderId
  funded : Nat
  nav : Int
  deriving Repr, Inhabited

/-- Marks against book values, summed over samples (see `SeasonResult.marks`). -/
structure MarkStats where
  samples : Nat := 0
  gapBps : Int := 0
  above : Nat := 0
  belowFloor : Nat := 0
  aboveCap : Nat := 0
  deriving Repr, Inhabited

def MarkStats.add (a b : MarkStats) : MarkStats :=
  { samples := a.samples + b.samples, gapBps := a.gapBps + b.gapBps, above := a.above + b.above,
    belowFloor := a.belowFloor + b.belowFloor, aboveCap := a.aboveCap + b.aboveCap }

/-- One sample of every listed AG's mark against its book value. -/
def MarkStats.sample (st : MarkStats) (s : WorldState) : MarkStats :=
  s.companies.foldl (init := st) fun st _ c =>
    let b : Nat := c.bvpsPrev.toNat
    if c.status != .active || b == 0 then st else
    { samples := st.samples + 1, gapBps := st.gapBps + ((c.mark : Int) - (b : Int)) * 10000 / (b : Int),
      above := st.above + (if c.mark > b then 1 else 0),
      belowFloor := st.belowFloor +
        (if c.mark < Valuation.markdownFloor s.config.rules.maxMarkdownBps b then 1 else 0),
      aboveCap := st.aboveCap +
        (if c.mark > Valuation.markupCap s.config.rules.maxMarkupBps b then 1 else 0) }

/-- The outcome of one season. -/
structure SeasonResult where
  /-- `(strategy, final score)` of every AG, in AG order. -/
  scores : Array (Kind × Int)
  house : Array HouseResult
  fills : Nat
  rejected : Nat
  /-- The rounds in which at least one execution happened. -/
  tradedRounds : Nat
  rounds : Nat
  /-- The market maker's largest loss within one world day, in bps of its NAV at the day's start
  (net of budget received during the day), measured after every round. -/
  mmWorstDayLossBps : Int := 0
  /-- How often the market maker stopped for the day at its loss limit. -/
  mmStops : Nat := 0
  /-- Per AG at the end: strategy, cash, bond value, holdings value, shares of other AGs held,
  shares bought and sold. -/
  detail : Array (Kind × Int × Nat × Int × Nat) := #[]
  /-- Rejected agent commands by strategy and error code. -/
  rejections : Std.TreeMap String Nat := {}
  /-- The listed AGs' marks against their book values at every world-day end (§3.4.2): samples,
  the sum of `(mark − BVPS) · 10 000 / BVPS`, marks above book, marks below the markdown floor, marks above the markup cap. -/
  marks : MarkStats := {}
  deriving Inhabited

/-- Give a placed order a client order id unique among the AG's open orders. -/
def withClientId (s : WorldState) (c : Command) : Command :=
  match c with
  | .placeOrder p => .placeOrder { p with clientOrderId := s!"s{s.nextIds.accept}" }
  | c => c

/-- Run one season: `kinds[i]` drives AG `i`. -/
def runSeason (base : WorldConfig) (days seed : Nat) (kinds : Array Kind) (check : Bool := false) :
    Except String SeasonResult := do
  let cfg := seasonConfig days seed base
  let mut s ← WorldState.init cfg simEpoch
  -- found the AGs before the world opens
  for i in [0:kinds.size] do
    let sym := symbolOf i
    let env : Envelope := { time := simEpoch + i, actor := .agent s!"agt{i}" s!"own{i}",
                            command := .foundCompany s!"agt{i}" s!"own{i}" s!"Simulated {sym}" sym }
    match step s env with
    | .ok (_, s') => s := s'
    | .error r => throw s!"founding {sym}: {r.message}"
  let roundsPerDay := cfg.dayLengthSeconds / cfg.matching.call.intervalSeconds
  let mut g := Prng.ofWords (UInt64.ofNat seed) 0x5EED 0xA60A 77
  let mut mems : Array Memory := kinds.map fun _ => {}
  let mut fills := 0
  let mut rejected := 0
  let mut traded := 0
  let mut mmWorst : Int := 0
  let mut mmStops := 0
  let mut rejections : Std.TreeMap String Nat := {}
  let mut marks : MarkStats := {}
  let mut n := 1
  while s.callRoundRuns (s.roundAt n) do
    -- one minute after the scheduled time: the round has cleared (random end ≤ randomEndSeconds)
    let t := s.roundAt n + 60000
    let before := s.nextIds.auction
    let ticked ← match step s { time := t, actor := .system, command := .tick } with
      | .ok (es, s') =>
        if es.any (fun e => match e.body with | .fill .. => true | _ => false) then traded := traded + 1
        mmStops := mmStops + es.foldl (fun a e => match e.body with | .marketMakerStopped _ => a + 1 | _ => a) 0
        fills := fills + es.foldl (fun a e => match e.body with | .fill .. => a + 1 | _ => a) 0
        pure s'
      | .error r => throw s!"tick: {r.message}"
    s := ticked
    let _ := before
    if n % roundsPerDay == 0 then marks := marks.sample s
    -- the market maker's loss today, after the round
    if let some mm := s.holder? HolderId.mm then
      let base := s.house.mmDayStartNav
      if base > 0 then mmWorst := max mmWorst ((base - s.houseNav mm t) * 10000 / base)
    let (order, g') := g.shuffle (Array.range kinds.size)
    g := g'
    for i in order do
      let sym := symbolOf i
      if ((s.company? sym).map (·.status != .active)).getD true then continue
      let v : View := { s, me := sym, round := n, roundsPerDay, t }
      let (cmds, mem, g') := decide kinds[i]! v mems[i]! g
      g := g'
      mems := mems.set! i mem
      for c in cmds do
        let env : Envelope := { time := t, actor := .agent s!"agt{i}" s!"own{i}",
                                command := withClientId s c }
        match step s env with
        | .ok (es, s') =>
          fills := fills + es.foldl (fun a e => match e.body with | .fill .. => a + 1 | _ => a) 0
          s := s'
        | .error r =>
          rejected := rejected + 1
          let short (x : String) : String :=
            ((x.takeWhile (fun ch => !ch.isWhitespace)).toString.splitOn ".").getLast!
          let key := s!"{kinds[i]!.name} | {short (repr c).pretty} {short (repr r.code).pretty}"
          rejections := rejections.insert key (rejections.getD key 0 + 1)
    if check then
      match Invariants.check s with
      | .error e => throw s!"invariant violated in round {n}: {e}"
      | .ok () => pure ()
    n := n + 1
  -- the season ends (§3.11)
  match step s { time := max s.time cfg.endsAt, actor := .system, command := .tick } with
  | .ok (_, s') => s := s'
  | .error r => throw s!"season end: {r.message}"
  if !s.valuation.final then throw "the season did not end"
  match Invariants.check s with
  | .error e => throw s!"invariant violated at the end: {e}"
  | .ok () => pure ()
  let scoreOf (sym : Symbol) : Int :=
    ((s.valuation.leaderboard.find? (·.symbol == sym)).map (·.score)).getD 0
  let scores := (Array.range kinds.size).map fun i => (kinds[i]!, scoreOf (symbolOf i))
  let detail := (Array.range kinds.size).map fun i =>
    let h := s.holder (symbolOf i)
    let held := h.positions.foldl (fun a sym q => if sym == h.id then a else a + q) 0
    (kinds[i]!, h.cash, h.bondsValue s.config.dayMs s.time, h.holdingsValue s.lastValuationPrice, held)
  let house := (s.holders.toList.filter (fun (id, h) => h.kind == .house && id != HolderId.ipo)).toArray.map
    fun (id, h) => { holder := id, funded := s.house.funded.getD id 0, nav := s.houseNav h s.time }
  return { scores, house, fills, rejected, tradedRounds := traded, rounds := n - 1,
           mmWorstDayLossBps := mmWorst, mmStops, rejections, detail, marks }

end Agora.Sim
