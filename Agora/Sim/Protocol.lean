import Agora.Sim.Season

/-!
# The simulation protocol and its pass criteria (docs/design.md §3.14)

Mixes of strategies over the AGs of a season:

- **uniform**: the strategies assigned round-robin to the AGs;
- **one against the field** for each strategy `s`: AG 0 plays `s`, the others are drawn
  uniformly (per seed) from the other strategies;
- **equilibrium** for each `s ≠ exploit-house`: AG 0 plays `s`, the others play
  `exploit-house` (the suspected equilibrium "bonds plus harvesting house agents").

Every mix runs over the same seeds. Per mix and strategy, the sample is one value per seed: the
mean final score of that strategy's AGs in that season. Means get percentile-bootstrap 95 %
intervals; differences between two strategies are paired by seed.

The criteria:

1. **No dominant strategy**: no strategy has, in every mix in which it plays, the highest mean
   score, at least 25 bps above the next strategy, with the lower bound of the interval of that
   difference above 0.
2. **Activity pays**: in the uniform mix and in every equilibrium mix, the best active strategy's
   mean score is at least 50 bps above bonds-only, with the lower bound of the interval of the
   difference above 0. Where bonds-only does not play in a mix, its scores in the uniform mix of
   the same seeds are the reference (a bonds-only AG's score does not depend on the others).
-/

namespace Agora.Sim

open Std

/-- The suspected equilibrium strategy (§3.14). -/
def equilibriumKind : Kind := .exploitHouse

inductive MixKind where
  | uniform
  | oneAgainstField (s : Kind)
  | equilibrium (s : Kind)
  deriving Repr, BEq, Inhabited

def MixKind.name : MixKind → String
  | .uniform => "uniform"
  | .oneAgainstField s => s!"one-against-field:{s}"
  | .equilibrium s => s!"equilibrium:{s}"

/-- The assignment of strategies to `n` AGs in a mix, for one seed. -/
def assignment (kinds : Array Kind) (n : Nat) (m : MixKind) (seed : Nat) : Array Kind :=
  match m with
  | .uniform => (Array.range n).map fun i => kinds[i % kinds.size]!
  | .equilibrium s => (Array.range n).map fun i => if i == 0 then s else equilibriumKind
  | .oneAgainstField s => Id.run do
    let rest := kinds.filter (· != s)
    let mut g := Prng.ofWords (UInt64.ofNat seed) 0xF1E1D 3 5
    let mut out := #[s]
    for _ in [1:n] do
      let (j, g') := g.below rest.size
      g := g'
      out := out.push rest[j]!
    return out

/-- The mixes of the protocol for a list of strategies. -/
def mixes (kinds : Array Kind) : Array MixKind :=
  #[MixKind.uniform] ++ kinds.map .oneAgainstField ++
    (kinds.filter (· != equilibriumKind)).map .equilibrium

/-! ## Statistics -/

def mean (xs : Array Float) : Float :=
  if xs.isEmpty then 0 else xs.foldl (· + ·) 0 / xs.size.toFloat

/-- The percentile-bootstrap 95 % interval of the mean of `xs`, with `b` resamples drawn from a
fixed PRNG (so that every report is reproducible). -/
def bootstrap (xs : Array Float) (b : Nat := 2000) (salt : Nat := 0) : Float × Float := Id.run do
  if xs.isEmpty then return (0, 0)
  let mut g := Prng.ofWords 0xB0075 (UInt64.ofNat salt) 17 19
  let mut ms : Array Float := #[]
  for _ in [0:b] do
    let mut acc := 0.0
    for _ in [0:xs.size] do
      let (j, g') := g.below xs.size
      g := g'
      acc := acc + xs[j]!
    ms := ms.push (acc / xs.size.toFloat)
  let sorted := ms.qsort (· < ·)
  let lo := sorted[(b * 25) / 1000]!
  let hi := sorted[min (b - 1) ((b * 975) / 1000)]!
  return (lo, hi)

/-- Summary of one strategy in one mix. -/
structure Cell where
  kind : Kind
  /-- One value per seed (the mean score of the strategy's AGs in that season); `none` for seeds
  in which the strategy did not play. -/
  perSeed : Array (Option Float)
  mean : Float
  lo : Float
  hi : Float
  deriving Inhabited

/-- Per-seed values of a strategy in a mix. -/
def perSeed (results : Array SeasonResult) (k : Kind) : Array (Option Float) :=
  results.map fun r =>
    let xs := (r.scores.filter (·.1 == k)).map (fun x => Float.ofInt x.2)
    if xs.isEmpty then none else some (mean xs)

def cellOf (results : Array SeasonResult) (k : Kind) (salt : Nat) : Option Cell :=
  let ps := perSeed results k
  let xs := ps.filterMap id
  if xs.isEmpty then none
  else
    let (lo, hi) := bootstrap xs (salt := salt)
    some { kind := k, perSeed := ps, mean := mean xs, lo, hi }

/-- The paired differences `a − b` over the seeds where both have a value. -/
def diffs (a b : Array (Option Float)) : Array Float :=
  (a.zip b).filterMap fun (x, y) => match x, y with
    | some x, some y => some (x - y)
    | _, _ => none

structure MixResult where
  mix : MixKind
  cells : Array Cell
  results : Array SeasonResult
  deriving Inhabited

/-- The strategies of a mix by mean score, best first. -/
def MixResult.ranked (m : MixResult) : Array Cell := m.cells.qsort (fun a b => a.mean > b.mean)

structure DomCheck where
  mix : String
  best : Kind
  next : Option Kind
  diff : Float
  lo : Float
  /-- The best strategy leads by ≥ 25 bps with the interval above 0. -/
  dominates : Bool
  deriving Inhabited

structure ActCheck where
  mix : String
  best : Kind
  diff : Float
  lo : Float
  hi : Float
  pass : Bool
  deriving Inhabited

structure Verdict where
  /-- Per mix: who leads and by how much. -/
  dom : Array DomCheck
  /-- Strategies that lead every mix they play in by ≥ 25 bps (criterion 1 fails if any). -/
  dominant : Array Kind
  act : Array ActCheck
  noDominant : Bool
  activityPays : Bool
  deriving Inhabited

def Verdict.pass (v : Verdict) : Bool := v.noDominant && v.activityPays

/-- Evaluate the criteria of §3.14 on the results of all mixes. -/
def evaluate (kinds : Array Kind) (ms : Array MixResult) : Verdict := Id.run do
  let mut dom : Array DomCheck := #[]
  for (m, mi) in ms.zipIdx do
    let r := m.ranked
    let some best := r[0]? | continue
    match r[1]? with
    | none => dom := dom.push { mix := m.mix.name, best := best.kind, next := none, diff := 0, lo := 0,
                                dominates := true }
    | some nx =>
      let ds := diffs best.perSeed nx.perSeed
      let (lo, _) := bootstrap ds (salt := 1000 + mi)
      let d := best.mean - nx.mean
      dom := dom.push { mix := m.mix.name, best := best.kind, next := some nx.kind, diff := d, lo,
                        dominates := d ≥ 25 && lo > 0 }
  let mut dominant := #[]
  for k in kinds do
    let plays := ms.filter fun m => m.cells.any (·.kind == k)
    if plays.isEmpty then continue
    let leadsAll := plays.all fun m =>
      (dom.find? (·.mix == m.mix.name)).any fun d => d.best == k && d.dominates
    if leadsAll then dominant := dominant.push k
  -- activity pays
  let uniform? := ms.find? (·.mix == .uniform)
  let bondsRef : Array (Option Float) := match uniform? with
    | some u => perSeed u.results .bondsOnly
    | none => #[]
  let mut act := #[]
  for (m, mi) in ms.zipIdx do
    let relevant := match m.mix with
      | .uniform | .equilibrium _ => true
      | _ => false
    if !relevant then continue
    let active := m.ranked.filter (·.kind != .bondsOnly)
    let some best := active[0]? | continue
    let ref := match m.cells.find? (·.kind == .bondsOnly) with
      | some c => c.perSeed
      | none => bondsRef
    let ds := diffs best.perSeed ref
    let (lo, hi) := bootstrap ds (salt := 2000 + mi)
    let d := mean ds
    act := act.push { mix := m.mix.name, best := best.kind, diff := d, lo, hi, pass := d ≥ 50 && lo > 0 }
  return { dom, dominant, act, noDominant := dominant.isEmpty, activityPays := act.all (·.pass) }

/-! ## Report -/

def fmt1 (x : Float) : String :=
  let r := (x * 10).round / 10
  let s := toString r
  -- `Float.toString` prints many digits; keep one decimal
  match s.splitOn "." with
  | [a, b] => a ++ "." ++ (b.take 1).toString
  | _ => s

/-- The markdown report of one protocol run. -/
def report (kinds : Array Kind) (ms : Array MixResult) (v : Verdict) : String := Id.run do
  let mut out := ""
  out := out ++ "| mix | " ++ " | ".intercalate (kinds.map (·.name)).toList ++ " |\n"
  out := out ++ "|---|" ++ String.join (kinds.map (fun _ => "---:|")).toList ++ "\n"
  for m in ms do
    let mut row := s!"| {m.mix.name} |"
    for k in kinds do
      match m.cells.find? (·.kind == k) with
      | some c => row := row ++ s!" {fmt1 c.mean} [{fmt1 c.lo}, {fmt1 c.hi}] |"
      | none => row := row ++ " |"
    out := out ++ row ++ "\n"
  out := out ++ "\n**Criterion 1 (no dominant strategy):** " ++
    (if v.noDominant then "pass" else s!"FAIL — dominant: {v.dominant.map (·.name)}") ++ "\n\n"
  out := out ++ "| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |\n|---|---|---|---:|---:|---|\n"
  for d in v.dom do
    out := out ++ s!"| {d.mix} | {d.best} | {(d.next.map Kind.name).getD "–"} | {fmt1 d.diff} | {fmt1 d.lo} | {if d.dominates then "yes" else "no"} |\n"
  out := out ++ "\n**Criterion 2 (activity pays):** " ++ (if v.activityPays then "pass" else "FAIL") ++ "\n\n"
  out := out ++ "| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |\n|---|---|---:|---|---|\n"
  for a in v.act do
    out := out ++ s!"| {a.mix} | {a.best} | {fmt1 a.diff} | [{fmt1 a.lo}, {fmt1 a.hi}] | {if a.pass then "yes" else "no"} |\n"
  return out

end Agora.Sim
