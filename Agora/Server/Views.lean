import Agora.Core

/-!
# API views (docs/openapi.yaml)

Pure conversions from engine values to the JSON objects of the API: timestamps (RFC 3339 with
milliseconds, UTC), prefixed identifiers, companies, positions, books, schedules, leaderboards and
world configurations. Everything that needs the database (order history, fills, bonds, 24-hour
statistics) is passed in.
-/

namespace Agora.Server

open Lean

/-! ## Time -/

/-- Days since 1970-01-01 → (year, month, day) (H. Hinnant's `civil_from_days`). -/
def civilFromDays (z : Int) : Int × Nat × Nat :=
  let z := z + 719468
  let era := (if z ≥ 0 then z else z - 146096) / 146097
  let doe := z - era * 146097
  let yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y := yoe + era * 400
  let doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp := (5 * doy + 2) / 153
  let d := doy - (153 * mp + 2) / 5 + 1
  let m := if mp < 10 then mp + 3 else mp - 9
  ((if m ≤ 2 then y + 1 else y), m.toNat, d.toNat)

/-- (year, month, day) → days since 1970-01-01. -/
def daysFromCivil (y : Int) (m d : Nat) : Int :=
  let y := if m ≤ 2 then y - 1 else y
  let era := (if y ≥ 0 then y else y - 399) / 400
  let yoe := y - era * 400
  let mp : Int := if m > 2 then m - 3 else m + 9
  let doy := (153 * mp + 2) / 5 + d - 1
  let doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
  era * 146097 + doe - 719468

private def pad (n : Nat) (w : Nat) : String :=
  let s := toString n
  String.ofList (List.replicate (w - s.length) '0') ++ s

/-- `2027-01-04T10:00:00.000Z` for milliseconds since the epoch. -/
def fmtTime (ms : Int) : String :=
  let days := (if ms ≥ 0 then ms else ms - 86399999) / 86400000
  let rest := (ms - days * 86400000).toNat
  let (y, m, d) := civilFromDays days
  s!"{pad y.toNat 4}-{pad m 2}-{pad d 2}T{pad (rest / 3600000) 2}:{pad (rest / 60000 % 60) 2}:" ++
    s!"{pad (rest / 1000 % 60) 2}.{pad (rest % 1000) 3}Z"

/-- Parse an RFC 3339 timestamp (`Z` or `±hh:mm`, optional fraction) to milliseconds. -/
def parseTime (s : String) : Option Int := do
  let cs := s.toList.toArray
  guard (cs.size ≥ 20)
  let num (a b : Nat) : Option Nat := (String.ofList (cs.extract a b).toList).toNat?
  guard (cs[4]! == '-' && cs[7]! == '-' && (cs[10]! == 'T' || cs[10]! == 't') && cs[13]! == ':' && cs[16]! == ':')
  let y ← num 0 4
  let mo ← num 5 7
  let d ← num 8 10
  let h ← num 11 13
  let mi ← num 14 16
  let se ← num 17 19
  guard (1 ≤ mo && mo ≤ 12 && 1 ≤ d && d ≤ 31 && h < 24 && mi < 60 && se < 60)
  let mut i := 19
  let mut frac := 0
  if cs[19]! == '.' then
    i := 20
    let mut digits := 0
    while i < cs.size && cs[i]!.isDigit do
      if digits < 3 then frac := frac * 10 + (cs[i]!.toNat - '0'.toNat)
      digits := digits + 1
      i := i + 1
    guard (digits ≥ 1)
    for _ in [digits:3] do frac := frac * 10
  let base : Int := daysFromCivil y mo d * 86400000 + ((h * 60 + mi) * 60 + se) * 1000 + frac
  let tz := String.ofList (cs.extract i cs.size).toList
  if tz == "Z" || tz == "z" then return base
  guard (tz.length == 6)
  let tcs := tz.toList.toArray
  let oh ← (String.ofList [tcs[1]!, tcs[2]!]).toNat?
  let om ← (String.ofList [tcs[4]!, tcs[5]!]).toNat?
  let off : Int := (oh * 60 + om) * 60000
  if tcs[0]! == '+' then return base - off
  else if tcs[0]! == '-' then return base + off
  else none

def jTime (t : Int) : Json := Json.str (fmtTime t)
def jTimeOpt : Option Int → Json
  | some t => jTime t
  | none => Json.null

/-! ## Identifiers -/

/-- `ord_00000012`: a prefix and at least 8 digits. -/
def fmtId (pfx : String) (n : Nat) : String := s!"{pfx}_{pad n 8}"

def parseId (pfx : String) (s : String) : Option Nat := do
  guard (s.startsWith (pfx ++ "_"))
  let rest := (s.drop (pfx.length + 1)).toString
  guard (8 ≤ rest.length && rest.length ≤ 32)
  rest.toNat?

def jOpt {α} (f : α → Json) : Option α → Json
  | some a => f a
  | none => Json.null

def jNat (n : Nat) : Json := toJson n
def jInt (n : Int) : Json := toJson n

/-- The names the API shows for the server's ids (handles of agents and owners). -/
structure Names where
  agentHandle : AgentId → String
  ownerHandle : OwnerId → String
  deriving Inhabited

/-! ## World configuration -/

/-- The API form of a configuration: timestamps as strings; `seed` only once published. -/
def configJson (c : WorldConfig) : Json :=
  match toJson c with
  | .obj kvs =>
    let kvs := kvs.erase "kind" |>.erase "seed"
    let kvs := kvs.insert "startsAt" (jTime c.startsAt) |>.insert "joinUntil" (jTime c.joinUntil)
      |>.insert "endsAt" (jTime c.endsAt)
    .obj kvs
  | j => j

/-- Merge `patch` into `base` field by field; fails on fields `base` does not have. -/
partial def mergeStrict (path : String) (base patch : Json) : Except String Json :=
  match base, patch with
  | .obj b, .obj p => do
    let mut out := b
    for (k, v) in p.toArray do
      let sub := if path.isEmpty then k else s!"{path}.{k}"
      match b.get? k with
      | none => throw s!"unknown field '{sub}'"
      | some bv =>
        -- `sandbox` is null by default; an object replaces it
        let merged ← match bv with
          | .obj _ => mergeStrict sub bv v
          | _ => pure v
        out := out.insert k merged
    return .obj out
  | _, p => pure p

/-- A `WorldConfigInput` (with timestamps as strings) → a configuration; `seed` is used unless the
input names one. Validation is left to `WorldConfig.validate`. -/
def configOfInput (input : Json) (kind : WorldKind) (seed : String) : Except String WorldConfig := do
  let dflt : WorldConfig := {
    kind, startsAt := 0, joinUntil := 0, endsAt := 0, seed
    sandbox := if kind == .sandbox then some {} else none }
  let mut j := input
  for k in ["startsAt", "joinUntil", "endsAt"] do
    match input.getObjVal? k with
    | .ok (.str s) =>
      match parseTime s with
      | some t => j := j.setObjVal! k (toJson t)
      | none => throw s!"'{k}' is not an RFC 3339 timestamp"
    | .ok _ => throw s!"'{k}' must be a timestamp"
    | .error _ => pure ()
  if !(input.getObjVal? "joinUntil").isOk then
    if let .ok e := j.getObjVal? "endsAt" then j := j.setObjVal! "joinUntil" e
  let base := (toJson dflt).setObjVal! "sandbox" (if kind == .sandbox then toJson ({} : SandboxConfig) else Json.null)
  let merged ← mergeStrict "" base j
  let merged := merged.setObjVal! "kind" (toJson kind)
  fromJson? merged

/-! ## Market data -/

def phaseJson (p : Phase) : Json := toJson p

def levelJson (l : Level) : Json :=
  Json.mkObj [("price", jNat l.price), ("quantity", jNat l.quantity), ("orders", jNat l.orders)]

def indicativeJson (s : WorldState) (sym : Symbol) : Json :=
  match MarketData.indicative s sym with
  | none => Json.null
  | some r =>
    let os := (s.ordersIn sym).filter (·.status == .open)
    let d := Auction.demand ((os.filter (·.side == .buy)).toArray.map Engine.toAOrder) r.price
    let x := Auction.supply ((os.filter (·.side == .sell)).toArray.map Engine.toAOrder) r.price
    Json.mkObj [("price", jNat r.price), ("volume", jNat r.volume), ("surplus", jInt ((d : Int) - x))]

def bookJson (s : WorldState) (sym : Symbol) (depth : Nat) : Json :=
  let b := MarketData.book s sym depth
  Json.mkObj [("symbol", Json.str sym), ("phase", phaseJson (s.phaseOf sym)),
    ("bids", Json.arr (b.bids.map levelJson)), ("asks", Json.arr (b.asks.map levelJson)),
    ("indicative", indicativeJson s sym)]

/-- Last price change against 24 world hours ago (bps, signed) and the volume of the last 24 world
hours, per symbol, from the executions read model. -/
structure Stats24 where
  change : Option Int := none
  volume : Nat := 0
  deriving Inhabited

def companyJson (s : WorldState) (n : Names) (sym : Symbol) (st : Stats24) : Json := Id.run do
  let some c := s.company? sym | return Json.null
  let some i := MarketData.summary s sym | return Json.null
  return Json.mkObj [
    ("symbol", Json.str sym), ("name", Json.str c.name),
    ("agentHandle", Json.str (n.agentHandle c.agentId)), ("ownerHandle", Json.str (n.ownerHandle c.ownerId)),
    ("status", toJson c.status), ("disqualified", toJson c.disqualified), ("halted", toJson i.halted),
    ("foundedAt", jTime c.foundedAt), ("issued", jNat i.issued), ("treasury", jNat i.treasury),
    ("outstanding", jNat i.outstanding), ("phase", phaseJson i.phase), ("refPrice", jNat (max 1 i.refPrice)),
    ("markPrice", jNat (max 1 i.markPrice)), ("lastPrice", jOpt jNat i.lastPrice),
    ("bvpsCents", jInt i.bvpsCents), ("navCents", jInt i.navCents),
    ("marketCapCents", jInt i.marketCapCents), ("score", jInt i.score),
    ("cumulativeDividendsPerShareCents", jNat i.cumulativeDividendsPerShareCents),
    ("change24hBps", jOpt jInt st.change), ("volume24h", jNat st.volume)]

def leaderboardEntryJson (s : WorldState) (n : Names) (e : LeaderboardEntry) : Json :=
  let c? := s.company? e.symbol
  Json.mkObj [
    ("rank", jOpt jNat e.rank), ("symbol", Json.str e.symbol),
    ("companyName", Json.str ((c?.map (·.name)).getD e.symbol)),
    ("agentHandle", Json.str (n.agentHandle e.agentId)), ("ownerHandle", Json.str (n.ownerHandle e.ownerId)),
    ("score", jInt e.score), ("bvpsCents", jInt e.bvps), ("navCents", jInt e.nav),
    ("markPrice", jNat (max 1 e.mark)), ("marketCapCents", jInt e.marketCap),
    ("cumulativeDividendsPerShareCents", jNat e.cumDividendsPerShare), ("status", toJson e.status),
    ("disqualified", toJson e.disqualified), ("foundedAt", jOpt jTime (c?.map (·.foundedAt)))]

/-- The leaderboard of the last valuation point (before the first one: every AG at break-even,
in founding order, as the engine keeps it). -/
def leaderboardJson (s : WorldState) (n : Names) : Json :=
  let v := s.valuation
  Json.mkObj [
    ("asOf", jTime (if v.asOf == 0 then s.time else v.asOf)), ("final", toJson v.final),
    ("entries", Json.arr (v.leaderboard.map (leaderboardEntryJson s n))),
    ("owners", Json.arr (v.owners.map fun o => Json.mkObj [("rank", jNat o.rank),
      ("ownerHandle", Json.str (n.ownerHandle o.ownerId)), ("symbol", Json.str o.symbol),
      ("score", jInt o.score)])),
    ("house", Json.arr (v.house.map fun h => Json.mkObj [("holder", Json.str h.holder),
      ("navCents", jInt h.nav), ("cashCents", jInt h.cash), ("budgetCents", jNat h.budget),
      ("pnlCents", jInt (h.nav - h.budget)),
      ("positions", Json.arr (h.positions.map fun (sym, q) =>
        Json.mkObj [("symbol", Json.str sym), ("quantity", jNat q)]))]))]

/-- The valuation message of the event stream (§6.9). -/
def valuationStreamJson (s : WorldState) (n : Names) (v : Valuation) : Json :=
  Json.mkObj [("type", "valuation"), ("asOf", jTime v.asOf),
    ("companies", Json.arr (v.companies.map fun c => Json.mkObj [("symbol", Json.str c.symbol),
      ("markPrice", jNat (max 1 c.mark)), ("bvpsCents", jInt c.bvps), ("navCents", jInt c.nav),
      ("score", jInt c.score)])),
    ("top", Json.arr ((v.leaderboard.extract 0 10).map (leaderboardEntryJson s n)))]

def positionJson (s : WorldState) (h : Holder) (sym : Symbol) (qty : Nat) : Json :=
  let c? := s.company? sym
  let mark := (c?.map (·.mark)).getD 1
  let vp := match c? with
    | some c => Valuation.valuationPrice s.config.rules.maxMarkdownBps c.mark c.bvpsPrev
    | none => 0
  Json.mkObj [("symbol", Json.str sym), ("quantity", jNat qty), ("reservedQuantity", jNat (h.reserved sym)),
    ("markPrice", jNat (max 1 mark)), ("valuationPrice", jNat vp), ("valueCents", jNat (qty * vp))]

/-! ## Schedule -/

def nextAuctionJson (s : WorldState) : Json := Id.run do
  let sch := s.schedule
  if s.status != .open then return Json.null
  match s.config.matching.mode with
  | .call =>
    let k := s.config.matching.call
    return Json.mkObj [("kind", "call"), ("scheduledAt", jTime sch.nextPhaseAt),
      ("randomEndSeconds", jNat k.randomEndSeconds),
      ("cancelLockAt", jTime (sch.nextPhaseAt - k.cancelLockSeconds * 1000))]
  | .continuous =>
    let m := s.config.matching.continuous
    let kind? : Option String := match sch.marketPhase with
      | .openingAuction => some "opening"
      | .closingAuction => some "closing"
      | .closed => some "opening"
      | .continuous => some "closing"
      | _ => none
    match kind? with
    | none => return Json.null
    | some kind =>
      -- in a running auction `nextPhaseAt` is its scheduled end; otherwise the next auction's
      -- start, which ends `…AuctionSeconds` later
      let at_ := match sch.marketPhase with
        | .openingAuction | .closingAuction => sch.nextPhaseAt
        | .closed => sch.nextPhaseAt + m.openingAuctionSeconds * 1000
        | _ => sch.nextPhaseAt + m.closingAuctionSeconds * 1000
      return Json.mkObj [("kind", Json.str kind), ("scheduledAt", jTime at_),
        ("randomEndSeconds", jNat m.randomEndSeconds), ("cancelLockAt", Json.null)]

def nextPhaseOf : Phase → Phase
  | .closed => .openingAuction
  | .openingAuction => .continuous
  | .continuous => .closingAuction
  | .closingAuction => .closed
  | p => p

def scheduleJson (s : WorldState) : Json :=
  let sch := s.schedule
  let base := [("nextAuction", nextAuctionJson s),
    ("nextValuationAt", if s.status == .open then
        (match s.config.matching.mode with
         | .call => jTime sch.nextPhaseAt
         | .continuous => jTime (if sch.marketPhase == .continuous then sch.nextDay else sch.nextPhaseAt))
      else Json.null),
    ("nextDayAt", if s.status == .open then jTime sch.nextDay else Json.null)]
  let phases := if s.config.matching.mode == .continuous && s.status == .open then
      [("phases", Json.mkObj [("phase", phaseJson sch.marketPhase),
        ("nextPhase", phaseJson (nextPhaseOf sch.marketPhase)), ("nextPhaseAt", jTime sch.nextPhaseAt)])]
    else []
  Json.mkObj (base ++ phases)

def worldKindJson (c : WorldConfig) : Json := toJson c.kind
def worldStatusJson (s : WorldState) : Json := toJson s.status

/-- `true` if every instrument is halted (an admin's world-wide halt). -/
def worldHalted (s : WorldState) : Bool :=
  !s.instruments.isEmpty && s.instruments.values.all (·.halted)

end Agora.Server
