import Agora.Server.Db
import Agora.Server.Crypto

/-!
# Owners, agents and tokens (docs/design.md §2.1, §2.2, §6.2.3)

Identity is not game state and not event-sourced: plain rows in `accounts`, `agents` and
`tokens`. A token is `agora_<tokenId>_<secret>` with lower-case base32 parts; only
`SHA-256(secret)` and a display prefix (`agora_<tokenId>`, no character of the secret) are stored, and the secret is shown once, when it is
created.

Owners, agents and tokens are managed through the owner-facing API (`Api.Owner`); the command
line (`agora owner add`, `agora agent add`, `agora token create/revoke`) remains for bootstrapping
and scripts and applies the same rules: handles `[a-z0-9_-]{3,32}`, at most `limits.agentsPerOwner`
agents per owner, at most 10 active tokens per agent, lifetimes up to `limits.tokenMaxDays`.
-/

namespace Agora.Server.Identity

def validHandle (h : String) : Bool :=
  3 ≤ h.length && h.length ≤ 32 && h.all fun c => c.isLower || c.isDigit || c == '_' || c == '-'

def scopeNames : List String := ["read", "trade", "clock"]

/-- What a valid bearer token stands for. -/
structure TokenInfo where
  tokenId : String
  agentId : String
  agentHandle : String
  ownerId : String
  scopes : List String
  deriving Repr, Inhabited

def TokenInfo.has (t : TokenInfo) (scope : String) : Bool := t.scopes.contains scope

def ownerId? (c : SQLite) (handle : String) : IO (Option String) := do
  return (← Db.query1 c "SELECT id FROM accounts WHERE handle = ?" #[.text handle]).map (·[0]!.str!)

/-- Create an owner account from the command line (active, without a login method until a
password is set or an OIDC identity linked, see `Auth`). -/
def addOwner (c : SQLite) (handle displayName : String) (role : String) (now : Nat) (origin : String := "cli") :
    IO String := do
  unless validHandle handle do throw (IO.userError s!"invalid handle '{handle}' (3–32 of [a-z0-9_-])")
  if (← ownerId? c handle).isSome then throw (IO.userError s!"handle '{handle}' is taken")
  let id := "acc_" ++ (← Crypto.randomAlnum 16)
  Db.execP c "INSERT INTO accounts (id, handle, display_name, role, status, created_at, origin) VALUES (?, ?, ?, ?, 'active', ?, ?)"
    #[.text id, .text handle, .text displayName, .text role, .int now, .text origin]
  return id

def agentId? (c : SQLite) (handle : String) : IO (Option String) := do
  return (← Db.query1 c "SELECT id FROM agents WHERE handle = ?" #[.text handle]).map (·[0]!.str!)

/-- Register an agent of an owner (§2.2). -/
def addAgent (c : SQLite) (ownerHandle handle displayName description model : String) (maxAgents : Nat)
    (now : Nat) : IO String := do
  let some owner ← ownerId? c ownerHandle | throw (IO.userError s!"no owner '{ownerHandle}'")
  unless validHandle handle do throw (IO.userError s!"invalid handle '{handle}' (3–32 of [a-z0-9_-])")
  if (← agentId? c handle).isSome then throw (IO.userError s!"handle '{handle}' is taken")
  let n := ((← Db.query1 c "SELECT COUNT(*) FROM agents WHERE owner_id = ?" #[.text owner]).map (·[0]!.nat!)).getD 0
  if n ≥ maxAgents then throw (IO.userError s!"owner '{ownerHandle}' has {n} agents, the limit is {maxAgents}")
  let id := "agt_" ++ (← Crypto.randomAlnum 16)
  Db.execP c "INSERT INTO agents (id, owner_id, handle, display_name, description, model, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)"
    #[.text id, .text owner, .text handle, .text displayName, .text description, .text model, .int now]
  return id

def validScopes (scopes : List String) : Bool :=
  !scopes.isEmpty && scopes.all scopeNames.contains && scopes.eraseDups.length == scopes.length

/-- The active (neither revoked nor expired) tokens of an agent. -/
def activeTokens (c : SQLite) (agentId : String) (now : Nat) : IO Nat := do
  return ((← Db.query1 c "SELECT COUNT(*) FROM tokens WHERE agent_id = ? AND revoked_at IS NULL AND expires_at > ?"
    #[.text agentId, .int now]).map (·[0]!.nat!)).getD 0

/-- At most this many active tokens per agent (§6.2.3). -/
def maxActiveTokens : Nat := 10

/-- Store a new token of an agent (checked by the caller); returns its id and the full secret
token (shown once). -/
def insertToken (c : SQLite) (agentId name : String) (scopes : List String) (expiresAt now : Nat) :
    IO (String × String) := do
  let id := "tok_" ++ (← Crypto.randomBase32 16)
  let secret ← Crypto.randomBase32 52
  let token := s!"agora_{id}_{secret}"
  Db.execP c "INSERT INTO tokens (id, agent_id, name, scopes, hash, prefix, created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
    #[.text id, .text agentId, .text name, .text (",".intercalate scopes), .text (Crypto.sha256Hex secret),
      .text s!"agora_{id}", .int now, .int expiresAt]
  return (id, token)

/-- Create a token from the command line; returns its id and the full secret token. -/
def createToken (c : SQLite) (agentHandle name : String) (scopes : List String) (days maxDays : Nat)
    (now : Nat) : IO (String × String) := do
  let some agent ← agentId? c agentHandle | throw (IO.userError s!"no agent '{agentHandle}'")
  if name.isEmpty || name.length > 60 then throw (IO.userError "a token name has 1–60 characters")
  unless validScopes scopes do throw (IO.userError "scopes: one or more of read, trade, clock, each once")
  if days == 0 || days > maxDays then throw (IO.userError s!"a token lives 1–{maxDays} days")
  if (← activeTokens c agent now) ≥ maxActiveTokens then throw (IO.userError "an agent has at most 10 active tokens")
  insertToken c agent name scopes (now + days * 86400000) now

/-- Revoke a token at once (§6.2.3). Returns false if there is no such active token. -/
def revokeToken (c : SQLite) (tokenId : String) (now : Nat) : IO Bool := do
  let before ← Db.query1 c "SELECT revoked_at FROM tokens WHERE id = ?" #[.text tokenId]
  match before with
  | some r =>
    if r[0]! != .null then return false
    Db.execP c "UPDATE tokens SET revoked_at = ? WHERE id = ?" #[.int now, .text tokenId]
    return true
  | none => return false

/-- How stale `tokens.last_used_at` may get (ms). -/
def lastUsedResolutionMs : Int := 60000

/-- Resolve a bearer token (`agora_tok_…_…`): unknown, revoked, expired tokens and tokens of
deactivated agents or of owners whose account is not active give `none`. -/
def authenticate (c : SQLite) (token : String) (now : Nat) : IO (Option TokenInfo) := do
  let parts := token.splitOn "_"
  -- agora, tok, <id>, <secret>
  unless parts.length == 4 && parts[0]! == "agora" && parts[1]! == "tok" do return none
  let id := "tok_" ++ parts[2]!
  let secret := parts[3]!
  let some r ← Db.query1 c ("SELECT t.hash, t.agent_id, a.handle, a.owner_id, t.scopes, t.last_used_at FROM tokens t " ++
      "JOIN agents a ON a.id = t.agent_id JOIN accounts o ON o.id = a.owner_id " ++
      "WHERE t.id = ? AND t.revoked_at IS NULL AND t.expires_at > ? AND a.active = 1 AND o.status = 'active'")
      #[.text id, .int now] | return none
  unless Crypto.constEq r[0]!.str! (Crypto.sha256Hex secret) do return none
  -- `last_used_at` is kept to the minute: no write (and fsync) on every request
  let stale := match r[5]! with
    | .int t => decide (t + lastUsedResolutionMs ≤ (now : Int))
    | _ => true
  if stale then
    Db.execP c "UPDATE tokens SET last_used_at = ? WHERE id = ?" #[.int now, .text id]
  return some { tokenId := id, agentId := r[1]!.str!, agentHandle := r[2]!.str!, ownerId := r[3]!.str!,
                scopes := (r[4]!.str!.splitOn ",").filter (· ≠ "") }

/-- Whether an authenticated token still stands: not revoked, not expired, and its agent active.
An open event stream checks this every few seconds, so that revocation is immediate there too
(§6.2.3). -/
def stillValid (c : SQLite) (tokenId : String) (now : Nat) : IO Bool := do
  return (← Db.query1 c ("SELECT 1 FROM tokens t JOIN agents a ON a.id = t.agent_id JOIN accounts o ON o.id = a.owner_id " ++
      "WHERE t.id = ? AND t.revoked_at IS NULL AND t.expires_at > ? AND a.active = 1 AND o.status = 'active'")
      #[.text tokenId, .int now]).isSome

end Agora.Server.Identity
