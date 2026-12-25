import Agora.Server.Api.Base

/-!
# The agent-facing endpoints (docs/design.md §6.3.4, §6.3.5, §6.4, §6.5, §7)

Public market data, the agent-scoped endpoints, the manual clock, the raw event log, `/me` and
`/health`. Reads come from the latest committed state of the world actor and from the read models;
commands go through the actor (`WorldActor.submit`).

An owner session may read the agent-scoped resources of its own agents (by id, not `me`);
changing them answers `403 owner_cannot_trade` unless `debug.ownerTrading` is set (§6.2.4). The
owner-facing endpoints are in `Api.Owner`.
-/

namespace Agora.Server.Api

open Lean

structure Ctx where
  app : App
  req : Req
  token : Option Identity.TokenInfo
  /-- The owner session of the request (none when a bearer token authenticates it). -/
  session : Option Auth.SessionInfo := none
  now : Nat
  requestId : String
  limit : Limit
  /-- Remaining requests of the agent's order bucket (for the snapshot's `limits`). -/
  orderRemaining : Nat := 0
  /-- Frees the request's thread slot for password hashing (`Password.takeThread`) once it has
  hashed, so that what follows (e.g. a lookup at the login provider) does not hold it. -/
  hashingDone : IO Unit := pure ()

def Ctx.db (c : Ctx) : Db := c.app.db

def ok (body : Json) (status : Nat := 200) : Out := { status, body }

/-! ## Worlds and visibility (§6.2.4) -/

def Ctx.mayView (c : Ctx) (w : WorldRow) : Bool :=
  w.kind == .public || (match c.token, w.ownerId with
    | some t, some o => t.ownerId == o
    | _, _ => false) || (match c.session, w.ownerId with
    | some s, some o => s.accountId == o || s.isAdmin
    | some s, none => s.isAdmin
    | _, _ => false)

def Ctx.actor (c : Ctx) (id : WorldId) : H WorldActor := do
  match (← c.app.actors.get).get? id with
  | some a => if c.mayView a.row then return a else notFound
  | none => notFound

def withSeq (s : WorldState) (o : Out) : Out :=
  { o with headers := o.headers.push ("Agora-World-Seq", toString s.seq) }

def Ctx.names (c : Ctx) : IO Names := c.db.run Store.names

def Ctx.withDb {α} (c : Ctx) (act : SQLite → IO α) : H α := (c.db.run act : IO α)

def ownerHandleOf (c : SQLite) (id : Option String) : IO Json := do
  match id with
  | none => return Json.null
  | some i => return ((← Db.query1 c "SELECT handle FROM accounts WHERE id = ?" #[.text i]).map (·[0]!.str! |> Json.str)).getD Json.null

/-- The world as the API shows it; `db` is the connection when the caller holds it already. -/
def worldJson (c : Ctx) (a : WorldActor) (s : WorldState) (db : Option SQLite := none) : IO Json := do
  let createdBy ← match db with
    | some conn => ownerHandleOf conn a.row.ownerId
    | none => c.db.run (ownerHandleOf · a.row.ownerId)
  let wt ← a.worldTime c.now
  return Json.mkObj [("id", Json.str a.row.id), ("name", Json.str a.row.name),
    ("description", Json.str a.row.description), ("kind", toJson a.row.kind), ("status", worldStatusJson s),
    ("createdBy", createdBy), ("config", configJson s.config), ("worldTime", jTime (max wt s.time)),
    ("schedule", scheduleJson s), ("halted", toJson (worldHalted s)),
    ("seed", if s.status == .ended then Json.str s.config.seed else Json.null)]

def worldSummaryJson (names : Names) (a : WorldActor) (s : WorldState) : Json :=
  let leader := (s.valuation.leaderboard.find? (·.rank == some 1)).map (leaderboardEntryJson s names ·)
  Json.mkObj [("id", Json.str a.row.id), ("name", Json.str a.row.name), ("kind", toJson a.row.kind),
    ("status", worldStatusJson s), ("mode", toJson s.config.matching.mode), ("startsAt", jTime s.config.startsAt),
    ("endsAt", jTime s.config.endsAt),
    ("companies", jNat (s.companies.values.filter (·.status == .active)).length),
    ("leader", leader.getD Json.null)]

/-! ## Read models -/

def orderCols : String :=
  "id, client_order_id, symbol, side, type, quantity, filled, limit_price, tif, status, cancel_reason, " ++
  "accepted_at, effective_at, cancel_requested_at, cancel_effective_at, closed_at, notional, fees, reserved_cash"

def orderJson (r : Row) : Json :=
  let filled := r[6]!.nat!
  let avg := if filled == 0 then Json.null else jNat (max 1 (r[16]!.nat! / filled))
  Json.mkObj [("id", Json.str (fmtId "ord" r[0]!.nat!)), ("clientOrderId", Json.str r[1]!.str!),
    ("symbol", Json.str r[2]!.str!), ("side", Json.str r[3]!.str!), ("type", Json.str r[4]!.str!),
    ("quantity", jNat r[5]!.nat!), ("filledQuantity", jNat filled), ("limitPrice", jNat r[7]!.nat!),
    ("timeInForce", Json.str r[8]!.str!), ("status", Json.str r[9]!.str!),
    ("cancelReason", jOpt Json.str r[10]!.str?), ("acceptedAt", jTime r[11]!.int!),
    ("effectiveAt", jTime r[12]!.int!), ("cancelRequestedAt", jOpt jTime r[13]!.int?),
    ("cancelEffectiveAt", jOpt jTime r[14]!.int?), ("closedAt", jOpt jTime r[15]!.int?),
    ("averagePrice", avg), ("reservedCashCents", jNat r[18]!.nat!), ("feesCents", jNat r[17]!.nat!)]

def orderRow? (c : SQLite) (w : WorldId) (holder : HolderId) (id : Nat) : IO (Option Row) :=
  Db.query1 c ("SELECT " ++ orderCols ++ " FROM orders WHERE world_id = ? AND holder = ? AND id = ?")
    #[.text w, .text holder, .int id]

def orderDetail (c : SQLite) (w : WorldId) (r : Row) : IO Json := do
  let fills ← Db.queryP c "SELECT data FROM fills WHERE world_id = ? AND order_id = ? ORDER BY seq" #[.text w, .int r[0]!.nat!]
  let fs := fills.filterMap fun f => (Json.parse f[0]!.str!).toOption
  return (orderJson r).setObjVal! "fills" (Json.arr fs)

def bondCols : String := "id, maturity_days, rate_bps_per_day, principal, bought_at, status, redeemed_at, redeemed_cents"

def bondJson (s : WorldState) (r : Row) : Json :=
  let b : Bond := { id := r[0]!.nat!, maturityDays := r[1]!.nat!, rateBpsPerDay := r[2]!.nat!,
                    principal := r[3]!.nat!, boughtAt := r[4]!.int! }
  let status := r[5]!.str!
  let value := if status == "active" then b.valueAt s.config.dayMs s.time else r[7]!.nat!
  Json.mkObj [("id", Json.str (fmtId "bnd" b.id)), ("maturityDays", jNat b.maturityDays),
    ("rateBpsPerDay", jNat b.rateBpsPerDay), ("principalCents", jNat b.principal),
    ("boughtAt", jTime b.boughtAt), ("maturesAt", jTime (b.maturesAt s.config.dayMs)),
    ("valueCents", jNat value), ("payoutAtMaturityCents", jNat b.payout), ("status", Json.str status),
    ("redeemedAt", jOpt jTime r[6]!.int?), ("redeemedCents", jOpt jNat (r[7]!.int?.map Int.toNat))]

def corporateCols : String := "seq, time, symbol, kind, status, per_share, total, quantity, paid_at"

def corporateJson (r : Row) : Json :=
  Json.mkObj [("seq", jNat r[0]!.nat!), ("time", jTime r[1]!.int!), ("symbol", Json.str r[2]!.str!),
    ("kind", Json.str r[3]!.str!), ("status", Json.str r[4]!.str!),
    ("perShareCents", jOpt jInt r[5]!.int?), ("totalCents", jOpt jInt r[6]!.int?),
    ("quantity", jOpt jInt r[7]!.int?), ("paidAt", jOpt jTime r[8]!.int?)]

def executionJson (r : Row) : Json :=
  -- symbol, time, price, quantity, auction_id
  Json.mkObj [("symbol", Json.str r[0]!.str!), ("price", jNat r[2]!.nat!), ("quantity", jNat r[3]!.nat!),
    ("time", jTime r[1]!.int!), ("kind", Json.str (if r[4]! == .null then "continuous" else "auction")),
    ("auctionId", jOpt (fun n => Json.str (fmtId "auc" n.toNat)) r[4]!.int?)]

def stats24 (c : SQLite) (w : WorldId) (sym : Symbol) (now : Time) : IO Stats24 := do
  let since := now - 86400000
  let vol := ((← Db.query1 c "SELECT COALESCE(SUM(quantity), 0) FROM executions WHERE world_id = ? AND symbol = ? AND time > ?"
    #[.text w, .text sym, .int since]).map (·[0]!.nat!)).getD 0
  let last ← Db.query1 c "SELECT price FROM executions WHERE world_id = ? AND symbol = ? ORDER BY seq DESC LIMIT 1" #[.text w, .text sym]
  let old ← Db.query1 c "SELECT price FROM executions WHERE world_id = ? AND symbol = ? AND time <= ? ORDER BY seq DESC LIMIT 1"
    #[.text w, .text sym, .int since]
  let change := match last, old with
    | some l, some o => if o[0]!.int! > 0 then some ((l[0]!.int! - o[0]!.int!) * 10000 / o[0]!.int!) else none
    | _, _ => none
  return { change, volume := vol }

/-! ## Market data (§6.3.4) -/

def listWorlds (c : Ctx) : H Out := do
  let status ← qEnum c.req "status" ["scheduled", "open", "ended"]
  let kind ← qEnum c.req "kind" ["public", "sandbox"]
  let names ← c.names
  let mut items := #[]
  let actors := (← c.app.actors.get).values.toArray.qsort fun x y =>
    x.row.createdWall > y.row.createdWall || (x.row.createdWall == y.row.createdWall && x.row.id < y.row.id)
  for a in actors do
    if !c.mayView a.row then continue
    let s ← a.state.get
    if let some st := status then if enumStr s.status != st then continue
    if let some k := kind then if enumStr a.row.kind != k then continue
    items := items.push (worldSummaryJson names a s)
  return ok (Json.mkObj [("items", Json.arr items)])

def getWorld (c : Ctx) (id : WorldId) : H Out := do
  let a ← c.actor id
  let s ← a.state.get
  return withSeq s (ok (← worldJson c a s))

def listCompanies (c : Ctx) (id : WorldId) : H Out := do
  let a ← c.actor id
  let status ← qEnum c.req "status" ["active", "liquidated"]
  let s ← a.state.get
  let names ← c.names
  let items ← c.withDb fun db => s.companies.keys.toArray.filterMapM fun sym => do
    let co := (s.company? sym).get!
    if let some st := status then if enumStr co.status != st then return none
    return some (companyJson s names sym (← stats24 db id sym s.time))
  return withSeq s (ok (Json.mkObj [("items", Json.arr items)]))

def symbolOf (s : WorldState) (sym : Symbol) : H Company := do
  match s.company? sym with
  | some co => return co
  | none => notFound

def getCompany (c : Ctx) (id : WorldId) (sym : Symbol) : H Out := do
  let a ← c.actor id
  let s ← a.state.get
  let _ ← symbolOf s sym
  let names ← c.names
  let h := s.holder sym
  let body ← c.withDb fun db => do
    let base := companyJson s names sym (← stats24 db id sym s.time)
    let actions ← Db.queryP db ("SELECT " ++ corporateCols ++ " FROM corporate_actions WHERE world_id = ? AND symbol = ? ORDER BY seq")
      #[.text id, .text sym]
    let holdings := (h.positions.toList.filter (·.1 != sym)).toArray.map fun (x, q) => positionJson s h x q
    let notices := (MarketData.holdingsNotices s sym).map fun n => Json.mkObj [("holder", Json.str n.holder),
      ("holderKind", toJson n.holderKind), ("quantity", jNat n.quantity), ("shareBps", jNat n.shareBps)]
    return base.setObjVal! "balance" (Json.mkObj [("cashCents", jInt h.cash),
        ("bondsCents", jNat (h.bondsValue s.config.dayMs s.time)), ("holdings", Json.arr holdings)])
      |>.setObjVal! "holdingsNotices" (Json.arr notices)
      |>.setObjVal! "corporateActions" (Json.arr (actions.map corporateJson))
      |>.setObjVal! "adminActions" (Json.arr #[])
  return withSeq s (ok body)

def getBook (c : Ctx) (id : WorldId) (sym : Symbol) : H Out := do
  let a ← c.actor id
  let depth ← qNat c.req "depth" 1 100 20
  let s ← a.state.get
  let _ ← symbolOf s sym
  return withSeq s (ok (bookJson s sym depth))

def listExecutions (c : Ctx) (id : WorldId) (sym : Symbol) : H Out := do
  let a ← c.actor id
  let limit ← qNat c.req "limit" 1 500 100
  let cursor ← qCursor c.req
  let from_ ← qTime c.req "from"
  let to_ ← qTime c.req "to"
  let s ← a.state.get
  let _ ← symbolOf s sym
  let rows ← c.withDb fun db => Db.queryP db
    ("SELECT symbol, time, price, quantity, auction_id, seq FROM executions WHERE world_id = ? AND symbol = ? " ++
     "AND seq < ? AND time >= ? AND time <= ? ORDER BY seq DESC LIMIT ?")
    #[.text id, .text sym, .int (cursor.getD 1000000000000), .int (from_.getD (-1000000000000000)),
      .int (to_.getD 1000000000000000), .int (limit + 1)]
  return withSeq s (ok (page (rows.map fun r => (r[5]!.nat!, executionJson r)) limit))

def intervalMs : String → Option Nat
  | "1m" => some 60000
  | "5m" => some 300000
  | "15m" => some 900000
  | "1h" => some 3600000
  | "1d" => some 86400000
  | _ => none

def listCandles (c : Ctx) (id : WorldId) (sym : Symbol) : H Out := do
  let a ← c.actor id
  let some iv := (c.req.param "interval").bind intervalMs
    | badParam "'interval' must be one of 1m, 5m, 15m, 1h, 1d." (some "interval")
  let limit ← qNat c.req "limit" 1 1000 500
  let from_ ← qTime c.req "from"
  let to_ ← qTime c.req "to"
  let s ← a.state.get
  let _ ← symbolOf s sym
  -- the latest `limit` intervals of [from, to], `to` defaulting to the world's time: one read of a
  -- bounded range, however long the world has run
  let hi := to_.getD s.time
  let lo := max (from_.getD (-1000000000000000)) (hi - hi % (iv : Int) - ((limit - 1 : Nat) : Int) * iv)
  let rows ← c.withDb fun db => Db.queryP db
    "SELECT time, price, quantity FROM executions WHERE world_id = ? AND symbol = ? AND time >= ? AND time <= ? ORDER BY seq"
    #[.text id, .text sym, .int lo, .int hi]
  -- one pass: the candle of each execution's interval, with its notional for the VWAP
  let mut cs : Array (MarketData.Candle × Nat) := #[]
  for r in rows do
    let e : Execution := { time := r[0]!.int!, price := r[1]!.nat!, qty := r[2]!.nat! }
    let start := e.time - e.time % (iv : Int)
    match cs.back? with
    | some (cd, n) =>
      if cd.start == start then
        cs := cs.pop.push ({ cd with high := max cd.high e.price, low := min cd.low e.price, close := e.price,
                                     volume := cd.volume + e.qty }, n + e.price * e.qty)
        continue
    | none => pure ()
    cs := cs.push ({ start, open_ := e.price, high := e.price, low := e.price, close := e.price, volume := e.qty },
                   e.price * e.qty)
  let shown := cs.extract (cs.size - min cs.size limit) cs.size
  let items := shown.map fun (cd, notional) =>
    Json.mkObj [("start", jTime cd.start), ("open", jNat cd.open_), ("high", jNat cd.high), ("low", jNat cd.low),
      ("close", jNat cd.close), ("volume", jNat cd.volume),
      ("vwap", jNat (max 1 (if cd.volume == 0 then cd.close else notional / cd.volume)))]
  return withSeq s (ok (Json.mkObj [("items", Json.arr items)]))

def auctionSummary (detail : Json) : Json :=
  let get (k : String) := (detail.getObjVal? k).toOption.getD Json.null
  let results := match detail.getObjVal? "instruments" with
    | .ok (.arr xs) => xs.map fun i => Json.mkObj [("symbol", (i.getObjVal? "symbol").toOption.getD Json.null),
        ("price", (i.getObjVal? "price").toOption.getD Json.null), ("volume", (i.getObjVal? "volume").toOption.getD (jNat 0))]
    | _ => #[]
  Json.mkObj [("id", get "id"), ("kind", get "kind"), ("scheduledAt", get "scheduledAt"),
    ("clearedAt", get "clearedAt"), ("results", Json.arr results)]

def listAuctions (c : Ctx) (id : WorldId) : H Out := do
  let a ← c.actor id
  let limit ← qNat c.req "limit" 1 500 100
  let cursor ← qCursor c.req
  let sym := c.req.param "symbol"
  if let some x := sym then unless validSymbol x do badParam "Invalid symbol." (some "symbol")
  let s ← a.state.get
  let rows ← c.withDb fun db => Db.queryP db
    ("SELECT id, data FROM auctions WHERE world_id = ? AND id < ? AND (? IS NULL OR symbol = ?) ORDER BY id DESC LIMIT ?")
    #[.text id, .int (cursor.getD 1000000000000), (sym : SqlVal), (sym : SqlVal), .int (limit + 1)]
  let items := rows.map fun r => (r[0]!.nat!, auctionSummary ((Json.parse r[1]!.str!).toOption.getD Json.null))
  return withSeq s (ok (page items limit))

def getAuction (c : Ctx) (id : WorldId) (aid : String) : H Out := do
  let a ← c.actor id
  let some n := parseId "auc" aid | notFound
  let s ← a.state.get
  let some r ← c.withDb (Db.query1 · "SELECT data FROM auctions WHERE world_id = ? AND id = ?" #[.text id, .int n]) | notFound
  return withSeq s (ok ((Json.parse r[0]!.str!).toOption.getD Json.null))

def getLeaderboard (c : Ctx) (id : WorldId) : H Out := do
  let a ← c.actor id
  let s ← a.state.get
  return withSeq s (ok (leaderboardJson s (← c.names)))

/-- The raw event log (§6.3.4): a sandbox's creator's agents with `read`; everybody once a public
world has ended. `type` keeps only the events of that type (the valuation history of the UI reads
only `ValuationComputed`). -/
def listEvents (c : Ctx) (id : WorldId) : H Out := do
  let a ← c.actor id
  let afterSeq ← qNat c.req "afterSeq" 0 1000000000000 0
  let limit ← qNat c.req "limit" 1 5000 1000
  let type := c.req.param "type"
  if let some t := type then
    unless 0 < t.length && t.length ≤ 64 && t.all Char.isAlphanum do badParam "Invalid event type." (some "type")
  let s ← a.state.get
  -- a session that sees a sandbox is its creator's or an admin's (`mayView`)
  if a.row.kind == .sandbox then
    unless (c.token.map (·.has "read")).getD c.session.isSome do
      if c.token.isSome then fail 403 "insufficient_scope" "The event log needs a token with scope read."
      else notFound
  else if s.status != .ended && !(c.token.isNone && c.session.any (·.isAdmin)) then
    fail 403 "forbidden" "The event log of a public world is published when the world has ended."
  let rows ← c.withDb fun db => match type with
    | none => Db.queryP db "SELECT payload FROM events WHERE world_id = ? AND seq > ? ORDER BY seq LIMIT ?"
        #[.text id, .int afterSeq, .int limit]
    | some t => Db.queryP db
        "SELECT payload FROM events WHERE world_id = ? AND type = ? AND seq > ? ORDER BY seq LIMIT ?"
        #[.text id, .text t, .int afterSeq, .int limit]
  let items := rows.filterMap fun r => (Json.parse r[0]!.str!).toOption.map fun j =>
    let get (k : String) := (j.getObjVal? k).toOption.getD Json.null
    let payload := match j with
      | .obj kvs => Json.obj (kvs.erase "seq" |>.erase "time" |>.erase "type" |>.erase "v")
      | _ => Json.mkObj []
    Json.mkObj [("seq", get "seq"), ("time", jTime ((get "time").getInt?.toOption.getD 0)), ("type", get "type"),
      ("v", get "v"), ("payload", payload)]
  return withSeq s (ok (Json.mkObj [("items", Json.arr items), ("lastSeq", jNat s.seq)]))

/-! ## The agent's principal (§6.2.3, §6.2.4) -/

def Ctx.requireToken (c : Ctx) : H Identity.TokenInfo := do
  match c.token with
  | some t => return t
  | none => fail 401 "unauthenticated" "A bearer token is required."

def Ctx.requireScope (c : Ctx) (t : Identity.TokenInfo) (scope : String) : H Unit := do
  unless t.has scope do fail 403 "insufficient_scope" s!"The token lacks the scope {scope}."

/-- The agent of an agent-scoped path: `me` or the token's own agent; anything else is 404. With
an owner session: one of the owner's agents, read-only unless `debug.ownerTrading` (§6.2.4); the
result then has an empty `tokenId`. -/
def Ctx.agent (c : Ctx) (agentId : String) (scope : String) : H Identity.TokenInfo := do
  if c.token.isNone then
    if let some s := c.session then
      if agentId == "me" then notFound
      let some r ← c.withDb (Db.query1 · "SELECT handle, active FROM agents WHERE id = ? AND owner_id = ?"
          #[.text agentId, .text s.accountId]) | notFound
      if scope != "read" && !c.app.config.ownerTrading then
        fail 403 "owner_cannot_trade" "An owner session cannot act for its agents; use the agent's token."
      if scope != "read" && r[1]!.int! != 1 then fail 403 "forbidden" "The agent is deactivated."
      return { tokenId := "", agentId, agentHandle := r[0]!.str!, ownerId := s.accountId, scopes := ["read", "trade"] }
  let t ← c.requireToken
  unless agentId == "me" || agentId == t.agentId do notFound
  c.requireScope t scope
  return t

def agentJson (db : SQLite) (agentId : String) : IO Json := do
  let some r ← Db.query1 db ("SELECT a.id, a.handle, a.display_name, a.description, a.model, o.handle, a.active, a.created_at " ++
      "FROM agents a JOIN accounts o ON o.id = a.owner_id WHERE a.id = ?") #[.text agentId] | return Json.null
  return Json.mkObj [("id", Json.str r[0]!.str!), ("handle", Json.str r[1]!.str!), ("displayName", Json.str r[2]!.str!),
    ("description", Json.str r[3]!.str!), ("model", Json.str r[4]!.str!), ("ownerHandle", Json.str r[5]!.str!),
    ("active", toJson (r[6]!.int! == 1)), ("createdAt", jTime r[7]!.int!)]

def getMe (c : Ctx) : H Out := do
  let t ← c.requireToken
  let agent ← c.withDb (agentJson · t.agentId)
  let mut worlds := #[]
  for (wid, a) in (← c.app.actors.get).toList do
    if let some sym := (← a.state.get).agents.get? t.agentId then
      worlds := worlds.push (Json.mkObj [("worldId", Json.str wid), ("symbol", Json.str sym)])
  return ok (Json.mkObj [("agent", agent.setObjVal! "worlds" (Json.arr worlds)),
    ("scopes", toJson t.scopes), ("tokenId", Json.str t.tokenId)])

/-! ## Commands -/

def bodyHash (r : Req) : String :=
  -- compared after JSON normalisation (§6.5)
  let norm := match Json.parse r.body with
    | .ok j => j.compress
    | .error _ => r.body
  Crypto.sha256Hex norm

def Ctx.idemKey (c : Ctx) (t : Identity.TokenInfo) (path : String) : H (Option IdemKey) := do
  match c.req.header "idempotency-key" with
  | none => return none
  | some k =>
    unless 1 ≤ k.length && k.length ≤ 64 && k.all (fun (ch : Char) => ch.isAlphanum || ch == '.' || ch == '-' || ch == '_' || ch == ':') do
      badParam "Idempotency-Key: 1–64 characters of [A-Za-z0-9._:-]." (some "Idempotency-Key")
    -- the agent for token requests, the account for session requests (§6.5)
    let principal := if t.tokenId.isEmpty then t.ownerId else t.agentId
    return some { principal, key := k, method := c.req.method, path, bodyHash := bodyHash c.req }

def Ctx.path (c : Ctx) : String := "/api/v1/" ++ "/".intercalate c.req.segs

/-- Run a command through the world actor and turn the outcome into a response. -/
def Ctx.run (c : Ctx) (a : WorldActor) (mkEnv : WorldState → Time → Except Rejection Envelope)
    (respond : WorldState → Array Event → SQLite → IO (Nat × Json)) (idem : Option IdemKey := none)
    (pre : WorldState → SQLite → IO (Option (Except SubmitError (Nat × Json))) := fun _ _ => pure none) : H Out := do
  match ← a.submit c.db c.app.config.snapshotEvery mkEnv respond idem pre with
  | .ok o =>
    let out := withSeq o.state { status := o.status, body := o.body }
    return if o.replayed then { out with status := 200, headers := out.headers.push ("Idempotent-Replayed", "true") } else out
  | .error (.rejected r) => rejection r
  | .error .conflict => fail 409 "idempotency_conflict" "The key was used with a different request."
  | .error (.unavailable m) =>
    IO.eprintln s!"world {a.row.id}: {m}"
    throw { status := 503, code := "unavailable", detail := "The world could not store the command; retry.",
            headers := #[("Retry-After", "1")] }

def actorOf (t : Identity.TokenInfo) : Actor := .agent t.agentId t.ownerId

def companyOf (s : WorldState) (t : Identity.TokenInfo) : Option Symbol := s.agents.get? t.agentId

/-- The command of an agent that needs its AG. -/
def withCompany (t : Identity.TokenInfo) (s : WorldState) (k : Symbol → Except Rejection Command) :
    Except Rejection Command :=
  match companyOf s t with
  | some sym => k sym
  | none => reject .notFound "The agent has not joined this world." none

def foundCompany (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let o ← objectWith (← jsonBody c.req) ["name", "symbol"]
  let name ← reqStr o "name"
  let sym ← reqStr o "symbol"
  unless 3 ≤ name.length && name.length ≤ 60 do badRequest "'name' has 3–60 characters." (some "name")
  unless validSymbol sym do badRequest "'symbol' is 3–5 letters A–Z." (some "symbol")
  let names ← c.names
  c.run a (fun _ time => .ok { time, actor := actorOf t, command := .foundCompany t.agentId t.ownerId name sym })
    (fun s _ db => do return (201, companyJson s names sym (← stats24 db id sym s.time)))
    (← c.idemKey t c.path)

def parseSide : String → Option Side
  | "buy" => some .buy
  | "sell" => some .sell
  | _ => none

def parseTif : String → Option TimeInForce
  | "gtc" => some .gtc
  | "day" => some .day
  | "ioc" => some .ioc
  | _ => none

def placeOrder (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let o ← objectWith (← jsonBody c.req) ["clientOrderId", "symbol", "side", "type", "quantity", "limitPrice", "timeInForce"]
  let cid ← reqStr o "clientOrderId"
  unless validClientOrderId cid do badRequest "'clientOrderId': 1–64 characters of [A-Za-z0-9._:-]." (some "clientOrderId")
  let sym ← reqStr o "symbol"
  unless validSymbol sym do badRequest "'symbol' is 3–5 letters A–Z." (some "symbol")
  let some side := parseSide (← reqStr o "side") | badRequest "'side' is buy or sell." (some "side")
  let ty ← reqStr o "type"
  unless ty == "limit" || ty == "market" do badRequest "'type' is limit or market." (some "type")
  let qty ← reqNat o "quantity" 1 100000000
  let lp ← natField o "limitPrice" 1 100000000
  if ty == "limit" && lp.isNone then badRequest "'limitPrice' is required for limit orders." (some "limitPrice")
  if ty == "market" && lp.isSome then badRequest "'limitPrice' is not allowed for market orders." (some "limitPrice")
  let some tif := parseTif ((← strField o "timeInForce").getD "gtc") | badRequest "'timeInForce' is gtc, day or ioc." (some "timeInForce")
  let tifS := (← strField o "timeInForce").getD "gtc"
  -- `clientOrderId` is unique per agent and world forever (§6.5)
  let pre (s : WorldState) (db : SQLite) : IO (Option (Except SubmitError (Nat × Json))) := do
    let some h := companyOf s t | return none
    let some r ← Db.query1 db ("SELECT " ++ orderCols ++ " FROM orders WHERE world_id = ? AND holder = ? AND client_order_id = ?")
      #[.text id, .text h, .text cid] | return none
    let same := r[2]!.str! == sym && r[3]!.str! == enumStr side && r[4]!.str! == ty && r[5]!.nat! == qty &&
      r[8]!.str! == tifS && (ty == "market" || some r[7]!.nat! == lp)
    if same then return some (.ok (200, orderJson r))
    else return some (.error .conflict)
  c.run a (fun s time => do
      let cmd ← withCompany t s fun h =>
        let p : PlaceOrder := {
          holder := h, clientOrderId := cid, symbol := sym, side
          type := if ty == "market" then .market else .limit, quantity := qty, limitPrice := lp, tif }
        .ok (.placeOrder p)
      return { time, actor := actorOf t, command := cmd })
    (fun s _ db => do
      let some h := companyOf s t | return (500, Json.null)
      match ← Db.query1 db ("SELECT " ++ orderCols ++ " FROM orders WHERE world_id = ? AND holder = ? AND client_order_id = ?")
          #[.text id, .text h, .text cid] with
      | some r => return (201, orderJson r)
      | none => return (500, Json.null))
    none pre

def Ctx.holderOf (c : Ctx) (a : WorldActor) (t : Identity.TokenInfo) : H Symbol := do
  let _ := c
  match companyOf (← a.state.get) t with
  | some h => return h
  | none => notFound

def cancelOrder (c : Ctx) (id agentId orderId : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let h ← c.holderOf a t
  let some n := parseId "ord" orderId | notFound
  let some _ ← c.withDb (orderRow? · id h n) | notFound
  c.run a (fun _ time => .ok { time, actor := actorOf t, command := .cancelOrder h n })
    (fun _ _ db => do return (200, ((← orderRow? db id h n).map orderJson).getD Json.null))

def cancelAll (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let h ← c.holderOf a t
  let sym := c.req.param "symbol"
  if let some x := sym then unless validSymbol x do badParam "Invalid symbol." (some "symbol")
  let before := ((← a.state.get).ordersOf h).filter fun o => sym.all (· == o.symbol)
  c.run a (fun _ time => .ok { time, actor := actorOf t, command := .cancelAll h sym })
    (fun _ events db => do
      let cancelled := events.filterMap fun e => match e.body with
        | .orderCancelled oid .. => some oid
        | .cancelRequested oid .. => some oid
        | _ => none
      let rows ← before.toArray.filterMapM fun o => orderRow? db id h o.id
      let (cs, sk) := rows.partition fun r => cancelled.contains r[0]!.nat!
      return (200, Json.mkObj [("cancelled", Json.arr (cs.map orderJson)), ("skipped", Json.arr (sk.map orderJson))]))

def bondCreate (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let o ← objectWith (← jsonBody c.req) ["maturityDays", "principalCents"]
  let days ← reqNat o "maturityDays" 1 365
  let principal ← reqNat o "principalCents" 1 1125899906842624
  c.run a (fun s time => do
      let cmd ← withCompany t s fun h => .ok (.buyBond h days principal)
      return { time, actor := actorOf t, command := cmd })
    (fun s events db => do
      let bidOf (e : Event) : Option Nat := match e.body with
        | .bondBought _ b => some b.id
        | _ => none
      let some bid := events.findSome? bidOf | return (500, Json.null)
      let r ← Db.query1 db ("SELECT " ++ bondCols ++ " FROM bonds WHERE world_id = ? AND id = ?") #[.text id, .int bid]
      return (201, (r.map (bondJson s)).getD Json.null))
    (← c.idemKey t c.path)

def bondRedeem (c : Ctx) (id agentId bondId : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let h ← c.holderOf a t
  let some n := parseId "bnd" bondId | notFound
  let some _ ← c.withDb (Db.query1 · "SELECT id FROM bonds WHERE world_id = ? AND holder = ? AND id = ?" #[.text id, .text h, .int n])
    | notFound
  c.run a (fun _ time => .ok { time, actor := actorOf t, command := .redeemBond h n })
    (fun s _ db => do
      let r ← Db.query1 db ("SELECT " ++ bondCols ++ " FROM bonds WHERE world_id = ? AND id = ?") #[.text id, .int n]
      return (200, (r.map (bondJson s)).getD Json.null))
    (← c.idemKey t c.path)

/-- Dividends, issues and retirements answer the corporate action they recorded. -/
def corporate (c : Ctx) (id agentId : String) (kind : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let (field, hi) := if kind == "dividend" then ("perShareCents", 100000000) else ("quantity", 100000000)
  let o ← objectWith (← jsonBody c.req) [field]
  let n ← reqNat o field 1 hi
  c.run a (fun s time => do
      let cmd ← withCompany t s fun h => .ok (match kind with
        | "dividend" => .declareDividend h n
        | "issue" => .issueShares h n
        | _ => .retireShares h n)
      return { time, actor := actorOf t, command := cmd })
    (fun s events db => do
      let some h := companyOf s t | return (500, Json.null)
      let seq := (events.find? fun e => e.body matches .dividendDeclared .. | .sharesIssued .. | .sharesRetired ..).map (·.seq)
      let r ← Db.query1 db ("SELECT " ++ corporateCols ++ " FROM corporate_actions WHERE world_id = ? AND symbol = ? AND kind = ? AND seq = ?")
        #[.text id, .text h, .text (if kind == "dividend" then "dividend" else if kind == "issue" then "issue" else "retirement"),
          .int (seq.getD 0)]
      return (201, (r.map corporateJson).getD Json.null))
    (← c.idemKey t c.path)

def liquidateCompany (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "trade"
  let a ← c.actor id
  let o ← objectWith (← jsonBody c.req) ["confirm"]
  let confirm ← reqStr o "confirm"
  let names ← c.names
  c.run a (fun s time => do
      let cmd ← withCompany t s fun h => .ok (.liquidate h confirm)
      return { time, actor := actorOf t, command := cmd })
    (fun s _ db => do
      let some h := companyOf s t | return (500, Json.null)
      return (200, companyJson s names h (← stats24 db id h s.time)))
    (← c.idemKey t c.path)

/-- `POST /worlds/{worldId}/clock` with an agent token of scope `clock` (§7). -/
def advanceClock (c : Ctx) (id : String) : H Out := do
  let (t, actor) ← match c.token, c.session with
    | none, some s =>
      -- the creator's session (§7)
      let a ← c.actor id
      unless a.row.kind == .sandbox && a.row.ownerId == some s.accountId do
        if a.row.kind == .sandbox then fail 403 "forbidden" "Only the creator of a sandbox advances its clock."
        notFound
      pure (({ tokenId := "", agentId := "", agentHandle := "", ownerId := s.accountId, scopes := [] } : Identity.TokenInfo),
            Actor.admin s.accountId)
    | _, _ =>
      let t ← c.requireToken
      let a ← c.actor id
      -- the clock scope works only on sandboxes created by the agent's owner
      unless a.row.kind == .sandbox && a.row.ownerId == some t.ownerId do notFound
      c.requireScope t "clock"
      pure (t, actorOf t)
  let a ← c.actor id
  let o ← objectWith (← jsonBody c.req) ["advanceSeconds", "to"]
  let adv ← natField o "advanceSeconds" 1 31536000
  let to_ ← strField o "to"
  if adv.isSome == to_.isSome then badRequest "Give exactly one of advanceSeconds and to."
  let target ← match adv, to_ with
    | some n, _ => pure (((← a.state.get).time) + n * 1000)
    | _, some ts => match parseTime ts with
      | some x => pure x
      | none => badRequest "'to' must be an RFC 3339 timestamp." (some "to")
    | _, _ => badRequest "Give exactly one of advanceSeconds and to."
  c.run a (fun s _ => if target < s.time then reject .invalidRequest "'to' lies in the past." (some "to")
      else .ok { time := s.time, actor, command := .advanceClock target })
    (fun s _ db => do return (200, ← worldJson c a s (some db)))
    (← c.idemKey t c.path)

/-! ## Agent-scoped reads -/

def listOrders (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "read"
  let a ← c.actor id
  let status ← qEnum c.req "status" ["open", "closed", "all"]
  let sym := c.req.param "symbol"
  if let some x := sym then unless validSymbol x do badParam "Invalid symbol." (some "symbol")
  let limit ← qNat c.req "limit" 1 500 100
  let cursor ← qCursor c.req
  let s ← a.state.get
  let some h := companyOf s t | return withSeq s (ok (page #[] limit))
  let cond := match status with
    | some "open" => " AND status IN ('open', 'pending')"
    | some "closed" => " AND status NOT IN ('open', 'pending')"
    | _ => ""
  let rows ← c.withDb fun db => Db.queryP db
    ("SELECT " ++ orderCols ++ " FROM orders WHERE world_id = ? AND holder = ? AND id < ? AND (? IS NULL OR symbol = ?)" ++
     cond ++ " ORDER BY id DESC LIMIT ?")
    #[.text id, .text h, .int (cursor.getD 1000000000000), (sym : SqlVal), (sym : SqlVal), .int (limit + 1)]
  return withSeq s (ok (page (rows.map fun r => (r[0]!.nat!, orderJson r)) limit))

def getOrder (c : Ctx) (id agentId orderId : String) (byClient : Bool) : H Out := do
  let t ← c.agent agentId "read"
  let a ← c.actor id
  let s ← a.state.get
  let some h := companyOf s t | notFound
  let r? ← c.withDb fun db =>
    if byClient then
      Db.query1 db ("SELECT " ++ orderCols ++ " FROM orders WHERE world_id = ? AND holder = ? AND client_order_id = ?")
        #[.text id, .text h, .text orderId]
    else match parseId "ord" orderId with
      | some n => orderRow? db id h n
      | none => pure none
  let some r := r? | notFound
  return withSeq s (ok (← c.withDb (orderDetail · id r)))

def listFills (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "read"
  let a ← c.actor id
  let sym := c.req.param "symbol"
  if let some x := sym then unless validSymbol x do badParam "Invalid symbol." (some "symbol")
  let limit ← qNat c.req "limit" 1 500 100
  let cursor ← qCursor c.req
  let s ← a.state.get
  let some h := companyOf s t | return withSeq s (ok (page #[] limit))
  let rows ← c.withDb fun db => Db.queryP db
    ("SELECT seq, data FROM fills WHERE world_id = ? AND holder = ? AND seq < ? " ++
     "AND (? IS NULL OR json_extract(data, '$.symbol') = ?) ORDER BY seq DESC LIMIT ?")
    #[.text id, .text h, .int (cursor.getD 1000000000000), (sym : SqlVal), (sym : SqlVal), .int (limit + 1)]
  return withSeq s (ok (page (rows.map fun r => (r[0]!.nat!, (Json.parse r[1]!.str!).toOption.getD Json.null)) limit))

def listBonds (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "read"
  let a ← c.actor id
  -- default `active`; `all` lists every bond (openapi.yaml)
  let status : Option String := match ← qEnum c.req "status" ["active", "matured", "redeemedEarly", "liquidated", "all"] with
    | none => some "active"
    | some "all" => none
    | v => v
  let s ← a.state.get
  let some h := companyOf s t | return withSeq s (ok (Json.mkObj [("items", Json.arr #[])]))
  let rows ← c.withDb fun db => Db.queryP db
    ("SELECT " ++ bondCols ++ " FROM bonds WHERE world_id = ? AND holder = ? AND (? IS NULL OR status = ?) ORDER BY id DESC")
    #[.text id, .text h, (status : SqlVal), (status : SqlVal)]
  return withSeq s (ok (Json.mkObj [("items", Json.arr (rows.map (bondJson s)))]))

def listLedger (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "read"
  let a ← c.actor id
  let limit ← qNat c.req "limit" 1 500 100
  let cursor ← qCursor c.req
  let s ← a.state.get
  let some h := companyOf s t | return withSeq s (ok (page #[] limit))
  -- sort key: seq · 1000 + k
  let rows ← c.withDb fun db => Db.queryP db
    "SELECT seq * 1000 + k AS key, data FROM ledger WHERE world_id = ? AND holder = ? AND seq * 1000 + k < ? ORDER BY key DESC LIMIT ?"
    #[.text id, .text h, .int (cursor.getD 1000000000000000), .int (limit + 1)]
  return withSeq s (ok (page (rows.map fun r => (r[0]!.nat!, (Json.parse r[1]!.str!).toOption.getD Json.null)) limit))

/-! ## The decision snapshot (§6.4) -/

def snapshot (c : Ctx) (id agentId : String) : H Out := do
  let t ← c.agent agentId "read"
  let a ← c.actor id
  let nExec ← qNat c.req "executions" 0 20 5
  let nFills ← qNat c.req "fills" 0 100 20
  let symFilter := (c.req.param "symbols").map fun v => (v.splitOn ",").map (·.trimAscii.toString) |>.filter (· ≠ "")
  let s ← a.state.get
  let names ← c.names
  let cfg := s.config
  let h? := companyOf s t
  let wt ← a.worldTime c.now
  let world := Json.mkObj [("id", Json.str id), ("status", worldStatusJson s), ("mode", toJson cfg.matching.mode),
    ("worldTime", jTime (max wt s.time)), ("dayLengthSeconds", jNat cfg.dayLengthSeconds), ("schedule", scheduleJson s),
    ("endsAt", jTime cfg.endsAt), ("halted", toJson (worldHalted s))]
  let body ← c.withDb fun db => do
    let company ← match h? with
      | none => pure Json.null
      | some h => do
        let co := (s.company? h).get!
        let rank := ((s.valuation.leaderboard.find? (·.symbol == h)).bind (·.rank))
        let pending ← Db.query1 db ("SELECT " ++ corporateCols ++ " FROM corporate_actions WHERE world_id = ? AND symbol = ? AND kind = 'dividend' AND status = 'declared'")
          #[.text id, .text h]
        let r := cfg.rules
        let issued := co.issued
        let treasury := s.treasury h
        let buys := s.openQty h h .buy
        let q1 := s.outstanding h * r.maxIssueBpsPer7Days / 10000 - s.issuedLastWeek co s.time
        let q2 := if r.maxTreasuryBps ≥ 10000 then q1
          else (issued * r.maxTreasuryBps - (treasury + buys) * 10000) / (10000 - r.maxTreasuryBps)
        let base := companyJson s names h (← stats24 db id h s.time)
        pure (base.setObjVal! "rank" (jOpt jNat rank)
          |>.setObjVal! "pendingDividend" ((pending.map corporateJson).getD Json.null)
          |>.setObjVal! "issueAllowance" (jNat (if co.status == .active then min q1 q2 else 0))
          |>.setObjVal! "treasuryRoom" (jNat (issued * r.maxTreasuryBps / 10000 - treasury - buys))
          |>.setObjVal! "frozen" (toJson (s.holder h).frozen))
    let hd : Holder := match h? with
      | some h => s.holder h
      | none => { id := "", kind := .company }
    let navCents := match h? with
      | some h => ((s.company? h).map (·.nav)).getD 0
      | none => 0
    let account := Json.mkObj [("cashCents", jInt hd.cash), ("reservedCashCents", jInt hd.reservedCash),
      ("availableCashCents", jInt hd.availableCash), ("navCents", jInt navCents)]
    let positions := hd.positions.toArray.map fun (x, q) => positionJson s hd x q
    let bonds ← match h? with
      | none => pure #[]
      | some h => do
        let rows ← Db.queryP db ("SELECT " ++ bondCols ++ " FROM bonds WHERE world_id = ? AND holder = ? AND status = 'active' ORDER BY id")
          #[.text id, .text h]
        pure (rows.map (bondJson s))
    let (openOrders, fills) ← match h? with
      | none => pure (#[], #[])
      | some h => do
        let os ← Db.queryP db ("SELECT " ++ orderCols ++ " FROM orders WHERE world_id = ? AND holder = ? AND status IN ('open', 'pending') ORDER BY id")
          #[.text id, .text h]
        let fs ← Db.queryP db "SELECT data FROM fills WHERE world_id = ? AND holder = ? ORDER BY seq DESC LIMIT ?"
          #[.text id, .text h, .int nFills]
        pure (os.map orderJson, fs.filterMap fun r => (Json.parse r[0]!.str!).toOption)
    let mut market := #[]
    for (sym, co) in s.companies do
      if co.status != .active then continue
      if let some fs := symFilter then if !fs.contains sym then continue
      let some i := MarketData.summary s sym | continue
      let b := MarketData.book s sym 1
      let execs ← Db.queryP db "SELECT symbol, time, price, quantity, auction_id FROM executions WHERE world_id = ? AND symbol = ? ORDER BY seq DESC LIMIT ?"
        #[.text id, .text sym, .int nExec]
      let st ← stats24 db id sym s.time
      let (restricted, room) := match h? with
        | some h =>
          let restricted := s.sameOwnerRestricted h sym || h == sym
          let cap := co.issued * cfg.rules.maxStakeBps / 10000
          (restricted, cap - hd.position sym - s.openQty h sym .buy)
        | none => (false, co.issued * cfg.rules.maxStakeBps / 10000)
      let crossRoom := co.issued * cfg.rules.maxCrossHoldingBps / 10000 - s.crossHeld sym
      let quote (ls : Array Level) := match ls[0]? with
        | some l => Json.mkObj [("price", jNat l.price), ("quantity", jNat l.quantity)]
        | none => Json.null
      market := market.push (Json.mkObj [("symbol", Json.str sym), ("name", Json.str co.name),
        ("phase", phaseJson i.phase), ("refPrice", jNat (max 1 i.refPrice)), ("markPrice", jNat (max 1 i.markPrice)),
        ("lastPrice", jOpt jNat i.lastPrice), ("bvpsCents", jInt i.bvpsCents), ("navCents", jInt i.navCents),
        ("outstanding", jNat i.outstanding), ("bestBid", quote b.bids), ("bestAsk", quote b.asks),
        ("indicative", indicativeJson s sym), ("change24hBps", jOpt jInt st.change), ("volume24h", jNat st.volume),
        ("recentExecutions", Json.arr (execs.map executionJson)), ("restricted", toJson restricted),
        ("stakeRoom", jNat room), ("crossHoldingRoom", jNat crossRoom)])
    let e := cfg.economics
    return Json.mkObj [("seq", jNat s.seq), ("world", world), ("company", company), ("account", account),
      ("positions", Json.arr positions), ("bonds", Json.arr bonds), ("openOrders", Json.arr openOrders),
      ("recentFills", Json.arr fills), ("market", Json.arr market),
      ("bondRates", Json.arr (e.bondRates.map fun r => Json.mkObj [("maturityDays", jNat r.maturityDays), ("rateBpsPerDay", jNat r.rateBpsPerDay)])),
      ("fees", Json.mkObj [("tradeFeeBps", jNat e.tradeFeeBps), ("issueFeeBps", jNat e.issueFeeBps),
        ("dividendTaxBps", jNat e.dividendTaxBps), ("orderFeeCents", jNat e.orderFeeCents),
        ("earlyRedemptionPenaltyBps", jNat e.earlyRedemptionPenaltyBps)]),
      ("limits", Json.mkObj [("openOrders", jNat openOrders.size), ("maxOpenOrders", jNat cfg.rules.maxOpenOrders),
        ("rateLimitRemaining", jNat c.limit.remaining), ("orderRateLimitRemaining", jNat c.orderRemaining)])]
  return withSeq s (ok body)

/-! ## Health (§9.3) -/

def health (c : Ctx) : H Out := do
  let dbOk ← try
      let _ ← c.withDb (Db.query1 · "SELECT 1")
      pure true
    catch _ => pure false
  let mut worlds := #[]
  let mut open_ := 0
  let mut maxLag := 0
  let mut failing := !dbOk
  for (id, a) in (← c.app.actors.get).toList do
    let s ← a.state.get
    if s.status == .ended then continue
    let lag ← a.currentLag
    if lag > 5000 then failing := true
    -- sandboxes only in the aggregate, except for admins (§9.3)
    if a.row.kind == .public || (c.token.isNone && c.session.any (·.isAdmin)) then
      worlds := worlds.push (Json.mkObj [("id", Json.str id), ("seq", jNat s.seq), ("lagMs", jNat lag)])
    if a.row.kind == .sandbox then
      open_ := open_ + 1
      maxLag := max maxLag lag
  let body := Json.mkObj [("status", Json.str (if failing then "failing" else "ok")), ("version", Json.str c.app.version),
    ("database", Json.str (if dbOk then "ok" else "failing")), ("worlds", Json.arr worlds),
    ("sandboxes", Json.mkObj [("open", jNat open_), ("maxLagMs", jNat maxLag)])]
  return { status := if failing then 503 else 200, body }

end Agora.Server.Api
