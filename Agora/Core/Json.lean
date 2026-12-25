import Lean.Data.Json
import Agora.Core.Step

/-!
# JSON encoding of state, commands and events (docs/design.md §5.5, §5.9)

Field names are the Lean field names (camelCase, as in the API). Ordered maps are encoded as
arrays of `[key, value]` pairs in key order, so equal states have byte-equal encodings. The PRNG
state is four 16-digit hex words (beyond JSON's safe integer range otherwise).

An event is one object: `seq`, `time`, `type` (e.g. `"OrderAccepted"`), `v` (the schema
version, 1) and the event's fields. Decoding dispatches on `type` and `v`; a later version adds a
case and keeps decoding every earlier one, because the event log is never rewritten.
-/

namespace Agora

open Lean Std

instance [ToJson α] [ToJson β] [Ord α] : ToJson (TreeMap α β compare) where
  toJson m := Json.arr (m.toArray.map fun (k, v) => Json.arr #[toJson k, toJson v])

instance [FromJson α] [FromJson β] [Ord α] : FromJson (TreeMap α β compare) where
  fromJson? j := do
    let arr ← j.getArr?
    let mut m : TreeMap α β compare := {}
    for e in arr do
      let pair ← e.getArr?
      if pair.size != 2 then throw "expected a [key, value] pair"
      m := m.insert (← fromJson? pair[0]!) (← fromJson? pair[1]!)
    return m

instance : ToJson Prng := ⟨fun g => toJson g.toHex⟩
instance : FromJson Prng where
  fromJson? j := do
    let a : Array String ← fromJson? j
    match Prng.ofHex a with
    | some g => pure g
    | none => throw "invalid PRNG state"

deriving instance ToJson, FromJson for Band
deriving instance ToJson, FromJson for MatchingMode, WorldKind, ClockMode, ClockConfig, CallConfig,
  ContinuousConfig, MatchingConfig, BondRate, EconomicsConfig, RulesConfig, MarketMakerConfig,
  NoiseTradersConfig, FundamentalConfig, HouseConfig, SandboxConfig, ConfigPatch, WorldConfig
deriving instance ToJson, FromJson for HolderKind, Bond, Holder, CompanyStatus, PendingDividend,
  Company, HoldingsNotice, CompanyValuation, LeaderboardEntry, OwnerEntry, HouseEntry, Valuation,
  MaturityKey, Side, OrderType, TimeInForce, OrderStatus, Order, Phase, BookKey, Execution,
  VolatilityAuction, Instrument, WorldStatus, BumpKey, PendingKey, PendingAction, ClientKey,
  Schedule, HouseState, IdCounters, WorldState
deriving instance ToJson, FromJson for Actor, PlaceOrder, Command, Envelope, ErrorCode
deriving instance ToJson, FromJson for CancelReason, TransferReason, RedemptionReason,
  DividendPayment, AuctionKind, CurvePoint,
  ScheduleUpdate, EventBody

/-- The current version of events. It changes with the format of an event and also whenever the
engine would decide the same commands differently (2: the house agents of §5.8 and their budgets; 3: holdings valued at
the mark within a floor and a cap around book value, §3.4.2; 4: the cross-holding limit, §3.9 rule 2a),
so that a world recorded by an older engine is refused instead of being re-decided differently
(`Store.checkEventVersion`). -/
def eventVersion : Nat := 4

private def capitalize (s : String) : String :=
  match s.toList with
  | c :: cs => String.ofList (c.toUpper :: cs)
  | [] => s

private def decapitalize (s : String) : String :=
  match s.toList with
  | c :: cs => String.ofList (c.toLower :: cs)
  | [] => s

def Event.toJson (e : Event) : Json :=
  let header : List (String × Json) :=
    [("seq", Lean.toJson e.seq), ("time", Lean.toJson e.time)]
  match Lean.toJson e.body with
  | .obj kvs =>
    match kvs.toArray with
    | #[(ctor, .obj fields)] =>
      Json.mkObj (header ++ [("type", Json.str (capitalize ctor)), ("v", Lean.toJson eventVersion)] ++
        fields.toArray.toList)
    | _ => Json.mkObj (header ++ [("v", Lean.toJson eventVersion), ("body", .obj kvs)])
  | .str ctor => Json.mkObj (header ++ [("type", Json.str (capitalize ctor)), ("v", Lean.toJson eventVersion)])
  | j => Json.mkObj (header ++ [("v", Lean.toJson eventVersion), ("body", j)])

def Event.fromJson? (j : Json) : Except String Event := do
  let seq ← j.getObjValAs? Nat "seq"
  let time ← j.getObjValAs? Int "time"
  let v ← j.getObjValAs? Nat "v"
  if v != eventVersion then
    throw s!"event version {v} is not the version {eventVersion} of this engine, which decides commands differently"
  let ty ← j.getObjValAs? String "type"
  let fields ← match j with
    | .obj kvs => pure (kvs.toArray.filter fun (k, _) => !["seq", "time", "type", "v"].contains k)
    | _ => throw "an event is an object"
  let ctor := decapitalize ty
  let bodyJson := if fields.isEmpty then Json.str ctor
    else Json.mkObj [(ctor, Json.mkObj fields.toList)]
  let body ← Lean.fromJson? bodyJson
  return { seq, time, body }

instance : ToJson Event := ⟨Event.toJson⟩
instance : FromJson Event := ⟨Event.fromJson?⟩

/-- The canonical encoding of a state (used for snapshots and the replay check I11). -/
def WorldState.encode (s : WorldState) : String := (toJson s).compress

def WorldState.decode (str : String) : Except String WorldState := do
  fromJson? (← Json.parse str)

end Agora
