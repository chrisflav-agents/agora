import Agora.Sim
import Agora.Server.Views

/-!
# `agora simulate`: the strategy simulation of docs/design.md §3.14

```
agora simulate [--seeds 50] [--days 56] [--ags 20] [--threads 8]
               [--strategies bonds-only,exploit-house,…] [--mixes uniform,field,equilibrium]
               [--levers levers.json] [--out report.md] [--smoke]
```

Runs the protocol of §3.14 (docs/economics.md) and prints a markdown report: the mean final score
of every strategy in every mix with its 95 % bootstrap interval, and both pass criteria. The exit
code is 0 if both criteria hold, 2 otherwise. `--levers` names a JSON document in the shape of a
`WorldConfigInput` (only `economics`, `rules` and `house` fields are meaningful) that is merged
into the default configuration, so that the levers of §3.14 can be tried without rebuilding.
`--smoke` is the quick version run in CI: 2 seeds, 3-day seasons, 10 AGs, all mixes, no pass
criteria. Seasons run in parallel on `--threads` threads; the results do not depend on it.
-/

namespace Agora.Server.Simulate

open Lean Agora.Sim

structure Options where
  seeds : Nat := 50
  days : Nat := 56
  ags : Nat := 20
  threads : Nat := 8
  kinds : Array Kind := Kind.all
  mixKinds : List String := ["uniform", "field", "equilibrium"]
  levers : Option String := none
  out : Option String := none
  smoke : Bool := false
  detail : Bool := false

/-- The default configuration with the levers merged in. -/
def baseConfig (levers : Option Json) : Except String WorldConfig := do
  let dflt : WorldConfig := { startsAt := 0, joinUntil := 0, endsAt := 0, seed := seedOf 0 }
  match levers with
  | none => pure dflt
  | some j =>
    let merged ← mergeStrict "" (toJson dflt) j
    fromJson? merged

def runAll (base : WorldConfig) (o : Options) (mixes : Array MixKind) :
    IO (Array MixResult) := do
  -- every (mix, seed) pair is one season
  let jobs : Array (Nat × Nat) := (Array.range mixes.size).flatMap fun m =>
    (Array.range o.seeds).map fun sd => (m, sd + 1)
  let start ← IO.monoMsNow
  -- `threads` workers take the seasons in order; the results do not depend on the scheduling
  let next ← IO.mkRef 0
  let worker : IO (Array (Nat × SeasonResult)) := do
    let mut out := #[]
    repeat
      let i ← next.modifyGet fun i => (i, i + 1)
      if i ≥ jobs.size then break
      let (m, sd) := jobs[i]!
      match runSeason base o.days sd (assignment o.kinds o.ags mixes[m]! sd) with
      | .ok r => out := out.push (i, r)
      | .error e => throw (IO.userError s!"season {sd} of {mixes[m]!.name}: {e}")
      if (i + 1) % 50 == 0 then
        IO.eprintln s!"  {i + 1}/{jobs.size} seasons started or done, {((← IO.monoMsNow) - start) / 1000} s"
    return out
  let tasks ← (List.range o.threads).mapM fun _ => IO.asTask worker .dedicated
  let mut results : Array (Option SeasonResult) := jobs.map fun _ => none
  for t in tasks do
    for (i, r) in ← IO.ofExcept t.get do results := results.set! i (some r)
  return (Array.range mixes.size).map fun m =>
    let rs := ((jobs.zip results).filter (·.1.1 == m)).filterMap (·.2)
    let cells := (o.kinds.zipIdx.filterMap fun (k, ki) => cellOf rs k (m * 100 + ki))
    { mix := mixes[m]!, cells, results := rs }

/-- The marks against book values at the world-day ends of all seasons (§3.4.2). -/
def markSummary (ms : Array MixResult) : String :=
  let m := ms.foldl (fun a mr => mr.results.foldl (fun a r => a.add r.marks) a) ({} : MarkStats)
  if m.samples == 0 then "" else
  let pct (k : Nat) : String := s!"{(k * 1000 / m.samples : Nat) / 10}.{(k * 1000 / m.samples : Nat) % 10} %"
  s!"\nMarks at the world-day ends ({m.samples} samples): on average {m.gapBps / m.samples} bps " ++
    s!"from the previous book value; {pct m.above} above book, {pct m.belowFloor} below the markdown floor, " ++
    s!"{pct m.aboveCap} above the markup cap.\n"

/-- The house funds' worst outcome over all seasons: funded budget and the largest loss. -/
def houseSummary (ms : Array MixResult) : String := Id.run do
  let mut worst : Std.TreeMap HolderId (Nat × Int) := {}
  let mut total : Std.TreeMap HolderId (Int × Nat) := {}
  for m in ms do
    for r in m.results do
      for h in r.house do
        let loss : Int := h.funded - h.nav
        let (f, l) := worst.getD h.holder (0, 0)
        worst := worst.insert h.holder (max f h.funded, max l loss)
        let (sum, n) := total.getD h.holder (0, 0)
        total := total.insert h.holder (sum + loss, n + 1)
  let mut out := "| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |\n|---|---:|---:|---:|\n"
  for (h, (f, l)) in worst do
    let (sum, n) := total.getD h (0, 1)
    out := out ++ s!"| {h} | {formatCents f} | {formatCents (sum / n)} | {formatCents l} |\n"
  return out

/-- Rejected agent commands per season, by strategy, command and error code. -/
def rejectionSummary (ms : Array MixResult) : String := Id.run do
  let mut tally : Std.TreeMap String Nat := {}
  let mut seasons := 0
  for m in ms do
    for r in m.results do
      seasons := seasons + 1
      for (k, n) in r.rejections do tally := tally.insert k (tally.getD k 0 + n)
  let mut out := "| strategy | command and code | per season |\n|---|---|---:|\n"
  for (k, n) in tally do
    out := out ++ s!"| {k} | {n / max 1 seasons} |\n"
  return out

def parse (args : List String) : Except String Options := do
  let mut o : Options := {}
  let mut rest := args
  while !rest.isEmpty do
    match rest with
    | "--detail" :: tl =>
      o := { o with detail := true }
      rest := tl
    | "--smoke" :: tl =>
      o := { o with smoke := true, seeds := 2, days := 3, ags := 10 }
      rest := tl
    | k :: v :: tl =>
      let num (what : String) : Except String Nat :=
        match v.toNat? with
        | some n => if n > 0 then pure n else throw s!"{what} must be positive"
        | none => throw s!"{what} must be a number"
      match k with
      | "--seeds" => o := { o with seeds := ← num k }
      | "--days" => o := { o with days := ← num k }
      | "--ags" => o := { o with ags := ← num k }
      | "--threads" => o := { o with threads := ← num k }
      | "--strategies" =>
        let ks ← (v.splitOn ",").mapM fun s => match Kind.ofName? s with
          | some k => pure k
          | none => throw s!"unknown strategy {s}; known: {Kind.all.map (·.name)}"
        o := { o with kinds := ks.toArray }
      | "--mixes" => o := { o with mixKinds := v.splitOn "," }
      | "--levers" => o := { o with levers := some v }
      | "--out" => o := { o with out := some v }
      | _ => throw s!"unknown option {k}"
      rest := tl
    | [k] => throw s!"option {k} needs a value"
    | [] => rest := []
  return o

def run (args : List String) : IO UInt32 := do
  let o ← IO.ofExcept ((parse args).mapError IO.userError)
  let leverJson ← match o.levers with
    | some f => do
      let txt ← IO.FS.readFile f
      pure (some (← IO.ofExcept ((Json.parse txt).mapError IO.userError)))
    | none => pure none
  let base ← IO.ofExcept ((baseConfig leverJson).mapError IO.userError)
  let mixes := (mixes o.kinds).filter fun m => match m with
    | .uniform => o.mixKinds.contains "uniform"
    | .oneAgainstField _ => o.mixKinds.contains "field"
    | .equilibrium _ => o.mixKinds.contains "equilibrium" && o.kinds.contains equilibriumKind
  IO.eprintln s!"agora simulate: {mixes.size} mixes × {o.seeds} seeds, {o.ags} AGs, {o.days}-day seasons"
  let start ← IO.monoMsNow
  let ms ← runAll base o mixes
  let secs := ((← IO.monoMsNow) - start) / 1000
  let v := evaluate o.kinds ms
  let seasons := ms.foldl (fun a m => a + m.results.size) 0
  let fills := ms.foldl (fun a m => m.results.foldl (fun a r => a + r.fills) a) 0
  let rej := ms.foldl (fun a m => m.results.foldl (fun a r => a + r.rejected) a) 0
  let rounds := ms.foldl (fun a m => m.results.foldl (fun a r => a + r.rounds) a) 0
  let traded := ms.foldl (fun a m => m.results.foldl (fun a r => a + r.tradedRounds) a) 0
  let txt := s!"Seasons: {seasons} ({o.seeds} seeds, {o.ags} AGs, {o.days} days), {secs} s; " ++
    s!"{fills} fills, {rej} rejected agent commands; {traded} of {rounds} call rounds had executions.\n\n" ++
    "Mean final score (bps) with 95 % bootstrap interval:\n\n" ++ report o.kinds ms v ++
    markSummary ms ++
    "\nHouse funds over all seasons (loss = budget − final NAV):\n\n" ++ houseSummary ms ++
    "\nRejected agent commands per season, by strategy and reason:\n\n" ++ rejectionSummary ms
  IO.println txt
  if o.detail then
    for m in ms do
      IO.println s!"\n{m.mix.name}, seed 1: strategy, cash, bonds, holdings value, shares held"
      if let some r := m.results[0]? then
        for (k, c, b, hv, n) in r.detail do
          IO.println s!"  {k}: {formatCents c} {formatCents b} {formatCents hv} {n}"
  if let some f := o.out then IO.FS.writeFile f txt
  if o.smoke then return 0
  return if v.pass then 0 else 2

end Agora.Server.Simulate
