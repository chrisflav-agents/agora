import Agora.Server.Runtime
import Agora.Server.Identity
import Agora.Server.Auth
import Agora.Server.Oidc

/-!
# API foundations (docs/design.md §6.1, §6.6–§6.8, §6.11)

The application context, requests and responses independent of the HTTP library, problem details,
strict validation of request bodies and query parameters, bearer authentication and the
token-bucket rate limits.
-/

namespace Agora.Server.Api

open Lean

/-- A token bucket (§6.8), in thousandths of a request. -/
structure Bucket where
  milli : Nat
  at_ : Nat
  deriving Inhabited

/-- Counters for the metrics listener (§9.3). -/
structure Metrics where
  requests : Std.HashMap (String × String × Nat) (Nat × Nat) := {}
  rateLimited : Nat := 0
  sseOpen : Int := 0
  deriving Inhabited

structure App where
  config : Config
  db : Db
  version : String
  actors : IO.Ref (Std.TreeMap WorldId WorldActor compare)
  buckets : IO.Ref (Std.HashMap String Bucket)
  streams : IO.Ref (Std.HashMap String Nat)
  metrics : IO.Ref Metrics
  /-- The OIDC provider's discovery document and keys (§6.2.2). -/
  oidcCache : IO.Ref Oidc.Cache
  /-- The OIDC client secret, read from `auth.oidc.clientSecretFile` at start. -/
  oidcSecret : String := ""
  /-- Serialises the creation of world actors (API and the poller of new worlds). -/
  actorsLock : Std.BaseMutex

/-- The actor of a stored world, created (and its scheduler started) unless it exists already. -/
def App.ensureActor (app : App) (w : WorldRow) : IO WorldActor := do
  app.actorsLock.lock
  try
    match (← app.actors.get).get? w.id with
    | some a => return a
    | none =>
      let a ← loadActor app.db w
      app.actors.modify (·.insert w.id a)
      startScheduler a app.db app.config.snapshotEvery
      return a
  finally app.actorsLock.unlock

/-- Replace the actor of a world (its configuration changed before anything happened in it). -/
def App.replaceActor (app : App) (w : WorldRow) : IO WorldActor := do
  app.actorsLock.lock
  try
    if let some old := (← app.actors.get).get? w.id then old.stop.set true
    let a ← loadActor app.db w
    app.actors.modify (·.insert w.id a)
    startScheduler a app.db app.config.snapshotEvery
    return a
  finally app.actorsLock.unlock

/-- Change the name or description of a world's actor (the rest of its row stays). -/
def App.renameActor (app : App) (id : WorldId) (name description : Option String) : IO WorldActor := do
  app.actorsLock.lock
  try
    let some a := (← app.actors.get).get? id | throw (IO.userError s!"no actor of world {id}")
    let a := { a with row := { a.row with name := name.getD a.row.name, description := description.getD a.row.description } }
    app.actors.modify (·.insert id a)
    return a
  finally app.actorsLock.unlock

structure Req where
  method : String
  /-- Segments after `/api/v1`. -/
  segs : List String
  query : List (String × String)
  /-- A header by lower-case name. -/
  header : String → Option String
  body : String
  client : String
  /-- The body exceeded the limit and was not read. -/
  tooLarge : Bool := false

structure Out where
  status : Nat := 200
  body : Json := Json.null
  headers : Array (String × String) := #[]
  contentType : String := "application/json; charset=utf-8"
  deriving Inhabited

structure ApiError where
  status : Nat
  code : String
  detail : String
  field : Option String := none
  headers : Array (String × String) := #[]
  deriving Inhabited

abbrev H := ExceptT ApiError IO

def fail {α} (status : Nat) (code detail : String) (field : Option String := none) : H α :=
  throw { status, code, detail, field }

def badRequest {α} (detail : String) (field : Option String := none) : H α :=
  fail 400 "invalid_request" detail field

def badParam {α} (detail : String) (field : Option String := none) : H α :=
  fail 400 "invalid_parameter" detail field

def notFound {α} : H α := fail 404 "not_found" "Not found."

def titleOf (code : String) : String :=
  let words := code.splitOn "_"
  match words with
  | w :: ws => " ".intercalate (((w.take 1).toString.toUpper ++ (w.drop 1).toString) :: ws)
  | [] => code

def problem (app : App) (e : ApiError) (requestId : String) : Json :=
  let base := [("type", Json.str s!"{app.config.publicUrl}/errors/{e.code}"), ("title", Json.str (titleOf e.code)),
    ("status", toJson e.status), ("code", Json.str e.code), ("detail", Json.str e.detail),
    ("requestId", Json.str requestId)]
  let field := match e.field with
    | some f => [("field", Json.str f),
                 ("errors", Json.arr #[Json.mkObj [("field", Json.str f), ("code", Json.str e.code), ("message", Json.str e.detail)]])]
    | none => []
  Json.mkObj (base ++ field)

/-- The HTTP status of an engine rejection (§6.6). -/
def statusOfCode : ErrorCode → Nat
  | .invalidRequest => 400
  | .forbidden => 403
  | .notFound => 404
  | .idempotencyConflict | .cancelLocked | .orderNotOpen | .bondNotActive | .alreadyJoined
  | .symbolTaken | .nameTaken | .worldNotOpen | .clockNotManual => 409
  | _ => 422

def rejection {α} (r : Rejection) : H α :=
  fail (statusOfCode r.code) r.code.toString r.message r.field

/-! ## Request bodies -/

def maxBody : Nat := 65536

partial def depth : Json → Nat
  | .arr xs => 1 + xs.foldl (fun m x => max m (depth x)) 0
  | .obj kvs => 1 + kvs.foldl (fun m _ v => max m (depth v)) 0
  | _ => 0

partial def tooLong : Json → Bool
  | .str s => s.length > 4096
  | .arr xs => xs.size > 1000 || xs.any tooLong
  | .obj kvs => kvs.any fun _ v => tooLong v
  | _ => false

/-- The JSON body of a request: `application/json`, at most 64 KiB, nesting ≤ 16 (§6.11). -/
def jsonBody (r : Req) : H Json := do
  if r.tooLarge || r.body.utf8ByteSize > maxBody then fail 413 "payload_too_large" "The request body exceeds 64 KiB."
  let ct := (r.header "content-type").getD ""
  unless ct.startsWith "application/json" do
    fail 415 "unsupported_media_type" "Send the body as application/json."
  match Json.parse r.body with
  | .error e => badRequest s!"Malformed JSON: {e}"
  | .ok j =>
    if depth j > 16 then badRequest "The JSON nesting exceeds 16 levels."
    if tooLong j then badRequest "A string exceeds 4 KiB or an array 1 000 items."
    return j

/-- An object body with only the `allowed` fields. -/
def objectWith (j : Json) (allowed : List String) : H (Std.TreeMap String Json compare) := do
  match j with
  | .obj kvs =>
    for (k, _) in kvs.toArray do
      unless allowed.contains k do badRequest s!"Unknown field '{k}'." (some k)
    return kvs.foldl (fun m k v => m.insert k v) {}
  | _ => badRequest "The body must be a JSON object."

def natField (o : Std.TreeMap String Json compare) (k : String) (lo hi : Nat) : H (Option Nat) := do
  match o.get? k with
  | none => return none
  | some j => match j.getInt? with
    | .ok n => if (lo : Int) ≤ n && n ≤ hi then return some n.toNat
               else badRequest s!"'{k}' must be between {lo} and {hi}." (some k)
    | .error _ => badRequest s!"'{k}' must be an integer." (some k)

def reqNat (o : Std.TreeMap String Json compare) (k : String) (lo hi : Nat) : H Nat := do
  match ← natField o k lo hi with
  | some n => return n
  | none => badRequest s!"'{k}' is required." (some k)

def strField (o : Std.TreeMap String Json compare) (k : String) : H (Option String) := do
  match o.get? k with
  | none => return none
  | some (.str s) => return some s
  | some _ => badRequest s!"'{k}' must be a string." (some k)

def reqStr (o : Std.TreeMap String Json compare) (k : String) : H String := do
  match ← strField o k with
  | some s => return s
  | none => badRequest s!"'{k}' is required." (some k)

/-! ## Query parameters -/

def Req.param (r : Req) (k : String) : Option String := (r.query.find? (·.1 == k)).map (·.2)

def qNat (r : Req) (k : String) (lo hi dflt : Nat) : H Nat := do
  match r.param k with
  | none => return dflt
  | some v => match v.toNat? with
    | some n => if lo ≤ n && n ≤ hi then return n else badParam s!"'{k}' must be between {lo} and {hi}." (some k)
    | none => badParam s!"'{k}' must be an integer." (some k)

def qEnum (r : Req) (k : String) (allowed : List String) : H (Option String) := do
  match r.param k with
  | none => return none
  | some v => if allowed.contains v then return some v
              else badParam s!"'{k}' must be one of {", ".intercalate allowed}." (some k)

def qTime (r : Req) (k : String) : H (Option Int) := do
  match r.param k with
  | none => return none
  | some v => match parseTime v with
    | some t => return some t
    | none => badParam s!"'{k}' must be an RFC 3339 timestamp." (some k)

/-- An opaque cursor (§6.7): the sort key of the last item of the previous page. -/
def encodeCursor (n : Nat) : String := s!"c{n}"

def qCursor (r : Req) : H (Option Nat) := do
  match r.param "cursor" with
  | none => return none
  | some v => match (if v.startsWith "c" then (v.drop 1).toString.toNat? else none) with
    | some n => return some n
    | none => badParam "Invalid cursor." (some "cursor")

/-- A page of `items` (fetched with one more than `limit`) and the cursor of the next page. -/
def page (items : Array (Nat × Json)) (limit : Nat) : Json :=
  let shown := items.extract 0 limit
  let next := if items.size > limit then (shown.back?.map fun (k, _) => Json.str (encodeCursor k)).getD Json.null
              else Json.null
  Json.mkObj [("items", Json.arr (shown.map (·.2))), ("nextCursor", next)]

/-! ## Rate limits (§6.8) -/

/-- Take one request from bucket `key` (`perMinute`, `burst`). Returns whether it was allowed,
the requests remaining, and the seconds until the bucket is full. -/
def takeBucket (app : App) (key : String) (perMinute burst : Nat) (now : Nat) : IO (Bool × Nat × Nat) := do
  let cap := burst * 1000
  -- read and update in one step, so that concurrent requests cannot both take the last token
  let (ok, level') ← app.buckets.modifyGet fun m =>
    let b := m.getD key { milli := cap, at_ := now }
    -- `max`: a request that read the clock earlier may come second
    let at_ := max b.at_ now
    let refill := (now - b.at_) * perMinute / 60
    let level := min cap (b.milli + refill)
    let (ok, level') := if level ≥ 1000 then (true, level - 1000) else (false, level)
    ((ok, level'), m.insert key { milli := level', at_ })
  let reset := if perMinute == 0 then 0 else ((cap - level') * 60 + perMinute * 1000 - 1) / (perMinute * 1000)
  return (ok, level' / 1000, reset)

/-- Rate-limit headers of the tightest bucket. -/
structure Limit where
  limit : Nat
  remaining : Nat
  reset : Nat
  deriving Inhabited

def Limit.headers (l : Limit) : Array (String × String) :=
  #[("RateLimit-Limit", toString l.limit), ("RateLimit-Remaining", toString l.remaining),
    ("RateLimit-Reset", toString l.reset)]

/-- Check the buckets in order (§6.8); the first exhausted one answers 429. -/
def rateLimit (app : App) (buckets : List (String × Nat × Nat)) (now : Nat) : IO (Except ApiError Limit) := do
  let mut tightest : Option Limit := none
  for (key, perMinute, burst) in buckets do
    let (ok, remaining, reset) ← takeBucket app key perMinute burst now
    let l : Limit := { limit := perMinute, remaining, reset }
    if !ok then
      app.metrics.modify fun m => { m with rateLimited := m.rateLimited + 1 }
      return .error { status := 429, code := "rate_limited", detail := "Too many requests; retry later.",
                      headers := l.headers.push ("Retry-After", toString (max 1 reset)) }
    tightest := match tightest with
      | some t => if remaining < t.remaining then some l else some t
      | none => some l
  return .ok (tightest.getD { limit := 0, remaining := 0, reset := 0 })

end Agora.Server.Api
