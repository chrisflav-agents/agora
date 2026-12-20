import Agora.Server.Identity
import Agora.Server.Password
import Agora.Server.Views

/-!
# Owner accounts and browser sessions (docs/design.md §2.1, §6.2.2, §6.11)

Sessions are rows in `sessions`: the SHA-256 of the session id (256 random bits, the value of the
cookie `__Host-agora_session`), the account, a CSRF token and the expiry, which slides: a session
used within `auth.sessionDays` stays valid. The expiry moves at most once an hour, and then the
cookie is sent again with the new lifetime.

*Clarification:* a request with a session cookie that is unknown or expired is treated as
anonymous on endpoints that do not need a session (unlike an invalid bearer token, which answers
`401`, §6.2.3): browsers keep sending stale cookies, and public data should not break because of
one. Endpoints that need a session answer `401 unauthenticated`.

*Clarification:* the sessions of a `pending` or `disabled` account are not valid; disabling an
account (`PATCH /admin/accounts/{accountId}`) ends its sessions at once.
-/

namespace Agora.Server.Auth

open Lean

def sessionCookie : String := "__Host-agora_session"
/-- Binds a pending OIDC login to the browser that started it (§6.2.2: `state`). -/
def oidcCookie : String := "__Host-agora_oidc"

def dayMs : Nat := 86400000

/-- A valid session. -/
structure SessionInfo where
  idHash : String
  accountId : String
  handle : String
  role : String
  csrf : String
  expiresAt : Nat
  /-- When this session logged in with the OIDC provider (not by password). -/
  oidcAuthAt : Option Nat := none
  /-- The cookie to send again, when the expiry slid. -/
  renewedCookie : Option String := none
  deriving Inhabited

def SessionInfo.isAdmin (s : SessionInfo) : Bool := s.role == "admin"

/-- The value of cookie `name` in a `Cookie` header. -/
def cookie? (header : Option String) (name : String) : Option String := do
  let h ← header
  let parts := (h.splitOn ";").map (·.trimAscii.toString)
  let p ← parts.find? (·.startsWith (name ++ "="))
  let v := (p.drop (name.length + 1)).toString
  if v.isEmpty then none else some v

def setCookie (name value : String) (maxAgeSeconds : Nat) : String :=
  s!"{name}={value}; Max-Age={maxAgeSeconds}; Path=/; HttpOnly; Secure; SameSite=Lax"

def clearCookie (name : String) : String :=
  s!"{name}=; Max-Age=0; Path=/; HttpOnly; Secure; SameSite=Lax"

def sessionSetCookie (raw : String) (days : Nat) : String := setCookie sessionCookie raw (days * 86400)

/-- Start a session; returns the cookie value (the raw session id), never stored. -/
def createSession (c : SQLite) (accountId : String) (days now : Nat) (oidc : Bool := false) : IO String := do
  let raw ← Crypto.randomBase32 52
  let csrf ← Crypto.randomBase32 32
  Db.execP c "INSERT INTO sessions (id_hash, account_id, csrf, created_at, expires_at, oidc_auth_at) VALUES (?, ?, ?, ?, ?, ?)"
    #[.text (Crypto.sha256Hex raw), .text accountId, .text csrf, .int now, .int (now + days * dayMs),
      if oidc then .int now else .null]
  return raw

/-- How often the sliding expiry is moved (ms). -/
def slideEveryMs : Nat := 3600000

/-- The session of a cookie value, if it is valid and its account active; slides the expiry. -/
def lookup (c : SQLite) (raw : String) (days now : Nat) : IO (Option SessionInfo) := do
  unless raw.length == 52 && raw.all (fun ch => ch.isLower || ('2' ≤ ch && ch ≤ '7')) do return none
  let h := Crypto.sha256Hex raw
  let some r ← Db.query1 c ("SELECT s.account_id, a.handle, a.role, s.csrf, s.expires_at, s.oidc_auth_at FROM sessions s " ++
      "JOIN accounts a ON a.id = s.account_id WHERE s.id_hash = ? AND s.expires_at > ? AND a.status = 'active'")
      #[.text h, .int now] | return none
  let full := now + days * dayMs
  let exp := r[4]!.nat!
  let (exp, renewed) ← if full ≥ exp + slideEveryMs then do
      Db.execP c "UPDATE sessions SET expires_at = ? WHERE id_hash = ?" #[.int full, .text h]
      pure (full, some (sessionSetCookie raw days))
    else pure (exp, none)
  return some { idHash := h, accountId := r[0]!.str!, handle := r[1]!.str!, role := r[2]!.str!, csrf := r[3]!.str!,
                expiresAt := exp, oidcAuthAt := r[5]!.int?.map Int.toNat, renewedCookie := renewed }

/-- Whether a session still stands (not ended or expired, its account active), the account
still `sees` (by its id and current role) what the session uses, and, if given, `agentId` is
still one of the account's agents: re-checked by an open event stream. -/
def sessionStillValid (c : SQLite) (idHash : String) (agentId : Option String) (now : Nat)
    (sees : String → String → Bool := fun _ _ => true) : IO Bool := do
  let some r ← Db.query1 c ("SELECT s.account_id, a.role FROM sessions s JOIN accounts a ON a.id = s.account_id " ++
      "WHERE s.id_hash = ? AND s.expires_at > ? AND a.status = 'active'") #[.text idHash, .int now] | return false
  unless sees r[0]!.str! r[1]!.str! do return false
  match agentId with
  | none => return true
  | some aid =>
    return (← Db.query1 c "SELECT 1 FROM agents WHERE id = ? AND owner_id = ?" #[.text aid, r[0]!]).isSome

def endSession (c : SQLite) (idHash : String) : IO Unit :=
  Db.execP c "DELETE FROM sessions WHERE id_hash = ?" #[.text idHash]

/-- End every session of an account except `keep` (a password change, §6.2.2). -/
def endOtherSessions (c : SQLite) (accountId keep : String) : IO Unit :=
  Db.execP c "DELETE FROM sessions WHERE account_id = ? AND id_hash != ?" #[.text accountId, .text keep]

def endAllSessions (c : SQLite) (accountId : String) : IO Unit :=
  Db.execP c "DELETE FROM sessions WHERE account_id = ?" #[.text accountId]

/-- Delete expired sessions and OIDC logins older than ten minutes. -/
def prune (c : SQLite) (now : Nat) : IO Unit := do
  Db.execP c "DELETE FROM sessions WHERE expires_at <= ?" #[.int now]
  Db.execP c "DELETE FROM oidc_logins WHERE created_at <= ?" #[.int ((now : Int) - 600000)]

/-! ## Accounts -/

def accountCols : String := "id, handle, display_name, email, role, status, password_hash, created_at"

def accountJsonOf (c : SQLite) (r : Row) : IO Json := do
  let oidc := (← Db.query1 c "SELECT 1 FROM oidc_identities WHERE account_id = ? LIMIT 1" #[.text r[0]!.str!]).isSome
  let methods := (if r[6]! != .null then #["password"] else #[]) ++ (if oidc then #["oidc"] else #[])
  return Json.mkObj [("id", Json.str r[0]!.str!), ("handle", Json.str r[1]!.str!),
    ("displayName", Json.str r[2]!.str!), ("email", jOpt Json.str r[3]!.str?), ("role", Json.str r[4]!.str!),
    ("status", Json.str r[5]!.str!), ("loginMethods", toJson methods), ("createdAt", jTime r[7]!.int!)]

def accountRow? (c : SQLite) (id : String) : IO (Option Row) :=
  Db.query1 c ("SELECT " ++ accountCols ++ " FROM accounts WHERE id = ?") #[.text id]

def accountByHandle? (c : SQLite) (handle : String) : IO (Option Row) :=
  Db.query1 c ("SELECT " ++ accountCols ++ " FROM accounts WHERE handle = ?") #[.text handle]

def accountJson (c : SQLite) (id : String) : IO Json := do
  match ← accountRow? c id with
  | some r => accountJsonOf c r
  | none => return Json.null

/-- Create an account; `origin` tells how (`api`, `oidc`). -/
def insertAccount (c : SQLite) (handle displayName : String) (email : Option String) (role status : String)
    (passwordHash : Option String) (now : Nat) (origin : String) : IO String := do
  let id := "acc_" ++ (← Crypto.randomAlnum 16)
  Db.execP c ("INSERT INTO accounts (id, handle, display_name, email, role, status, password_hash, created_at, origin) " ++
    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
    #[.text id, .text handle, .text displayName, (email : SqlVal), .text role, .text status, (passwordHash : SqlVal), .int now,
      .text origin]
  return id

/-- The handles named in `auth.admins` have role `admin` and need no approval: applied whenever
such an account logs in, but only to an account made with `agora create-admin`. An account that
got the handle another way (registered before the handle was added to `auth.admins`, or named
after an OIDC claim) is never promoted: it is somebody else (`strangerAdmins`). -/
def promoteConfiguredAdmin (c : SQLite) (admins : Array String) (accountId handle : String) : IO Unit := do
  if admins.contains handle then
    Db.execP c ("UPDATE accounts SET role = 'admin', status = CASE WHEN status = 'pending' THEN 'active' ELSE status END " ++
      "WHERE id = ? AND origin = 'create-admin'") #[.text accountId]

/-- The handles of `auth.admins` that belong to accounts not made with `agora create-admin`: they
are not promoted, and the server says so when it starts. -/
def strangerAdmins (c : SQLite) (admins : Array String) : IO (Array String) :=
  admins.filterM fun h => do
    return (← Db.query1 c "SELECT 1 FROM accounts WHERE handle = ? AND origin != 'create-admin'" #[.text h]).isSome

/-! ## Validation -/

def validDisplayName (s : String) : Bool := 1 ≤ s.length && s.length ≤ 60

/-- A plausible e-mail address: one `@`, non-empty local part and domain with a dot, no spaces
or control characters, at most 254 characters. -/
def validEmail (s : String) : Bool :=
  s.length ≤ 254 && (match s.splitOn "@" with
    | [l, d] => !l.isEmpty && (d.splitOn ".").length ≥ 2 && (d.splitOn ".").all (!·.isEmpty)
    | _ => false) && s.all fun ch => ch.toNat > 32 && ch.toNat != 127

/-- `returnTo` (§6.2.2): a same-origin path, `^/(?![/\\])`, without control characters, at most
512 characters. -/
def validReturnTo (s : String) : Bool :=
  s.length ≤ 512 && s.startsWith "/" && !(s.startsWith "//") && !(s.startsWith "/\\") &&
    s.all fun ch => ch.toNat ≥ 32 && ch.toNat != 127

/-- The origin (`scheme://host[:port]`) of the public URL, which `Origin` must equal (§6.2.2). -/
def originOf (publicUrl : String) : String :=
  match publicUrl.splitOn "://" with
  | [scheme, rest] => scheme ++ "://" ++ ((rest.splitOn "/").headD "")
  | _ => publicUrl

/-- The public URL without a trailing slash. -/
def baseUrl (publicUrl : String) : String :=
  if publicUrl.endsWith "/" then (publicUrl.dropEnd 1).toString else publicUrl

end Agora.Server.Auth
