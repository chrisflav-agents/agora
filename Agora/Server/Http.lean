import Std.Http
import Agora.Server.Api.Owner
import Agora.Server.Ui

/-!
# HTTP (docs/design.md §6, §9.1, §9.3)

The router of the API, the request pipeline (request id, bearer and session authentication, CSRF
checks, rate limits, problem details, security and CORS headers, the activity log of agent
requests, metrics),
the event stream (§6.9) and the wiring into `Std.Http`'s HTTP/1.1 server: the HTTP server that ships
with the Lean toolchain, so the binary needs no other dependency (§6).

Paths under `/api/v1` are the API; other paths under `/api/` are `404` problems. Every other path
belongs to the built UI (§8.1, §9.1), served from `server.uiDir` by `Agora.Server.Ui` for `GET` and
`HEAD` (static files, `index.html` with the client configuration as the fallback of the app's
routes); other methods there, or a server without a UI, get a `404` problem.
-/

open Std.Http Std.Http.Server Std.Async Std.Net Lean

namespace Agora.Server.Api

/-- The route template of a path (for logs, metrics and the activity log). -/
def template (segs : List String) : String :=
  let rec go : List String → List String
    | "worlds" :: _ :: rest => "worlds" :: "{worldId}" :: go rest
    | "agents" :: _ :: rest => "agents" :: "{agentId}" :: go rest
    | "companies" :: _ :: rest => "companies" :: "{symbol}" :: go rest
    | "orders" :: "by-client-id" :: _ :: rest => "orders" :: "by-client-id" :: "{clientOrderId}" :: go rest
    | "orders" :: _ :: rest => "orders" :: "{orderId}" :: go rest
    | "bonds" :: _ :: rest => "bonds" :: "{bondId}" :: go rest
    | "auctions" :: _ :: rest => "auctions" :: "{auctionId}" :: go rest
    | "tokens" :: _ :: rest => "tokens" :: "{tokenId}" :: go rest
    | "accounts" :: _ :: rest => "accounts" :: "{accountId}" :: go rest
    | "identities" :: _ :: rest => "identities" :: "{identityId}" :: go rest
    | "holders" :: _ :: rest => "holders" :: "{holderId}" :: go rest
    | x :: rest => x :: go rest
    | [] => []
  "/" ++ "/".intercalate (go segs)

/-- Whether a request changes orders (the second bucket of §6.8). -/
def orderChanging (method : String) (segs : List String) : Bool :=
  method != "GET" && (match segs with
    | "worlds" :: _ :: "agents" :: _ :: _ => true
    | _ => false)

/-- The endpoints that only an owner session uses: same-origin only, no CORS headers (§6.11). -/
def sessionOnly (method : String) (segs : List String) : Bool :=
  match segs with
  | "auth" :: _ | ["session"] | "account" :: _ | "agents" :: _ | "admin" :: _ => true
  | ["worlds"] => method == "POST"
  | ["worlds", _] => method == "PATCH"
  | _ => false

/-- Login, registration and linking (§6.8: their own bucket per client IP, and per handle in the
handler). -/
def loginRoute (method : String) (segs : List String) : Bool :=
  match method, segs with
  | "POST", ["auth", "login"] | "POST", ["auth", "register"] | "POST", ["auth", "oidc", "link"]
  | "GET", ["auth", "oidc", "login"] | "GET", ["auth", "oidc", "callback"] => true
  | _, _ => false

/-- The endpoints that hash passwords (Argon2id): run on a dedicated thread (`Password.gate`). -/
def hashingRequest (r : Req) : Bool :=
  -- a password in the body: only then do these hash (a change of the display name or a link with a
  -- recent provider login does not, and a link's provider lookup should not hold a thread slot)
  let hasPassword := match Json.parse r.body with
    | .ok (.obj kvs) => kvs.contains "password"
    | _ => false
  match r.method, r.segs with
  | "POST", ["auth", "login"] | "POST", ["auth", "register"] => true
  | "PATCH", ["account"] | "POST", ["auth", "oidc", "link"] => hasPassword
  | _, _ => false

def unsafeMethod (m : String) : Bool := m == "POST" || m == "PATCH" || m == "PUT" || m == "DELETE"

def dispatch (c : Ctx) : H Out := do
  match c.req.method, c.req.segs with
  | "POST", ["auth", "register"] => register c
  | "POST", ["auth", "login"] => login c
  | "POST", ["auth", "logout"] => logout c
  | "GET", ["auth", "oidc", "login"] => oidcLogin c
  | "GET", ["auth", "oidc", "callback"] => oidcCallback c
  | "POST", ["auth", "oidc", "link"] => oidcLink c
  | "GET", ["session"] => getSession c
  | "PATCH", ["account"] => updateAccount c
  | "GET", ["account", "identities"] => listIdentities c
  | "DELETE", ["account", "identities", i] => unlinkIdentity c i
  | "GET", ["agents"] => listAgents c
  | "POST", ["agents"] => createAgent c
  | "GET", ["agents", a] => getAgent c a
  | "PATCH", ["agents", a] => updateAgent c a
  | "DELETE", ["agents", a] => deactivateAgent c a
  | "GET", ["agents", a, "tokens"] => listTokens c a
  | "POST", ["agents", a, "tokens"] => createToken c a
  | "DELETE", ["agents", a, "tokens", t] => revokeToken c a t
  | "GET", ["agents", a, "activity"] => listActivity c a
  | "POST", ["worlds"] => createWorld c
  | "PATCH", ["worlds", w] => updateWorld c w
  | "GET", ["admin", "accounts"] => adminListAccounts c
  | "PATCH", ["admin", "accounts", a] => adminUpdateAccount c a
  | "POST", ["admin", "worlds", w, "halt"] => adminHalt c w
  | "POST", ["admin", "worlds", w, "resume"] => adminResume c w
  | "POST", ["admin", "worlds", w, "holders", h, "freeze"] => adminFreeze c w h true
  | "POST", ["admin", "worlds", w, "holders", h, "unfreeze"] => adminFreeze c w h false
  | "POST", ["admin", "worlds", w, "companies", s, "disqualify"] => adminDisqualify c w s
  | "GET", ["health"] => health c
  | "GET", ["me"] => getMe c
  | "GET", ["worlds"] => listWorlds c
  | "GET", ["worlds", w] => getWorld c w
  | "POST", ["worlds", w, "clock"] => advanceClock c w
  | "GET", ["worlds", w, "companies"] => listCompanies c w
  | "GET", ["worlds", w, "companies", s] => getCompany c w s
  | "GET", ["worlds", w, "companies", s, "book"] => getBook c w s
  | "GET", ["worlds", w, "companies", s, "executions"] => listExecutions c w s
  | "GET", ["worlds", w, "companies", s, "candles"] => listCandles c w s
  | "GET", ["worlds", w, "auctions"] => listAuctions c w
  | "GET", ["worlds", w, "auctions", a] => getAuction c w a
  | "GET", ["worlds", w, "leaderboard"] => getLeaderboard c w
  | "GET", ["worlds", w, "events"] => listEvents c w
  | "POST", ["worlds", w, "agents", a, "company"] => foundCompany c w a
  | "GET", ["worlds", w, "agents", a, "snapshot"] => snapshot c w a
  | "GET", ["worlds", w, "agents", a, "orders"] => listOrders c w a
  | "POST", ["worlds", w, "agents", a, "orders"] => placeOrder c w a
  | "DELETE", ["worlds", w, "agents", a, "orders"] => cancelAll c w a
  | "GET", ["worlds", w, "agents", a, "orders", "by-client-id", o] => getOrder c w a o true
  | "GET", ["worlds", w, "agents", a, "orders", o] => getOrder c w a o false
  | "DELETE", ["worlds", w, "agents", a, "orders", o] => cancelOrder c w a o
  | "GET", ["worlds", w, "agents", a, "fills"] => listFills c w a
  | "GET", ["worlds", w, "agents", a, "bonds"] => listBonds c w a
  | "POST", ["worlds", w, "agents", a, "bonds"] => bondCreate c w a
  | "POST", ["worlds", w, "agents", a, "bonds", b, "redeem"] => bondRedeem c w a b
  | "GET", ["worlds", w, "agents", a, "ledger"] => listLedger c w a
  | "POST", ["worlds", w, "agents", a, "company", "dividends"] => corporate c w a "dividend"
  | "POST", ["worlds", w, "agents", a, "company", "issues"] => corporate c w a "issue"
  | "POST", ["worlds", w, "agents", a, "company", "retirements"] => corporate c w a "retirement"
  | "POST", ["worlds", w, "agents", a, "company", "liquidation"] => liquidateCompany c w a
  | _, _ => notFound

def securityHeaders (app : App) : Array (String × String) :=
  let base := #[("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "same-origin"),
    ("X-Frame-Options", "DENY"), ("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'"),
    ("Cache-Control", "no-store")]
  if app.config.publicUrl.startsWith "https://" then
    base.push ("Strict-Transport-Security", "max-age=31536000")
  else base

def corsHeaders : Array (String × String) :=
  #[("Access-Control-Allow-Origin", "*"),
    ("Access-Control-Expose-Headers", "Request-Id, Agora-World-Seq, Idempotent-Replayed, RateLimit-Limit, RateLimit-Remaining, RateLimit-Reset, Retry-After")]

/-- The result of authentication and rate limiting, shared by the normal pipeline and the stream. -/
structure Admitted where
  token : Option Identity.TokenInfo
  session : Option Auth.SessionInfo := none
  limit : Limit
  orderRemaining : Nat

/-- The credentials of an `Authorization: Bearer …` header (the scheme is case-insensitive,
RFC 7235). -/
def bearer (r : Req) : Option String := do
  let h ← r.header "authorization"
  if (h.take 7).toString.toLower == "bearer " then some (h.drop 7).toString.trimAscii.toString else none

def admit (app : App) (r : Req) (now : Nat) : IO (Except ApiError Admitted) := do
  let token ← match bearer r with
    | some t => app.db.run (Identity.authenticate · t now)
    | none => pure none
  let l := app.config.limits
  if (bearer r).isSome && token.isNone then
    -- failed attempts count against the client's anonymous bucket, so tokens cannot be guessed fast
    match ← rateLimit app [(s!"ip:{r.client}", l.anonymousRequestsPerMinute, l.anonymousBurst)] now with
    | .error e => return .error e
    | .ok limit =>
      return .error { status := 401, code := "unauthenticated", detail := "The token is invalid, expired or revoked.",
                      headers := limit.headers }
  -- the session cookie counts only without a bearer token (which needs no CSRF protection)
  let session ← match bearer r, Auth.cookie? (r.header "cookie") Auth.sessionCookie with
    | none, some raw => app.db.run (Auth.lookup · raw app.config.sessionDays now)
    | _, _ => pure none
  let buckets := match token, session with
    | some t, _ =>
      [(s!"agent:{t.agentId}", l.agentRequestsPerMinute, l.agentBurst)] ++
      (if orderChanging r.method r.segs then [(s!"orders:{t.agentId}", l.agentOrderRequestsPerMinute, l.agentOrderBurst)] else []) ++
      [(s!"owner:{t.ownerId}", l.ownerRequestsPerMinute, l.ownerBurst)]
    | none, some s => [(s!"owner:{s.accountId}", l.ownerRequestsPerMinute, l.ownerBurst)]
    | none, none => [(s!"ip:{r.client}", l.anonymousRequestsPerMinute, l.anonymousBurst)]
  let buckets := buckets ++
    (if loginRoute r.method r.segs then [(s!"login-ip:{r.client}", l.loginRequestsPerMinute, l.loginBurst)] else [])
  match ← rateLimit app buckets now with
  | .error e => return .error e
  | .ok limit =>
    -- CSRF (§6.2.2): an unsafe request authenticated by the session cookie carries the session's
    -- token and comes from the configured origin; login and registration, if a browser names an
    -- origin, from that origin too
    let origin := Auth.originOf app.config.publicUrl
    let csrfFail (detail : String) : Except ApiError Admitted :=
      .error { status := 403, code := "csrf_failed", detail, headers := limit.headers }
    if unsafeMethod r.method then
      if let some s := session then
        unless (r.header "x-csrf-token").any (Crypto.constEq · s.csrf) do
          return csrfFail "The X-CSRF-Token header is missing or wrong."
        unless r.header "origin" == some origin do
          return csrfFail "The Origin header is missing or not this site."
      else if loginRoute r.method r.segs then
        if let some o := r.header "origin" then
          unless o == origin do return csrfFail "The Origin header is not this site."
    let orderRemaining ← match token with
      | some t => do
        let b := (← app.buckets.get).getD s!"orders:{t.agentId}" { milli := l.agentOrderBurst * 1000, at_ := now }
        pure (min l.agentOrderBurst ((b.milli + (now - b.at_) * l.agentOrderRequestsPerMinute / 60) / 1000))
      | none => pure 0
    return .ok { token, session, limit, orderRemaining }

def recordMetrics (app : App) (route method : String) (status latency : Nat) : IO Unit :=
  app.metrics.modify fun m =>
    let (n, total) := m.requests.getD (route, method, status) (0, 0)
    { m with requests := m.requests.insert (route, method, status) (n + 1, total + latency) }

def logActivity (app : App) (t : Identity.TokenInfo) (r : Req) (status : Nat) (code detail : Option String)
    (latency : Nat) (requestId : String) (now : Nat) : IO Unit := do
  let world : Option String := match r.segs with
    | "worlds" :: w :: _ => some w
    | _ => none
  app.db.run fun c => do
    Db.execP c ("INSERT INTO activity (agent_id, token_id, time, method, route, world_id, status, error_code, error_detail, latency_ms, request_id) " ++
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
      #[.text t.agentId, .text t.tokenId, .int now, .text r.method, .text (template r.segs), (world : SqlVal), .int status,
        (code : SqlVal), (detail : SqlVal), .int latency, .text requestId]

/-- Delete the activity log older than 30 days (§5.9); the server does this every few minutes,
not per request. -/
def pruneActivity (app : App) (now : Nat) : IO Unit :=
  app.db.run fun c => Db.execP c "DELETE FROM activity WHERE time < ?" #[.int ((now : Int) - 30 * 86400000)]

/-- The answer when password hashing is busy (`Password.gate`, `Password.takeThread`). -/
def hashingBusy : ApiError :=
  { status := 503, code := "unavailable", detail := "Too many logins at once; retry shortly.",
    headers := #[("Retry-After", "1")] }

/-- Run the pipeline for one API request; `run` runs the endpoint itself, after authentication,
rate limits and CSRF checks (on another thread, for the endpoints that hash). -/
def handleWith {m : Type → Type} [Monad m] [MonadLiftT IO m] (app : App) (r : Req)
    (run : IO (Except ApiError Out) → m (Except ApiError Out)) (hashingDone : IO Unit := pure ()) : m Out := do
  let requestId := "req_" ++ (← (Crypto.randomAlnum 20 : IO String))
  let start ← (IO.monoMsNow : IO Nat)
  let now ← (wallNow : IO Nat)
  let (out, token, err) ← match ← (admit app r now : IO _) with
    | .error e => pure ({ status := e.status, body := problem app e requestId, headers := e.headers }, none, some e)
    | .ok adm =>
      let ctx : Ctx := { app, req := r, token := adm.token, session := adm.session, now, requestId,
                         limit := adm.limit, orderRemaining := adm.orderRemaining, hashingDone }
      let res ← run do
        try dispatch ctx |>.run
        catch e =>
          if Password.isBusy e then
            pure (.error hashingBusy)
          else
            IO.eprintln s!"{requestId}: internal error: {e}"
            pure (.error { status := 500, code := "internal", detail := "Internal error." })
      -- a session whose expiry slid gets its cookie again (unless the response sets it anyway)
      let renew := match adm.session.bind (·.renewedCookie) with
        | some ck => #[("Set-Cookie", ck)]
        | none => #[]
      match res with
      | .ok o =>
        let renew := if o.headers.any (·.1 == "Set-Cookie") then #[] else renew
        pure ({ o with headers := o.headers ++ renew ++ adm.limit.headers }, adm.token, none)
      | .error e => pure ({ status := e.status, body := problem app e requestId,
                            headers := (if e.headers.any (·.1 == "RateLimit-Limit") then e.headers else e.headers ++ adm.limit.headers),
                            contentType := "application/problem+json" }, adm.token, some e)
  let out := if err.isSome then { out with contentType := "application/problem+json" } else out
  let out := if out.headers.any (·.1 == "RateLimit-Limit") then out
    else { out with headers := out.headers ++ ({ limit := 0, remaining := 0, reset := 0 } : Limit).headers }
  let latency := (← (IO.monoMsNow : IO Nat)) - start
  (recordMetrics app (template r.segs) r.method out.status latency : IO Unit)
  if let some t := token then
    (logActivity app t r out.status (err.map (·.code)) (err.map (·.detail)) latency requestId now : IO Unit)
  let cors := if sessionOnly r.method r.segs then #[] else corsHeaders
  return { out with headers := #[("Request-Id", requestId)] ++ out.headers ++ securityHeaders app ++ cors }

/-- Run the pipeline for one API request on the calling thread. -/
def handle (app : App) (r : Req) : IO Out := handleWith app r id

/-! ## The event stream (§6.9) -/

structure StreamPos where
  seq : Nat
  k : Nat
  deriving Inhabited, BEq

def parseLastEventId (s : String) : Option StreamPos := do
  let parts := s.splitOn "."
  guard (parts.length == 2)
  return { seq := ← parts[0]!.toNat?, k := ← parts[1]!.toNat? }

def frame (id : Option StreamPos) (type : String) (data : Json) : String :=
  let idLine := match id with
    | some p => s!"id: {p.seq}.{p.k}\n"
    | none => ""
  s!"{idLine}event: {type}\ndata: {data.compress}\n\n"

/-- The messages after `pos` that a subscriber with `holder` may see (public ones and the
holder's private ones), in `(seq, k)` order, with order and bond messages filled in. -/
def messagesAfter (db : SQLite) (w : WorldActor) (pos : StreamPos) (holder : Option HolderId) (types : Option (List String)) :
    IO (Array (StreamPos × String × Json)) := do
  let rows ← Db.queryP db
    "SELECT seq, k, holder, type, data FROM stream WHERE world_id = ? AND (seq > ? OR (seq = ? AND k > ?)) ORDER BY seq, k LIMIT 500"
    #[.text w.row.id, .int pos.seq, .int pos.seq, .int pos.k]
  let s ← w.state.get
  let mut out := #[]
  for r in rows do
    let p : StreamPos := { seq := r[0]!.nat!, k := r[1]!.nat! }
    let h := r[2]!.str?
    let ty := r[3]!.str!
    if h.isSome && h != holder then
      out := out.push (p, "", Json.null)  -- position only: skipped
      continue
    if let some ts := types then
      if !ts.contains ty then
        out := out.push (p, "", Json.null)
        continue
    let data := (Json.parse r[4]!.str!).toOption.getD Json.null
    let data ← match ty with
      | "order" =>
        let oid := (data.getObjValAs? Nat "orderId").toOption.getD 0
        let row ← orderRow? db w.row.id (h.getD "") oid
        pure (Json.mkObj [("type", "order"), ("order", (row.map orderJson).getD Json.null)])
      | "bond" =>
        let bid := (data.getObjValAs? Nat "bondId").toOption.getD 0
        let row ← Db.query1 db ("SELECT " ++ bondCols ++ " FROM bonds WHERE world_id = ? AND id = ?") #[.text w.row.id, .int bid]
        pure (Json.mkObj [("type", "bond"), ("bond", (row.map (bondJson s)).getD Json.null)])
      | _ => pure data
    out := out.push (p, ty, data)
  return out

/-- Whether `pos` can be resumed from: it lies within the retained messages (§6.9). -/
def resumable (db : SQLite) (w : WorldActor) (pos : StreamPos) (current : Nat) : IO Bool := do
  if pos.seq > current then return false
  if pos.seq == current then return true
  let oldest ← Db.query1 db "SELECT MIN(seq) FROM stream WHERE world_id = ?" #[.text w.row.id]
  match oldest with
  | some r => match r[0]! with
    | .null => return false
    | v => return v.nat! ≤ pos.seq + 1
  | none => return false

end Agora.Server.Api

namespace Agora.Server

open Api

structure AppHandler where
  app : App

def headerOf (r : Request Body.Stream) (name : String) : Option String :=
  (Header.Name.ofString? name).bind (r.line.headers.get? ·) |>.map toString

def clientOf (app : App) (r : Request Body.Stream) : String :=
  match r.extensions.get Server.RemoteAddr with
  | some peer =>
    let ip := toString peer.addr.ipAddr
    if app.config.trustedProxies.contains ip then
      match headerOf r "x-forwarded-for" with
      | some fwd => (((fwd.splitOn ",").getLast?.map (·.trimAscii.toString)).getD ip)
      | none => ip
    else ip
  | none => "unknown"

def statusOf (n : Nat) : Status := (Status.ofCode none n.toUInt16).getD .internalServerError

def respond (o : Out) : Async (Response Body.Stream) := do
  let bytes := if o.status == 204 || o.status == 302 then ByteArray.empty else (o.body.compress ++ "\n").toUTF8
  let b := (Response.withStatus (statusOf o.status)).header! "Content-Type" o.contentType
  let b := o.headers.foldl (fun b (k, v) => b.header! k v) b
  let st ← Body.fromBytes bytes
  return b.body st

/-- How often an open stream checks that its token or session still stands (ms). -/
def authRecheckMs : Nat := 2000

/-- The streaming response of `GET /worlds/{worldId}/stream`. -/
def streamResponse (app : App) (r : Req) (worldId : String) : IO (Except Out (Response.Builder × (Body.Stream → Async Unit))) := do
  let requestId := "req_" ++ (← Crypto.randomAlnum 20)
  let now ← wallNow
  let fail (e : ApiError) : Out :=
    { status := e.status, body := problem app e requestId, contentType := "application/problem+json",
      headers := #[("Request-Id", requestId)] ++ e.headers ++ securityHeaders app ++ corsHeaders }
  match ← admit app r now with
  | .error e => return .error (fail e)
  | .ok adm =>
    let ctx : Api.Ctx := { app, req := r, token := adm.token, session := adm.session, now, requestId, limit := adm.limit }
    match ← (ctx.actor worldId).run with
    | .error e => return .error (fail e)
    | .ok w =>
      -- an owner session names one of its own agents for that agent's private events (§6.9)
      let sessionReader ← match adm.token, adm.session, r.param "agentId" with
        | none, some sess, some aid =>
          match ← app.db.run (Db.query1 · "SELECT handle FROM agents WHERE id = ? AND owner_id = ?"
              #[.text aid, .text sess.accountId]) with
          | some row => pure (some ({ tokenId := "", agentId := aid, agentHandle := row[0]!.str!,
                                      ownerId := sess.accountId, scopes := ["read"] } : Identity.TokenInfo))
          | none => return .error (fail { status := 404, code := "not_found", detail := "Not found." })
        | _, _, _ => pure none
      -- concurrent streams in total, per agent and per IP (§6.8), checked and taken in one step
      let l := app.config.limits
      let keys := [("all", l.sseStreamsTotal), (s!"ip:{r.client}", l.sseStreamsPerIp)] ++
        (match adm.token with | some t => [(s!"agent:{t.agentId}", l.sseStreamsPerAgent)] | none => [])
      let taken ← app.streams.modifyGet fun m =>
        if keys.any (fun (k, n) => m.getD k 0 ≥ n) then (false, m)
        else (true, keys.foldl (fun m (k, _) => m.insert k (m.getD k 0 + 1)) m)
      if !taken then
        return .error (fail { status := 429, code := "rate_limited", detail := "Too many open streams.",
                              headers := #[("Retry-After", "5")] })
      app.metrics.modify fun m => { m with sseOpen := m.sseOpen + 1 }
      let types := (r.param "types").map fun v => (v.splitOn ",").map (·.trimAscii.toString)
      let reader := (adm.token.filter (·.has "read")).orElse fun _ => sessionReader
      let last := (r.header "last-event-id").bind parseLastEventId
      let lastRaw := r.header "last-event-id"
      let builder := (Response.withStatus .ok).header! "Content-Type" "text/event-stream"
        |>.header! "Cache-Control" "no-cache" |>.header! "X-Accel-Buffering" "no"
        |>.header! "Request-Id" requestId
      let builder := (adm.limit.headers ++ securityHeaders app ++ corsHeaders).foldl
        (fun b (k, v) => if k == "Cache-Control" then b else b.header! k v) builder
      let gen (out : Body.Stream) : Async Unit := do
        let send (s : String) : Async Unit := out.send (Chunk.ofByteArray s.toUTF8)
        try
          let s ← (w.state.get : IO WorldState)
          let holderNow : IO (Option HolderId) := do
            match reader with
            | some t => return (← w.state.get).agents.get? t.agentId
            | none => return none
          let wt ← (w.worldTime (← (wallNow : IO Nat)) : IO Time)
          send (frame none "hello" (Json.mkObj [("type", "hello"), ("worldId", Json.str worldId), ("seq", jNat s.seq),
            ("serverTime", jTime (← (wallNow : IO Nat))), ("worldTime", jTime (max wt s.time)),
            ("private", match reader with | some t => Json.str t.agentId | none => Json.null)]))
          let start : StreamPos ← match last, lastRaw with
            | some p, _ =>
              if ← (app.db.run (resumable · w p s.seq) : IO Bool) then pure p
              else
                send (frame none "resync" (Json.mkObj [("type", "resync"), ("seq", jNat s.seq)]))
                pure { seq := s.seq, k := 1000000 }
            | none, some _ =>
              send (frame none "resync" (Json.mkObj [("type", "resync"), ("seq", jNat s.seq)]))
              pure { seq := s.seq, k := 1000000 }
            | none, none => pure { seq := s.seq, k := 1000000 }
          let mut pos := start
          let mut lastBeat ← (IO.monoMsNow : IO Nat)
          let mut lastPing := lastBeat
          let mut lastAuth := lastBeat
          let mut books : Std.HashMap Symbol String := {}
          let wantsBook := (types.map (·.contains "book")).getD true
          while true do
            -- the token must still stand (§6.2.3: revocation is immediate): revoked, expired or
            -- deactivated, the stream ends; a reconnect then gets 401
            -- the same for an owner session (§6.2.2): logged out, expired, ended by a password
            -- change, the account disabled, the world no longer visible to it, or the agent no
            -- longer the account's
            let tm ← (IO.monoMsNow : IO Nat)
            if tm - lastAuth ≥ authRecheckMs then
              lastAuth := tm
              let now ← (wallNow : IO Nat)
              match adm.token, adm.session with
              | some t, _ =>
                unless ← (app.db.run (Identity.stillValid · t.tokenId now) : IO Bool) do break
              | none, some sess =>
                let agent := sessionReader.map (·.agentId)
                -- and the world must still be visible to it (§6.2.4): an admin demoted while
                -- watching another owner's sandbox loses the stream
                let row := w.row
                let sees (acc role : String) : Bool :=
                  row.kind == .public || row.ownerId == some acc || role == "admin"
                unless ← (app.db.run (Auth.sessionStillValid · sess.idHash agent now sees) : IO Bool) do break
              | none, none => pure ()
            let holder ← (holderNow : IO (Option HolderId))
            let msgs ← (app.db.run (messagesAfter · w pos holder types) : IO _)
            for (p, ty, data) in msgs do
              if !ty.isEmpty then send (frame (some p) ty data)
              pos := p
            -- the book of every symbol whose top 5 changed (derived, coalesced per poll)
            if wantsBook then
              let st ← (w.state.get : IO WorldState)
              for sym in st.companies.keys do
                let b := (bookJson st sym 5).setObjVal! "type" (Json.str "book")
                let enc := b.compress
                if books.get? sym != some enc then
                  if books.contains sym || !(MarketData.book st sym 1).bids.isEmpty || !(MarketData.book st sym 1).asks.isEmpty then
                    send (frame none "book" b)
                  books := books.insert sym enc
            let t ← (IO.monoMsNow : IO Nat)
            -- a comment line now and then, so that a closed connection is noticed (and its slot
            -- in the stream limits freed) even when nothing happens in the world
            if t - lastPing ≥ 1000 then
              send ":\n\n"
              lastPing := t
            if ← out.isClosed then break
            if t - lastBeat ≥ 15000 then
              let st ← (w.state.get : IO WorldState)
              let wt ← (w.worldTime (← (wallNow : IO Nat)) : IO Time)
              send (frame none "heartbeat" (Json.mkObj [("type", "heartbeat"), ("worldTime", jTime (max wt st.time))]))
              lastBeat := t
            if msgs.size < 500 then Std.Async.sleep 250
        finally
          (app.streams.modify fun m => keys.foldl (fun m (k, _) => m.insert k (m.getD k 1 - 1)) m : IO Unit)
          (app.metrics.modify fun m => { m with sseOpen := m.sseOpen - 1 } : IO Unit)
      return .ok (builder, gen)

def toReq (app : App) (r : Request Body.Stream) (segs : List String) (body : String) : Req :=
  { method := toString r.line.method
    segs
    query := r.line.uri.query.toArray.toList.filterMap fun (k, v) => do
      let k ← k.decode
      return (k, (v.bind (·.decode)).getD "")
    header := fun n => headerOf r n
    body
    client := clientOf app r }

instance : Handler AppHandler where
  ResponseBody := Body.Stream
  onRequest h req := do
    let app := h.app
    let segs := (req.line.uri.path.toDecodedSegments.filter (· ≠ "")).toList
    match segs with
    | "api" :: "v1" :: rest =>
      if req.line.method == .options then
        -- CORS preflight (§6.11); none for the session-only endpoints, which stay same-origin
        let wanted := (headerOf req "access-control-request-method").getD "GET"
        if sessionOnly wanted.toUpper rest then
          return ← respond { status := 204, headers := securityHeaders app }
        return ← respond { status := 204, headers := corsHeaders ++
          #[("Access-Control-Allow-Methods", "GET, POST, DELETE"),
            ("Access-Control-Allow-Headers", "Authorization, Content-Type, Idempotency-Key, Last-Event-ID"),
            ("Access-Control-Max-Age", "600")] }
      let body ← try
          let b : String ← req.body.readAll (maximumSize := some (maxBody + 1).toUInt64)
          pure (some b)
        catch _ => pure none
      let r := toReq app req rest (body.getD "")
      let r := { r with tooLarge := body.isNone }
      match req.line.method, rest with
      | .get, ["worlds", w, "stream"] =>
        match ← (streamResponse app r w : IO _) with
        | .error o => respond o
        | .ok (builder, gen) =>
          let st ← Body.stream gen
          return builder.body st
      | _, _ =>
        if hashingRequest r then
          -- Argon2id may wait for a permit and takes 64 MiB and ~100 ms: not on a worker thread.
          -- The rate limits are checked before (`handleWith`), and the threads are bounded, so a
          -- flood of logins neither starts a thread per request nor waits for one.
          -- The slot is freed when the request ends, or earlier once it has hashed (`hashingDone`).
          let held ← (IO.mkRef false : BaseIO (IO.Ref Bool))
          let release : IO Unit := do if ← held.modifyGet (·, false) then Password.releaseThread
          let o ← handleWith (m := Async) (hashingDone := release) app r fun act => do
            unless ← (Password.takeThread : BaseIO Bool) do return .error hashingBusy
            held.set true
            let res ← Async.ofIOTask (IO.asTask (prio := .dedicated) (try act finally release))
            IO.ofExcept res
          respond o
        else respond (← (handle app r : IO Out))
    | _ =>
      let requestId := "req_" ++ (← (Crypto.randomAlnum 20 : IO String))
      let nf : Out := {
        status := 404, contentType := "application/problem+json", headers := #[("Request-Id", requestId)]
        body := problem app { status := 404, code := "not_found", detail := "Not found." } requestId }
      let isApi := match segs with
        | "api" :: _ => true
        | _ => false
      -- the built UI (§9.1): `GET` and `HEAD` only, by the decoded segments as sent (an empty one
      -- names no file); `Std.Http` sends no body for `HEAD`, with the length `GET` would have
      if isApi || !(req.line.method == .get || req.line.method == .head) then return ← respond nf
      match ← (Ui.serve app.config req.line.uri.path.toDecodedSegments.toList : IO _) with
      | none => respond nf
      | some u =>
        let b := (Response.withStatus .ok).header! "Content-Type" u.contentType
        let b := u.headers.foldl (fun b (k, v) => b.header! k v) b
        return b.body (← Body.fromBytes u.body)
  onFailure _ err := do
    IO.eprintln s!"connection error: {err}"

/-! ## Metrics (§9.3) -/

def metricsText (app : App) : IO String := do
  let m ← app.metrics.get
  let mut out := "# TYPE agora_http_requests_total counter\n"
  for ((route, method, status), (n, _)) in m.requests.toList do
    out := out ++ s!"agora_http_requests_total\{route=\"{route}\",method=\"{method}\",status=\"{status}\"} {n}\n"
  out := out ++ "# TYPE agora_http_request_duration_ms_sum counter\n"
  for ((route, method, status), (_, total)) in m.requests.toList do
    out := out ++ s!"agora_http_request_duration_ms_sum\{route=\"{route}\",method=\"{method}\",status=\"{status}\"} {total}\n"
  out := out ++ s!"# TYPE agora_rate_limited_total counter\nagora_rate_limited_total {m.rateLimited}\n"
  out := out ++ s!"# TYPE agora_sse_connections gauge\nagora_sse_connections {m.sseOpen}\n"
  out := out ++ "# TYPE agora_world_seq gauge\n# TYPE agora_world_lag_ms gauge\n# TYPE agora_world_orders_open gauge\n"
  for (id, a) in (← app.actors.get).toList do
    let s ← a.state.get
    out := out ++ s!"agora_world_seq\{world=\"{id}\"} {s.seq}\n"
    out := out ++ s!"agora_world_lag_ms\{world=\"{id}\"} {← a.currentLag}\n"
    out := out ++ s!"agora_world_orders_open\{world=\"{id}\"} {s.orders.size}\n"
  return out

structure MetricsHandler where
  app : App

instance : Handler MetricsHandler where
  ResponseBody := Body.Stream
  onRequest h _ := do
    let text ← (metricsText h.app : IO String)
    let st ← Body.fromBytes text.toUTF8
    return (Response.withStatus .ok).header! "Content-Type" "text/plain; version=0.0.4" |>.body st

def socketAddr (listen : String) : Option SocketAddress := do
  let (host, port) ← Config.parseListen listen
  let ip ← IPv4Addr.ofString host
  return .v4 { addr := ip, port }

/-- Start the API listener (and the metrics listener, if configured). -/
def serveHttp (app : App) : Async Std.Http.Server := do
  let some addr := socketAddr app.config.listen | throw (IO.userError s!"cannot listen on {app.config.listen}")
  let httpConfig : Std.Http.Config := { maxHeaders := 100 }
  let server ← Std.Http.Server.serve addr (AppHandler.mk app) httpConfig
  if !app.config.metricsListen.isEmpty then
    if let some maddr := socketAddr app.config.metricsListen then
      let _ ← Std.Http.Server.serve maddr (MetricsHandler.mk app) {}
  return server

end Agora.Server
