import Agora.Server.Api.Handlers

/-!
# The owner-facing endpoints (docs/design.md §2, §6.2, §6.3.2, §6.3.3, §6.3.6, §7)

Registration and password login, the OIDC login with the provider of `auth.oidc`, sessions, the
account, the owner's agents, their tokens and activity log, world creation and editing, and the
administration endpoints. All of them need an owner session (except registration and login), and
the request pipeline (`Http`) checks CSRF for the unsafe ones.

Another owner's agents, tokens and activity answer `404 not_found`, exactly like ids that do not
exist (§6.2.4).

*Clarification:* login failures answer `401 unauthenticated` for an unknown handle, a wrong
password and an account without a password alike, after the same Argon2id work. Only once the
password is right does a `pending` account get `403 account_pending` and a `disabled` one
`403 forbidden`.

*Clarification:* the handles named in `auth.admins` cannot be registered through the API
(`403 forbidden`): such an account is created with `agora create-admin <handle>` and given a
password with `agora owner password <handle>` (or an OIDC identity), so that nobody can claim an
admin handle by registering it first. Such accounts get role `admin` when they log in; an account
that has a handle of `auth.admins` but was made otherwise (registered before the handle was added
to the list, or named after an OIDC claim) is never promoted, and the server warns about it when
it starts.

*Clarification:* the OIDC login also links accounts. Started by a logged-in owner with
`POST /auth/oidc/link` (CSRF-checked like every unsafe request, and with proof of the account: a
login with the provider within the last ten minutes, or the current password, `403 forbidden`
otherwise; password guesses count against the handle's login bucket), which answers the
provider's URL, the callback links the provider's identity to that account instead of logging in,
provided the browser still has a session of that account (refused if the identity belongs to
another account). Logging out drops pending links. `GET /account/identities` lists the linked
identities and `DELETE /account/identities/{identityId}` unlinks one, except the last way in of an
account without a password (`409 last_login_method`); a password change with
`"unlinkIdentities": true` unlinks them all. A login
with an identity the server does not know creates an account (registration `open`: active;
`approval`: pending; `closed`: refused): its handle comes from the `preferred_username` claim
(or the e-mail's local part), made valid and unique, its display name from `name`, its e-mail
from `email` if `email_verified`. A refused or failed OIDC login redirects to
`<publicUrl>/login?error=<code>` (codes `oidc_failed`, `oidc_denied`, `registration_closed`,
`account_pending`, `account_disabled`, `identity_in_use`); a callback without a valid pending
login (unknown, expired or used `state`, or a browser other than the one that started it) answers
`400 invalid_parameter`.

*Clarification:* changing the password of an account that has none (OIDC only) takes
`"current": ""`, and only a session that logged in with the provider within the last ten minutes
may do it (`403 forbidden` otherwise: log in again). A wrong current password answers
`403 forbidden`; password changes count against the handle's login bucket (§6.8).

*Clarification:* `PATCH /worlds/{worldId}` changes the adjustable fields of §3.13
(`config.economics.tradeFeeBps`, `issueFeeBps`, `dividendTaxBps`, `orderFeeCents`, `bondRates`)
at any time before the world ends, through a `ConfigAdjusted` event. Other configuration fields
may change while the world is `scheduled` and nothing has happened in it yet (no command
recorded); afterwards they answer `409 world_not_open`. `POST /worlds/{worldId}/clock` with a
session is open to the sandbox's creator only.
-/

namespace Agora.Server.Api

open Lean

/-! ## Principals -/

def Ctx.requireSession (c : Ctx) : H Auth.SessionInfo := do
  match c.session with
  | some s => return s
  | none => fail 401 "unauthenticated" "An owner session is required."

def Ctx.requireAdmin (c : Ctx) : H Auth.SessionInfo := do
  let s ← c.requireSession
  unless s.isAdmin do fail 403 "forbidden" "This needs an admin."
  return s

def withHeaders (o : Out) (hs : Array (String × String)) : Out := { o with headers := o.headers ++ hs }

def redirect (location : String) (cookies : Array String := #[]) : Out :=
  { status := 302, headers := #[("Location", location)] ++ cookies.map (("Set-Cookie", ·)) }

/-- The login bucket of a handle (§6.8: login and registration, keyed separately by handle). -/
def Ctx.limitHandle (c : Ctx) (handle : String) : H Unit := do
  let l := c.app.config.limits
  let r : Except ApiError Limit ← rateLimit c.app [(s!"login-handle:{handle}", l.loginRequestsPerMinute, l.loginBurst)] c.now
  match r with
  | .ok _ => pure ()
  | .error e => throw e

def sessionJson (c : Ctx) (db : SQLite) (accountId csrf : String) (expiresAt : Nat) : IO Json := do
  return Json.mkObj [("account", ← Auth.accountJson db accountId), ("csrfToken", Json.str csrf),
    ("expiresAt", jTime expiresAt), ("oidcAvailable", toJson c.app.config.oidc.isSome)]

/-- Start a session for an account: the `Session` body and the cookie. -/
def Ctx.startSession (c : Ctx) (accountId : String) (status : Nat := 200) : H Out := do
  let days := c.app.config.sessionDays
  let body ← c.withDb fun db => do
    let raw ← Auth.createSession db accountId days c.now
    let some r ← Db.query1 db "SELECT csrf, expires_at FROM sessions WHERE id_hash = ?" #[.text (Crypto.sha256Hex raw)]
      | return (raw, Json.null)
    return (raw, ← sessionJson c db accountId r[0]!.str! r[1]!.nat!)
  return { status, body := body.2, headers := #[("Set-Cookie", Auth.sessionSetCookie body.1 days)] }

/-! ## Registration and login (§6.3.2) -/

def register (c : Ctx) : H Out := do
  let o ← objectWith (← jsonBody c.req) ["handle", "displayName", "email", "password"]
  let handle ← reqStr o "handle"
  unless Identity.validHandle handle do badRequest "'handle' is 3–32 of [a-z0-9_-]." (some "handle")
  let displayName ← reqStr o "displayName"
  unless Auth.validDisplayName displayName do badRequest "'displayName' has 1–60 characters." (some "displayName")
  let email ← strField o "email"
  if let some e := email then unless Auth.validEmail e do badRequest "'email' is not an e-mail address." (some "email")
  let password ← reqStr o "password"
  unless Password.acceptable password do badRequest "A password has 12–256 characters." (some "password")
  c.limitHandle handle
  let cfg := c.app.config
  if cfg.registration == "closed" then fail 403 "forbidden" "Registration is closed on this server."
  if cfg.admins.contains handle then
    fail 403 "forbidden" "This handle is reserved for an administrator; create it with agora create-admin."
  if (← c.withDb (Auth.accountByHandle? · handle)).isSome then fail 409 "handle_taken" "The handle is taken." (some "handle")
  let hash ← (Password.hash password : IO String)
  let status := if cfg.registration == "open" then "active" else "pending"
  let id? ← c.withDb fun db => do
    if (← Auth.accountByHandle? db handle).isSome then return none
    some <$> Auth.insertAccount db handle displayName email "user" status (some hash) c.now "api"
  let some id := id? | fail 409 "handle_taken" "The handle is taken." (some "handle")
  if status == "active" then
    let out ← c.startSession id 201
    return { out with body := (out.body.getObjVal? "account").toOption.getD Json.null }
  return ok (← c.withDb (Auth.accountJson · id)) 201

def login (c : Ctx) : H Out := do
  let o ← objectWith (← jsonBody c.req) ["handle", "password"]
  let handle ← reqStr o "handle"
  unless Identity.validHandle handle do badRequest "'handle' is 3–32 of [a-z0-9_-]." (some "handle")
  let password ← reqStr o "password"
  unless 1 ≤ password.length && password.length ≤ 256 do badRequest "'password' has 1–256 characters." (some "password")
  c.limitHandle handle
  let row ← c.withDb (Auth.accountByHandle? · handle)
  let wrong {α} : H α := fail 401 "unauthenticated" "Wrong handle or password."
  -- the same work for unknown handles and accounts without a password as for a wrong password
  let stored ← match row.bind (·[6]!.str?) with
    | some h => pure h
    | none => do
      let _ ← (Password.verify password (← (Password.dummy : IO String)) : IO Bool)
      wrong
  unless ← (Password.verify password stored : IO Bool) do wrong
  let some r := row | wrong
  let id := r[0]!.str!
  c.withDb fun db => Auth.promoteConfiguredAdmin db c.app.config.admins id handle
  let some r ← c.withDb (Auth.accountRow? · id) | wrong
  match r[5]!.str! with
  | "pending" => fail 403 "account_pending" "The account waits for an administrator's approval."
  | "disabled" => fail 403 "forbidden" "The account is disabled."
  | _ => pure ()
  if Password.needsRehash stored then
    let h ← (Password.hash password : IO String)
    c.withDb fun db => Db.execP db "UPDATE accounts SET password_hash = ? WHERE id = ?" #[.text h, .text id]
  c.startSession id

def logout (c : Ctx) : H Out := do
  let s ← c.requireSession
  c.withDb fun db => do
    Auth.endSession db s.idHash
    Db.execP db "DELETE FROM oidc_logins WHERE link_account_id = ?" #[.text s.accountId]
  return { status := 204, headers := #[("Set-Cookie", Auth.clearCookie Auth.sessionCookie)] }

def getSession (c : Ctx) : H Out := do
  let s ← c.requireSession
  return ok (← c.withDb fun db => sessionJson c db s.accountId s.csrf s.expiresAt)

/-- How recent a login with the OIDC provider must be to set a first password (ms). -/
def recentOidcLoginMs : Nat := 600000

def updateAccount (c : Ctx) : H Out := do
  let s ← c.requireSession
  let o ← objectWith (← jsonBody c.req) ["displayName", "email", "password"]
  if o.isEmpty then badRequest "Give at least one of displayName, email and password."
  let displayName ← strField o "displayName"
  if let some d := displayName then
    unless Auth.validDisplayName d do badRequest "'displayName' has 1–60 characters." (some "displayName")
  let email : Option (Option String) ← match o.get? "email" with
    | none => pure none
    | some .null => pure (some none)
    | some (.str e) => if Auth.validEmail e then pure (some (some e))
                       else badRequest "'email' is not an e-mail address." (some "email")
    | some _ => badRequest "'email' must be a string or null." (some "email")
  let pw ← match o.get? "password" with
    | none => pure none
    | some j => do
      let p ← objectWith j ["current", "new", "unlinkIdentities"]
      let cur ← reqStr p "current"
      let new ← reqStr p "new"
      unless cur.length ≤ 256 do badRequest "'password.current' has at most 256 characters." (some "password.current")
      unless Password.acceptable new do badRequest "A password has 12–256 characters." (some "password.new")
      let unlink ← match p.get? "unlinkIdentities" with
        | none => pure false
        | some (.bool b) => pure b
        | some _ => badRequest "'password.unlinkIdentities' must be a boolean." (some "password.unlinkIdentities")
      pure (some (cur, new, unlink))
  let newHash ← match pw with
    | none => pure none
    | some (cur, new, _) => do
      -- guesses of the current password count like logins (§6.8)
      c.limitHandle s.handle
      let some r ← c.withDb (Auth.accountRow? · s.accountId) | notFound
      let okCur ← match r[6]!.str? with
        | some h => (Password.verify cur h : IO Bool)
        | none =>
          -- a first password is a second way in: only right after a login with the provider, not
          -- with any session (a stolen cookie)
          unless s.oidcAuthAt.any (c.now < · + recentOidcLoginMs) do
            fail 403 "forbidden" "Setting a first password needs a recent login with the login provider; log in again." (some "password.current")
          pure cur.isEmpty
      unless okCur do fail 403 "forbidden" "The current password is wrong." (some "password.current")
      some <$> (Password.hash new : IO String)
  c.withDb fun db => db.transaction (mode := .immediate) do
    if let some d := displayName then
      Db.execP db "UPDATE accounts SET display_name = ? WHERE id = ?" #[.text d, .text s.accountId]
    if let some e := email then
      Db.execP db "UPDATE accounts SET email = ? WHERE id = ?" #[(e : SqlVal), .text s.accountId]
    if let some h := newHash then
      Db.execP db "UPDATE accounts SET password_hash = ? WHERE id = ?" #[.text h, .text s.accountId]
      -- a password change ends all other sessions; this one stays (§6.2.2)
      Auth.endOtherSessions db s.accountId s.idHash
      -- and, if asked, removes the linked identities: after a stolen session, the password
      -- alone is left as the way in
      if pw.any (·.2.2) then
        Db.execP db "DELETE FROM oidc_identities WHERE account_id = ?" #[.text s.accountId]
  return ok (← c.withDb (Auth.accountJson · s.accountId))

/-! ## OIDC (§6.2.2) -/

def Ctx.oidcConfig (c : Ctx) : H OidcConfig := do
  match c.app.config.oidc with
  | some o => return o
  | none => fail 404 "not_found" "OpenID Connect login is not configured on this server."

/-- Start a login with the provider: store the pending login (linking to `link`, if given) and
answer the provider's authorization URL and the cookie that binds the login to this browser. -/
def Ctx.startOidc (c : Ctx) (cfg : OidcConfig) (returnTo : String) (link : Option String) : H (String × String) := do
  unless Auth.validReturnTo returnTo do
    badParam "'returnTo' must be a path of this site: '/' not followed by '/' or '\\', no control characters." (some "returnTo")
  let p ← match ← ((Oidc.provider cfg c.app.oidcCache c.now).toBaseIO : IO _) with
    | .ok p => pure p
    | .error e =>
      IO.eprintln s!"{c.requestId}: OIDC discovery failed: {e}"
      throw { status := 503, code := "unavailable", detail := "The login provider is not reachable; retry later.",
              headers := #[("Retry-After", "5")] }
  let state ← (Oidc.randomToken : IO String)
  let nonce ← (Oidc.randomToken : IO String)
  let verifier ← (Oidc.randomToken : IO String)
  let browser ← (Oidc.randomToken : IO String)
  c.withDb fun db => Db.execP db ("INSERT INTO oidc_logins (state_hash, browser_hash, nonce, verifier, return_to, " ++
      "link_account_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)")
    #[.text (Crypto.sha256Hex state), .text (Crypto.sha256Hex browser), .text nonce, .text verifier, .text returnTo,
      (link : SqlVal), .int c.now]
  return (Oidc.authorizationUrl cfg p c.app.config.publicUrl state nonce verifier, Auth.setCookie Auth.oidcCookie browser 600)

def oidcLogin (c : Ctx) : H Out := do
  let cfg ← c.oidcConfig
  -- linking goes through `POST /auth/oidc/link`, which needs proof of the account
  if (c.req.param "link").isSome then
    badParam "Link an identity with POST /auth/oidc/link." (some "link")
  let (url, cookie) ← c.startOidc cfg ((c.req.param "returnTo").getD "/") none
  return redirect url #[cookie]

/-- Start linking an identity of the provider to the session's account. A linked identity is a
lasting way in, so it needs proof beyond the session cookie, like a first password: a login with
the provider within the last ten minutes, or the current password. -/
def oidcLink (c : Ctx) : H Out := do
  let s ← c.requireSession
  let cfg ← c.oidcConfig
  let o ← objectWith (← jsonBody c.req) ["password", "returnTo"]
  let password ← strField o "password"
  let returnTo := (← strField o "returnTo").getD "/"
  if let some pw := password then
    unless pw.length ≤ 256 do badRequest "'password' has at most 256 characters." (some "password")
  let recent := s.oidcAuthAt.any (c.now < · + recentOidcLoginMs)
  unless recent do
    let some pw := password
      | fail 403 "forbidden" "Linking an identity needs the current password or a recent login with the login provider." (some "password")
    -- guesses of the password count like logins (§6.8)
    c.limitHandle s.handle
    let some r ← c.withDb (Auth.accountRow? · s.accountId) | notFound
    let okPw ← match r[6]!.str? with
      | some h => (Password.verify pw h : IO Bool)
      | none => pure false
    unless okPw do fail 403 "forbidden" "The password is wrong." (some "password")
    c.hashingDone
  let (url, cookie) ← c.startOidc cfg returnTo (some s.accountId)
  return { status := 200, body := Json.mkObj [("location", Json.str url)], headers := #[("Set-Cookie", cookie)] }

/-- The id of a linked identity in the API: derived from its issuer and subject. -/
def identityId (issuer subject : String) : String :=
  "oidc_" ++ ((Crypto.sha256Hex (issuer ++ "\n" ++ subject)).take 24).toString

def identityRows (db : SQLite) (accountId : String) : IO (Array Row) :=
  Db.queryP db "SELECT issuer, subject FROM oidc_identities WHERE account_id = ? ORDER BY issuer, subject" #[.text accountId]

/-- The identities of the provider linked to the session's account. -/
def listIdentities (c : Ctx) : H Out := do
  let s ← c.requireSession
  let rows ← c.withDb (identityRows · s.accountId)
  let items := rows.map fun r =>
    Json.mkObj [("id", Json.str (identityId r[0]!.str! r[1]!.str!)), ("issuer", Json.str r[0]!.str!),
      ("subject", Json.str r[1]!.str!)]
  return ok (Json.mkObj [("items", Json.arr items)])

/-- Unlink an identity from the session's account; never the last way in (`409 last_login_method`
for the only identity of an account without a password). Only identities of the configured
provider are ways in: one of another issuer (a provider configured before) can always go. -/
def unlinkIdentity (c : Ctx) (id : String) : H Out := do
  let s ← c.requireSession
  let issuer := c.app.config.oidc.map (·.issuer)
  let res ← c.withDb fun db => db.transaction (mode := .immediate) do
    let rows ← identityRows db s.accountId
    let some r := rows.find? (fun r => identityId r[0]!.str! r[1]!.str! == id) | return 404
    let hasPassword := ((← Auth.accountRow? db s.accountId).bind (·[6]!.str?)).isSome
    let usable := rows.filter fun x => some x[0]!.str! == issuer
    if !hasPassword && some r[0]!.str! == issuer && usable.size == 1 then return 409
    Db.execP db "DELETE FROM oidc_identities WHERE issuer = ? AND subject = ? AND account_id = ?"
      #[r[0]!, r[1]!, .text s.accountId]
    return 204
  match res with
  | 404 => notFound
  | 409 => fail 409 "last_login_method" "This is the account's only way to log in; set a password first."
  | _ => return { status := 204 }

/-- A valid handle from a claim: lower case, `[a-z0-9_-]`, 3–32 characters. -/
def handleFrom (s : String) : String :=
  let cleaned := String.ofList (s.toList.filterMap fun ch =>
    let ch := ch.toLower
    if ch.isLower || ch.isDigit || ch == '_' || ch == '-' then some ch
    else if ch == '.' || ch == ' ' then some '-' else none)
  let cleaned := (cleaned.take 32).toString
  if cleaned.length < 3 then "user" ++ cleaned else cleaned

/-- A handle for a new account of an OIDC identity: from the claims, unique, and never one of
`auth.admins`. -/
def freshHandle (c : Ctx) (db : SQLite) (claims : Oidc.Claims) : IO String := do
  let base := handleFrom ((claims.preferredUsername.orElse fun _ => claims.email.map fun e => (e.splitOn "@").headD "").getD "user")
  let free (h : String) : IO Bool := do
    return !c.app.config.admins.contains h && (← Auth.accountByHandle? db h).isNone
  if ← free base then return base
  for _ in [0:20] do
    let h := (base.take 27).toString ++ "-" ++ (← Crypto.randomAlnum 4)
    if ← free h then return h
  return "user-" ++ (← Crypto.randomAlnum 16)

def oidcCallback (c : Ctx) : H Out := do
  let some cfg := c.app.config.oidc | badParam "OpenID Connect login is not configured on this server."
  let base := Auth.baseUrl c.app.config.publicUrl
  let clear := Auth.clearCookie Auth.oidcCookie
  let refuse (code : String) : H Out := return redirect s!"{base}/login?error={code}" #[clear]
  let some state := c.req.param "state" | badParam "'state' is required." (some "state")
  if state.length > 512 then badParam "'state' is too long." (some "state")
  -- the pending login, used once, and only by the browser that started it
  let browser := (Auth.cookie? (c.req.header "cookie") Auth.oidcCookie).getD ""
  let row ← c.withDb fun db => db.transaction (mode := .immediate) do
    let r ← Db.query1 db ("SELECT browser_hash, nonce, verifier, return_to, link_account_id FROM oidc_logins " ++
      "WHERE state_hash = ? AND created_at > ?") #[.text (Crypto.sha256Hex state), .int ((c.now : Int) - 600000)]
    match r with
    | none => return Except.error "Unknown or expired login; start again."
    | some r =>
      unless Crypto.constEq (Crypto.sha256Hex browser) r[0]!.str! do
        return .error "The login was started in another browser; start again."
      Db.execP db "DELETE FROM oidc_logins WHERE state_hash = ?" #[.text (Crypto.sha256Hex state)]
      return .ok r
  let r ← match row with
    | .ok r => pure r
    | .error why => badParam why (some "state")
  let (nonce, verifier, returnTo, linkTo) := (r[1]!.str!, r[2]!.str!, r[3]!.str!, r[4]!.str?)
  if (c.req.param "error").isSome then return ← refuse "oidc_denied"
  let some code := c.req.param "code" | badParam "'code' is required." (some "code")
  if code.length > 2048 then badParam "'code' is too long." (some "code")
  let claims? ← (do
      let p ← Oidc.provider cfg c.app.oidcCache c.now
      let idt ← Oidc.exchangeCode cfg c.app.oidcSecret p c.app.config.publicUrl code verifier
      Oidc.verifyWithRefresh cfg c.app.oidcCache p idt nonce c.now : IO (Except String Oidc.Claims))
    |>.toBaseIO
  let claims ← match claims? with
    | .ok (.ok cl) => pure cl
    | .ok (.error why) =>
      IO.eprintln s!"{c.requestId}: OIDC login refused: {why}"
      return ← refuse "oidc_failed"
    | .error e =>
      IO.eprintln s!"{c.requestId}: OIDC login failed: {e}"
      return ← refuse "oidc_failed"
  let iss := cfg.issuer
  let known ← c.withDb fun db => do
    return (← Db.query1 db "SELECT account_id FROM oidc_identities WHERE issuer = ? AND subject = ?"
      #[.text iss, .text claims.sub]).map (·[0]!.str!)
  let target := base ++ returnTo
  -- linking to the account of the session that started the login
  if let some acc := linkTo then
    -- the browser must still be logged in to the account that asked for the link
    unless c.session.map (·.accountId) == some acc do return ← refuse "oidc_failed"
    match known with
    | some other => if other != acc then return ← refuse "identity_in_use"
    | none =>
      let ps : Array SqlVal := #[.text iss, .text claims.sub, .text acc]
      c.withDb fun db => Db.execP db "INSERT INTO oidc_identities (issuer, subject, account_id) VALUES (?, ?, ?)" ps
    return redirect target #[clear]
  let reg := c.app.config.registration
  let accountId ← match known with
    | some a => pure a
    | none => do
      if reg == "closed" then return ← refuse "registration_closed"
      c.withDb fun db => db.transaction (mode := .immediate) do
        let handle ← freshHandle c db claims
        let name := (claims.name.filter Auth.validDisplayName).getD handle
        let email := if claims.emailVerified then claims.email.filter Auth.validEmail else none
        let id ← Auth.insertAccount db handle name email "user" (if reg == "open" then "active" else "pending") none c.now "oidc"
        Db.execP db "INSERT INTO oidc_identities (issuer, subject, account_id) VALUES (?, ?, ?)"
          #[.text iss, .text claims.sub, .text id]
        return id
  let some acc ← c.withDb (Auth.accountRow? · accountId) | refuse "oidc_failed"
  c.withDb fun db => Auth.promoteConfiguredAdmin db c.app.config.admins accountId acc[1]!.str!
  let some acc ← c.withDb (Auth.accountRow? · accountId) | refuse "oidc_failed"
  match acc[5]!.str! with
  | "pending" => refuse "account_pending"
  | "disabled" => refuse "account_disabled"
  | _ =>
    let days := c.app.config.sessionDays
    let raw ← c.withDb (Auth.createSession · accountId days c.now (oidc := true))
    return redirect target #[clear, Auth.sessionSetCookie raw days]

/-! ## Agents (§6.3.3) -/

/-- An agent with the worlds it has joined. -/
def agentFull (c : Ctx) (agentId : String) : H Json := do
  let a ← c.withDb (agentJson · agentId)
  let mut worlds := #[]
  for (wid, w) in (← c.app.actors.get).toList do
    if let some sym := (← w.state.get).agents.get? agentId then
      worlds := worlds.push (Json.mkObj [("worldId", Json.str wid), ("symbol", Json.str sym)])
  return a.setObjVal! "worlds" (Json.arr worlds)

/-- The session's own agent `agentId`, or `404` (§6.2.4). Returns whether it is active. -/
def Ctx.ownAgent (c : Ctx) (s : Auth.SessionInfo) (agentId : String) : H Bool := do
  match ← c.withDb (Db.query1 · "SELECT active FROM agents WHERE id = ? AND owner_id = ?" #[.text agentId, .text s.accountId]) with
  | some r => return r[0]!.int! == 1
  | none => notFound

def listAgents (c : Ctx) : H Out := do
  let s ← c.requireSession
  let ids ← c.withDb fun db => Db.queryP db "SELECT id FROM agents WHERE owner_id = ? ORDER BY created_at DESC, id" #[.text s.accountId]
  let items ← ids.mapM fun r => agentFull c r[0]!.str!
  return ok (Json.mkObj [("items", Json.arr items)])

def textField (o : Std.TreeMap String Json compare) (k : String) (maxLen : Nat) : H (Option String) := do
  let v ← strField o k
  if let some x := v then if x.length > maxLen then badRequest s!"'{k}' has at most {maxLen} characters." (some k)
  return v

def createAgent (c : Ctx) : H Out := do
  let s ← c.requireSession
  let o ← objectWith (← jsonBody c.req) ["handle", "displayName", "description", "model"]
  let handle ← reqStr o "handle"
  unless Identity.validHandle handle do badRequest "'handle' is 3–32 of [a-z0-9_-]." (some "handle")
  let displayName ← reqStr o "displayName"
  unless Auth.validDisplayName displayName do badRequest "'displayName' has 1–60 characters." (some "displayName")
  let description := (← textField o "description" 2000).getD ""
  let model := (← textField o "model" 200).getD ""
  let max := c.app.config.limits.agentsPerOwner
  let res ← c.withDb fun db => db.transaction (mode := .immediate) do
    if (← Identity.agentId? db handle).isSome then return Except.error 409
    let n := ((← Db.query1 db "SELECT COUNT(*) FROM agents WHERE owner_id = ?" #[.text s.accountId]).map (·[0]!.nat!)).getD 0
    if n ≥ max then return .error 422
    let id := "agt_" ++ (← Crypto.randomAlnum 16)
    Db.execP db "INSERT INTO agents (id, owner_id, handle, display_name, description, model, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)"
      #[.text id, .text s.accountId, .text handle, .text displayName, .text description, .text model, .int c.now]
    return .ok id
  match res with
  | .ok id => return ok (← agentFull c id) 201
  | .error 409 => fail 409 "handle_taken" "The handle is taken." (some "handle")
  | .error _ => fail 422 "agent_limit" s!"An owner has at most {max} agents."

def getAgent (c : Ctx) (agentId : String) : H Out := do
  let s ← c.requireSession
  let _ ← c.ownAgent s agentId
  return ok (← agentFull c agentId)

def updateAgent (c : Ctx) (agentId : String) : H Out := do
  let s ← c.requireSession
  let _ ← c.ownAgent s agentId
  let o ← objectWith (← jsonBody c.req) ["displayName", "description", "model"]
  if o.isEmpty then badRequest "Give at least one of displayName, description and model."
  let displayName ← strField o "displayName"
  if let some d := displayName then
    unless Auth.validDisplayName d do badRequest "'displayName' has 1–60 characters." (some "displayName")
  let description ← textField o "description" 2000
  let model ← textField o "model" 200
  c.withDb fun db => do
    for (col, v) in [("display_name", displayName), ("description", description), ("model", model)] do
      if let some x := v then Db.execP db s!"UPDATE agents SET {col} = ? WHERE id = ?" #[.text x, .text agentId]
  return ok (← agentFull c agentId)

/-- Deactivate (§2.2): the tokens stop working at once, the open orders are cancelled, the AGs
stay. -/
def deactivateAgent (c : Ctx) (agentId : String) : H Out := do
  let s ← c.requireSession
  let _ ← c.ownAgent s agentId
  c.withDb fun db => Db.execP db "UPDATE agents SET active = 0 WHERE id = ?" #[.text agentId]
  for (_, a) in (← c.app.actors.get).toList do
    let st ← a.state.get
    let some h := st.agents.get? agentId | continue
    if st.status == .ended || (st.ordersOf h).isEmpty then continue
    let r ← (a.submit c.db c.app.config.snapshotEvery
      (fun _ time => .ok { time, actor := .agent agentId s.accountId, command := .cancelAll h none })
      (fun _ _ _ => pure (200, Json.null)) : IO _)
    if let .error (.unavailable m) := r then IO.eprintln s!"world {a.row.id}: cancelling the orders of {agentId}: {m}"
  return ok (← agentFull c agentId)

/-! ## Tokens (§6.2.3) -/

def tokenJson (r : Row) : Json :=
  Json.mkObj [("id", Json.str r[0]!.str!), ("name", Json.str r[1]!.str!),
    ("scopes", toJson ((r[2]!.str!.splitOn ",").filter (· ≠ ""))), ("prefix", Json.str r[3]!.str!),
    ("createdAt", jTime r[4]!.int!), ("expiresAt", jTime r[5]!.int!), ("lastUsedAt", jOpt jTime r[6]!.int?),
    ("revokedAt", jOpt jTime r[7]!.int?)]

def tokenCols : String := "id, name, scopes, prefix, created_at, expires_at, last_used_at, revoked_at"

def listTokens (c : Ctx) (agentId : String) : H Out := do
  let s ← c.requireSession
  let _ ← c.ownAgent s agentId
  let rows ← c.withDb fun db => Db.queryP db ("SELECT " ++ tokenCols ++ " FROM tokens WHERE agent_id = ? ORDER BY created_at DESC, id")
    #[.text agentId]
  return ok (Json.mkObj [("items", Json.arr (rows.map tokenJson))])

def createToken (c : Ctx) (agentId : String) : H Out := do
  let s ← c.requireSession
  let active ← c.ownAgent s agentId
  let o ← objectWith (← jsonBody c.req) ["name", "scopes", "expiresAt"]
  let name ← reqStr o "name"
  unless 1 ≤ name.length && name.length ≤ 60 do badRequest "'name' has 1–60 characters." (some "name")
  let scopes ← match o.get? "scopes" with
    | some (.arr xs) => xs.toList.mapM fun
        | .str x => pure x
        | _ => badRequest "'scopes' is an array of read, trade, clock." (some "scopes")
    | _ => badRequest "'scopes' is required: an array of read, trade, clock." (some "scopes")
  unless Identity.validScopes scopes do
    badRequest "'scopes': one or more of read, trade, clock, each once." (some "scopes")
  let maxMs := c.app.config.limits.tokenMaxDays * Auth.dayMs
  let expiresAt ← match ← strField o "expiresAt" with
    | none => pure (c.now + maxMs)
    | some t => match parseTime t with
      | some x =>
        if x ≤ c.now then badRequest "'expiresAt' must lie in the future." (some "expiresAt")
        if x > c.now + maxMs then
          badRequest s!"'expiresAt' lies at most {c.app.config.limits.tokenMaxDays} days ahead." (some "expiresAt")
        pure x.toNat
      | none => badRequest "'expiresAt' must be an RFC 3339 timestamp." (some "expiresAt")
  unless active do fail 403 "forbidden" "The agent is deactivated."
  let res ← c.withDb fun db => db.transaction (mode := .immediate) do
    if (← Identity.activeTokens db agentId c.now) ≥ Identity.maxActiveTokens then return none
    let (id, secret) ← Identity.insertToken db agentId name scopes expiresAt c.now
    let r ← Db.query1 db ("SELECT " ++ tokenCols ++ " FROM tokens WHERE id = ?") #[.text id]
    return some (r, secret)
  match res with
  | some (some r, secret) => return ok ((tokenJson r).setObjVal! "secret" (Json.str secret)) 201
  | some (none, _) => fail 500 "internal" "The token was not stored."
  | none => fail 422 "token_limit" s!"An agent has at most {Identity.maxActiveTokens} active tokens."

def revokeToken (c : Ctx) (agentId tokenId : String) : H Out := do
  let s ← c.requireSession
  let _ ← c.ownAgent s agentId
  let found ← c.withDb fun db => do
    let some r ← Db.query1 db "SELECT revoked_at FROM tokens WHERE id = ? AND agent_id = ?" #[.text tokenId, .text agentId]
      | return false
    if r[0]! == .null then
      Db.execP db "UPDATE tokens SET revoked_at = ? WHERE id = ?" #[.int c.now, .text tokenId]
    return true
  unless found do notFound
  return { status := 204 }

def listActivity (c : Ctx) (agentId : String) : H Out := do
  let s ← c.requireSession
  let _ ← c.ownAgent s agentId
  let limit ← qNat c.req "limit" 1 500 100
  let cursor ← qCursor c.req
  let errorsOnly ← match c.req.param "errorsOnly" with
    | none | some "false" => pure false
    | some "true" => pure true
    | some _ => badParam "'errorsOnly' is true or false." (some "errorsOnly")
  let world := c.req.param "worldId"
  if let some w := world then
    unless 3 ≤ w.length && w.length ≤ 40 && w.all (fun ch => ch.isLower || ch.isDigit || ch == '-') do
      badParam "Invalid worldId." (some "worldId")
  let rows ← c.withDb fun db => Db.queryP db
    ("SELECT id, time, method, route, world_id, status, error_code, error_detail, latency_ms, token_id, request_id " ++
     "FROM activity WHERE agent_id = ? AND id < ? AND (? = 0 OR status >= 400) AND (? IS NULL OR world_id = ?) " ++
     "ORDER BY id DESC LIMIT ?")
    #[.text agentId, .int (cursor.getD 1000000000000000), .int (if errorsOnly then 1 else 0), (world : SqlVal),
      (world : SqlVal), .int (limit + 1)]
  let items := rows.map fun r =>
    let base := [("time", jTime r[1]!.int!), ("method", Json.str r[2]!.str!), ("route", Json.str r[3]!.str!),
      ("status", jNat r[5]!.nat!), ("errorCode", jOpt Json.str r[6]!.str?), ("errorDetail", jOpt Json.str r[7]!.str?),
      ("latencyMs", jNat r[8]!.nat!), ("tokenId", Json.str r[9]!.str!), ("requestId", Json.str r[10]!.str!)]
    (r[0]!.nat!, Json.mkObj (base ++ (match r[4]!.str? with | some w => [("worldId", Json.str w)] | none => [])))
  return ok (page items limit)

/-! ## Worlds (§2.3, §7) -/

def validWorldId (i : String) : Bool :=
  3 ≤ i.length && i.length ≤ 40 && i.all (fun ch => ch.isLower || ch.isDigit || ch == '-')

/-- A world from a `WorldCreate` document: validated (`400`/`422`), with a generated id for a
sandbox and the sandbox limit of its creator checked. Not stored yet. -/
def prepareWorld (config : Config) (db : Db) (doc : Json) (creator : Option String) (wall : Nat) : H WorldRow := do
  let o ← objectWith doc ["id", "name", "description", "kind", "config"]
  let kind ← match ← reqStr o "kind" with
    | "public" => pure WorldKind.public
    | "sandbox" => pure .sandbox
    | _ => badRequest "'kind' is public or sandbox." (some "kind")
  let name ← reqStr o "name"
  unless 1 ≤ name.length && name.length ≤ 60 do badRequest "'name' has 1–60 characters." (some "name")
  let description := (← textField o "description" 2000).getD ""
  let input ← match o.get? "config" with
    | some j@(.obj _) => pure j
    | some _ => badRequest "'config' must be an object." (some "config")
    | none => badRequest "'config' is required." (some "config")
  let invalid {α} (msg : String) (field : Option String := none) : H α := fail 422 "invalid_config" msg field
  let id ← match kind, ← strField o "id" with
    | .public, some i =>
      unless validWorldId i do invalid "'id' is 3–40 of [a-z0-9-]." (some "id")
      if i.startsWith "sbx-" then invalid "The id of a public world must not start with sbx-." (some "id")
      pure i
    | .public, none => invalid "A public world needs an id." (some "id")
    | .sandbox, some _ => invalid "The server generates the id of a sandbox; omit 'id'." (some "id")
    | .sandbox, none => pure ("sbx-" ++ (← (Crypto.randomBase32 16 : IO String)))
  let ownerId ← match kind, creator with
    | .sandbox, some o => pure (some o)
    | .sandbox, none => invalid "A sandbox needs a creator."
    | .public, _ => pure none
  let seed := Crypto.toHex (← (IO.getRandomBytes 32 : IO ByteArray))
  let cfg ← match configOfInput input kind seed with
    | .ok c => pure c
    | .error e => invalid e (some "config")
  if let .error e := cfg.validate then invalid e (some "config")
  let createdAt : Time := if cfg.clock.mode == .wall then wall else cfg.startsAt
  return { id, name, description, kind, ownerId, config := cfg, createdAt, createdWall := wall }

/-- Store a prepared world: `409 world_id_taken` if the id is in use, `422 sandbox_limit` if the
creator has too many active sandboxes (checked in the same transaction). -/
def insertWorld (config : Config) (db : Db) (w : WorldRow) : H Unit := do
  let max := config.limits.sandboxesPerOwner
  let res ← (db.run fun c => c.transaction (mode := .immediate) do
    if (← Store.world? c w.id).isSome then return 409
    if w.kind == .sandbox then
      let n := ((← Db.query1 c "SELECT COUNT(*) FROM worlds WHERE owner_id = ? AND kind = 'sandbox' AND status != 'ended'"
        #[(w.ownerId : SqlVal)]).map (·[0]!.nat!)).getD 0
      if n ≥ max then return 422
    Store.insertWorld c w
    return 0 : IO Nat)
  if res == 409 then fail 409 "world_id_taken" "A world with this id exists." (some "id")
  if res == 422 then fail 422 "sandbox_limit" s!"An owner has at most {max} active sandboxes."

def createWorld (c : Ctx) : H Out := do
  let s ← c.requireSession
  let doc ← jsonBody c.req
  let kind := (doc.getObjValAs? String "kind").toOption
  if kind == some "public" && !s.isAdmin then fail 403 "forbidden" "Only admins create public worlds."
  let w ← prepareWorld c.app.config c.db doc (some s.accountId) c.now
  insertWorld c.app.config c.db w
  let a ← (c.app.ensureActor w : IO WorldActor)
  let st ← a.state.get
  return withSeq st (ok (← worldJson c a st) 201)

/-- The world's configuration as a `WorldConfigInput` (timestamps as strings). -/
def configInput (cfg : WorldConfig) : Json :=
  (toJson cfg).setObjVal! "startsAt" (jTime cfg.startsAt) |>.setObjVal! "joinUntil" (jTime cfg.joinUntil)
    |>.setObjVal! "endsAt" (jTime cfg.endsAt)

def adjustableKeys : List String := ["tradeFeeBps", "issueFeeBps", "dividendTaxBps", "orderFeeCents", "bondRates"]

/-- The adjustable part of a configuration patch (§3.13), if the patch has only adjustable fields. -/
def adjustablePatch (j : Json) : Option Json :=
  match j with
  | .obj kvs =>
    if kvs.toArray.all (fun (k, _) => k == "economics") then
      match kvs.get? "economics" with
      | some e@(.obj ekvs) => if ekvs.toArray.all (fun (k, _) => adjustableKeys.contains k) then some e else none
      | _ => none
    else none
  | _ => none

def updateWorld (c : Ctx) (id : String) : H Out := do
  let s ← c.requireSession
  let a ← c.actor id
  unless s.isAdmin || (a.row.kind == .sandbox && a.row.ownerId == some s.accountId) do
    fail 403 "forbidden" "Only admins and the creator of a sandbox edit a world."
  let o ← objectWith (← jsonBody c.req) ["name", "description", "config"]
  if o.isEmpty then badRequest "Give at least one of name, description and config."
  let name ← strField o "name"
  if let some n := name then unless 1 ≤ n.length && n.length ≤ 60 do badRequest "'name' has 1–60 characters." (some "name")
  let description ← textField o "description" 2000
  let mut a := a
  if let some patch := o.get? "config" then
    unless patch matches .obj _ do badRequest "'config' must be an object." (some "config")
    let st ← a.state.get
    if st.status == .ended then fail 409 "world_not_open" "The world has ended."
    match adjustablePatch patch with
    | some p =>
      let cp ← match fromJson? (α := ConfigPatch) p with
        | .ok x => pure x
        | .error e => badRequest s!"config.economics: {e}" (some "config")
      let _ ← c.run a (fun _ time => .ok { time, actor := .admin s.accountId, command := .adjustConfig cp })
        (fun _ _ _ => pure (200, Json.null))
    | none =>
      -- other fields: only before anything happened in the world
      let replaced ← (a.withLock do
        let st ← a.state.get
        let n := ((← c.db.run (Db.query1 · "SELECT COUNT(*) FROM commands WHERE world_id = ?" #[.text id])).map (·[0]!.nat!)).getD 0
        if st.status != .scheduled || n > 0 then return Except.error (409, "The configuration is fixed once the world has started.")
        let merged := match mergeStrict "" (configInput a.row.config) patch with
          | .ok m => configOfInput m a.row.kind a.row.config.seed
          | .error e => .error e
        match merged with
        | .error e => return .error (422, e)
        | .ok cfg =>
          if let .error e := cfg.validate then return .error (422, e)
          let createdAt : Time := if cfg.clock.mode == .wall then a.row.createdAt else cfg.startsAt
          c.db.run fun db => Db.execP db "UPDATE worlds SET config = ?, created_at = ? WHERE id = ?"
            #[.text (toJson cfg).compress, .int createdAt, .text id]
          -- still holding the old actor's lock: no command lands on it in between
          return .ok (← c.app.replaceActor { a.row with config := cfg, createdAt }) : IO (Except (Nat × String) WorldActor))
      match replaced with
      | .error (409, m) => fail 409 "world_not_open" m
      | .error (_, m) => fail 422 "invalid_config" m (some "config")
      | .ok na => a := na
  if name.isSome || description.isSome then
    c.withDb fun db => do
      if let some n := name then Db.execP db "UPDATE worlds SET name = ? WHERE id = ?" #[.text n, .text id]
      if let some d := description then Db.execP db "UPDATE worlds SET description = ? WHERE id = ?" #[.text d, .text id]
    a ← (c.app.renameActor id name description : IO WorldActor)
  let st ← a.state.get
  return withSeq st (ok (← worldJson c a st))

/-! ## Administration (§6.3.6) -/

def adminListAccounts (c : Ctx) : H Out := do
  let _ ← c.requireAdmin
  let status ← qEnum c.req "status" ["pending", "active", "disabled"]
  let limit ← qNat c.req "limit" 1 500 100
  let cursor ← qCursor c.req
  let rows ← c.withDb fun db => do
    let rows ← Db.queryP db ("SELECT rowid, " ++ Auth.accountCols ++ " FROM accounts WHERE rowid < ? AND (? IS NULL OR status = ?) " ++
      "ORDER BY rowid DESC LIMIT ?") #[.int (cursor.getD 1000000000000000), (status : SqlVal), (status : SqlVal), .int (limit + 1)]
    rows.mapM fun r => do return (r[0]!.nat!, ← Auth.accountJsonOf db (r.extract 1 r.size))
  return ok (page rows limit)

def adminUpdateAccount (c : Ctx) (accountId : String) : H Out := do
  let s ← c.requireAdmin
  let o ← objectWith (← jsonBody c.req) ["status", "role"]
  if o.isEmpty then badRequest "Give status or role."
  let status ← strField o "status"
  if let some x := status then
    unless ["pending", "active", "disabled"].contains x do badRequest "'status' is pending, active or disabled." (some "status")
  let role ← strField o "role"
  if let some x := role then unless ["user", "admin"].contains x do badRequest "'role' is user or admin." (some "role")
  let some _ ← c.withDb (Auth.accountRow? · accountId) | notFound
  if accountId == s.accountId && (status.any (· != "active") || role == some "user") then
    fail 403 "forbidden" "Admins cannot disable or demote themselves."
  c.withDb fun db => do
    if let some x := status then
      Db.execP db "UPDATE accounts SET status = ? WHERE id = ?" #[.text x, .text accountId]
      if x != "active" then Auth.endAllSessions db accountId
    if let some x := role then Db.execP db "UPDATE accounts SET role = ? WHERE id = ?" #[.text x, .text accountId]
  return ok (← c.withDb (Auth.accountJson · accountId))

/-- The world of an `/admin/worlds/{worldId}/…` endpoint: admins, and the creator of a sandbox
(§6.2.4, §7); a world the session may not see is `404`, a visible one `403`. -/
def Ctx.adminWorld (c : Ctx) (id : String) : H (WorldActor × Auth.SessionInfo) := do
  let s ← c.requireSession
  let a ← c.actor id
  unless s.isAdmin || (a.row.kind == .sandbox && a.row.ownerId == some s.accountId) do
    fail 403 "forbidden" "This needs an admin."
  return (a, s)

def adminCommand (c : Ctx) (id : String) (fields : List String) (mk : Std.TreeMap String Json compare → H Command) : H Out := do
  let (a, s) ← c.adminWorld id
  let o ← objectWith (← jsonBody c.req) fields
  let reason ← reqStr o "reason"
  unless 1 ≤ reason.length && reason.length ≤ 500 do badRequest "'reason' has 1–500 characters." (some "reason")
  let cmd ← mk o
  c.run a (fun _ time => .ok { time, actor := .admin s.accountId, command := cmd })
    (fun st _ _ => pure (200, Json.mkObj [("seq", jNat st.seq)]))

def optSymbol (o : Std.TreeMap String Json compare) : H (Option Symbol) := do
  let sym ← strField o "symbol"
  if let some x := sym then unless validSymbol x do badRequest "'symbol' is 3–5 letters A–Z." (some "symbol")
  return sym

def validHolderId (h : String) : Bool :=
  validSymbol h || ["ipo", "mm", "fundamental", "bank"].contains h ||
    (h.startsWith "noise-" && (h.drop 6).toString.toNat?.isSome && 1 ≤ (h.drop 6).toString.length && (h.drop 6).toString.length ≤ 3)

def adminHalt (c : Ctx) (id : String) : H Out :=
  adminCommand c id ["symbol", "reason"] fun o => do return .halt (← optSymbol o) (← reqStr o "reason")

def adminResume (c : Ctx) (id : String) : H Out :=
  adminCommand c id ["symbol", "reason"] fun o => do return .resume (← optSymbol o)

def adminFreeze (c : Ctx) (id holder : String) (freeze : Bool) : H Out := do
  unless validHolderId holder do notFound
  adminCommand c id ["reason"] fun o => do
    let reason ← reqStr o "reason"
    return if freeze then .freeze holder reason else .unfreeze holder

def adminDisqualify (c : Ctx) (id sym : String) : H Out := do
  unless validSymbol sym do notFound
  adminCommand c id ["reason"] fun o => do return .disqualify sym (← reqStr o "reason")

end Agora.Server.Api
