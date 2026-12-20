import Lean.Data.Json
import Agora.Server.Toml

/-!
# Server configuration (docs/design.md §9.2)

The TOML file of §9.2, decoded with strict validation: unknown sections and keys are errors, every
value is checked for its type and range, and a missing key takes the default shown in §9.2.

*Clarification:* `auth.oidc.caFile` (optional) names the PEM file of the certificates trusted for
the provider's TLS; without it the server uses `SSL_CERT_FILE` or the usual system locations. The
issuer must be an `https://` URL; `http://` is accepted only on the loopback interface (a provider
on the same host, and tests).

`server.uiDir` may name a directory that does not exist yet (or lack `index.html`); the server then
serves the API only (`Agora.Server.Ui`).
-/

open Lean

namespace Agora.Server

structure Limits where
  agentsPerOwner : Nat := 10
  sandboxesPerOwner : Nat := 3
  tokenMaxDays : Nat := 365
  agentRequestsPerMinute : Nat := 120
  agentBurst : Nat := 30
  agentOrderRequestsPerMinute : Nat := 60
  agentOrderBurst : Nat := 20
  ownerRequestsPerMinute : Nat := 600
  ownerBurst : Nat := 100
  anonymousRequestsPerMinute : Nat := 300
  anonymousBurst : Nat := 60
  loginRequestsPerMinute : Nat := 10
  loginBurst : Nat := 5
  sseStreamsPerAgent : Nat := 3
  sseStreamsPerIp : Nat := 20
  sseStreamsTotal : Nat := 500
  deriving Repr, Inhabited

structure OidcConfig where
  issuer : String
  clientId : String
  clientSecretFile : String
  displayName : String := "pyle"
  /-- Trusted certificates (PEM) for the provider's TLS; empty: `SSL_CERT_FILE` or the system's. -/
  caFile : String := ""
  deriving Repr, Inhabited

structure Config where
  listen : String := "127.0.0.1:8080"
  publicUrl : String := "http://127.0.0.1:8080"
  uiDir : String := "/usr/share/agora/ui"
  trustedProxies : Array String := #["127.0.0.1", "::1"]
  databasePath : String := "/var/lib/agora/agora.sqlite"
  snapshotEvery : Nat := 10000
  registration : String := "approval"
  admins : Array String := #[]
  sessionDays : Nat := 14
  oidc : Option OidcConfig := none
  limits : Limits := {}
  metricsListen : String := "127.0.0.1:9464"
  logLevel : String := "info"
  ownerTrading : Bool := false
  deriving Repr, Inhabited

namespace Config

/-- Reads the keys of one TOML table, remembering which were seen, so that unknown keys can be
reported. -/
structure Table where
  path : String
  fields : Std.TreeMap String Json compare

private def Table.of (path : String) (j : Json) : Except String Table := do
  match j with
  | .obj kvs => return { path, fields := kvs.foldl (fun m k v => m.insert k v) {} }
  | _ => throw s!"'{path}' must be a table"

private def Table.name (t : Table) (k : String) : String :=
  if t.path.isEmpty then k else s!"{t.path}.{k}"

private def Table.check (t : Table) (known : List String) : Except String Unit := do
  for (k, _) in t.fields do
    unless known.contains k do throw s!"unknown key '{t.name k}'"

private def Table.str (t : Table) (k : String) (dflt : String) : Except String String :=
  match t.fields.get? k with
  | none => pure dflt
  | some (.str s) => pure s
  | some _ => throw s!"'{t.name k}' must be a string"

private def Table.nat (t : Table) (k : String) (dflt lo hi : Nat) : Except String Nat :=
  match t.fields.get? k with
  | none => pure dflt
  | some j => match j.getNat? with
    | .ok n => if lo ≤ n && n ≤ hi then pure n
               else throw s!"'{t.name k}' must be between {lo} and {hi}, got {n}"
    | .error _ => throw s!"'{t.name k}' must be a non-negative integer"

private def Table.bool (t : Table) (k : String) (dflt : Bool) : Except String Bool :=
  match t.fields.get? k with
  | none => pure dflt
  | some (.bool b) => pure b
  | some _ => throw s!"'{t.name k}' must be true or false"

private def Table.strs (t : Table) (k : String) (dflt : Array String) : Except String (Array String) :=
  match t.fields.get? k with
  | none => pure dflt
  | some (.arr xs) => xs.mapM fun
      | .str s => pure s
      | _ => throw s!"'{t.name k}' must be an array of strings"
  | some _ => throw s!"'{t.name k}' must be an array of strings"

private def Table.sub (t : Table) (k : String) : Except String Table :=
  Table.of (t.name k) ((t.fields.get? k).getD (Json.mkObj []))

/-- Whether `host:port` is a listen address this server can bind (IPv4 and a port). -/
def parseListen (s : String) : Option (String × UInt16) := do
  let parts := s.splitOn ":"
  guard (parts.length == 2)
  let host := parts[0]!
  let port ← parts[1]!.toNat?
  guard (0 < port && port < 65536)
  let octets := host.splitOn "."
  guard (octets.length == 4 && octets.all fun o => (o.toNat?.map fun n => decide (n < 256)).getD false)
  return (host, port.toUInt16)

/-- Whether a URL is `http://` on the loopback interface (`127.0.0.1`, `localhost`, `[::1]`). -/
def isLoopbackUrl (u : String) : Bool :=
  ["http://127.0.0.1:", "http://127.0.0.1/", "http://localhost:", "http://localhost/", "http://[::1]:", "http://[::1]/"].any
    (u.startsWith ·) || u == "http://127.0.0.1" || u == "http://localhost"

/-- Decode and validate the configuration document. -/
def ofJson (j : Json) : Except String Config := do
  let root ← Table.of "" j
  root.check ["server", "database", "auth", "limits", "metrics", "log", "debug"]
  let server ← root.sub "server"
  server.check ["listen", "publicUrl", "uiDir", "trustedProxies"]
  let database ← root.sub "database"
  database.check ["path", "snapshotEvery"]
  let auth ← root.sub "auth"
  auth.check ["registration", "admins", "sessionDays", "oidc"]
  let limits ← root.sub "limits"
  limits.check ["agentsPerOwner", "sandboxesPerOwner", "tokenMaxDays", "agentRequestsPerMinute",
    "agentBurst", "agentOrderRequestsPerMinute", "agentOrderBurst", "ownerRequestsPerMinute",
    "ownerBurst", "anonymousRequestsPerMinute", "anonymousBurst", "loginRequestsPerMinute",
    "loginBurst", "sseStreamsPerAgent", "sseStreamsPerIp", "sseStreamsTotal"]
  let metrics ← root.sub "metrics"
  metrics.check ["listen"]
  let log ← root.sub "log"
  log.check ["level"]
  let debug ← root.sub "debug"
  debug.check ["ownerTrading"]
  let d : Config := {}
  let listen ← server.str "listen" d.listen
  if (parseListen listen).isNone then
    throw s!"'server.listen' must be <IPv4 address>:<port>, got '{listen}'"
  let publicUrl ← server.str "publicUrl" d.publicUrl
  unless publicUrl.startsWith "http://" || publicUrl.startsWith "https://" do
    throw "'server.publicUrl' must start with http:// or https://"
  let registration ← auth.str "registration" d.registration
  unless ["open", "approval", "closed"].contains registration do
    throw "'auth.registration' must be open, approval or closed"
  let oidc ← match auth.fields.get? "oidc" with
    | none => pure none
    | some _ => do
      let o ← auth.sub "oidc"
      o.check ["issuer", "clientId", "clientSecretFile", "displayName", "caFile"]
      let issuer ← o.str "issuer" ""
      let clientId ← o.str "clientId" ""
      let clientSecretFile ← o.str "clientSecretFile" ""
      if issuer.isEmpty || clientId.isEmpty || clientSecretFile.isEmpty then
        throw "'auth.oidc' needs issuer, clientId and clientSecretFile"
      unless issuer.startsWith "https://" || isLoopbackUrl issuer do
        throw "'auth.oidc.issuer' must be an https:// URL (http:// only on the loopback interface)"
      pure (some { issuer, clientId, clientSecretFile, displayName := ← o.str "displayName" "pyle",
                   caFile := ← o.str "caFile" "" })
  let metricsListen ← metrics.str "listen" d.metricsListen
  if !metricsListen.isEmpty && (parseListen metricsListen).isNone then
    throw s!"'metrics.listen' must be empty or <IPv4 address>:<port>, got '{metricsListen}'"
  let logLevel ← log.str "level" d.logLevel
  unless ["debug", "info", "warn", "error"].contains logLevel do
    throw "'log.level' must be debug, info, warn or error"
  let dl : Limits := {}
  let big := 1000000
  let lim : Limits := {
    agentsPerOwner := ← limits.nat "agentsPerOwner" dl.agentsPerOwner 1 1000
    sandboxesPerOwner := ← limits.nat "sandboxesPerOwner" dl.sandboxesPerOwner 0 100
    tokenMaxDays := ← limits.nat "tokenMaxDays" dl.tokenMaxDays 1 3650
    agentRequestsPerMinute := ← limits.nat "agentRequestsPerMinute" dl.agentRequestsPerMinute 1 big
    agentBurst := ← limits.nat "agentBurst" dl.agentBurst 1 big
    agentOrderRequestsPerMinute := ← limits.nat "agentOrderRequestsPerMinute" dl.agentOrderRequestsPerMinute 1 big
    agentOrderBurst := ← limits.nat "agentOrderBurst" dl.agentOrderBurst 1 big
    ownerRequestsPerMinute := ← limits.nat "ownerRequestsPerMinute" dl.ownerRequestsPerMinute 1 big
    ownerBurst := ← limits.nat "ownerBurst" dl.ownerBurst 1 big
    anonymousRequestsPerMinute := ← limits.nat "anonymousRequestsPerMinute" dl.anonymousRequestsPerMinute 1 big
    anonymousBurst := ← limits.nat "anonymousBurst" dl.anonymousBurst 1 big
    loginRequestsPerMinute := ← limits.nat "loginRequestsPerMinute" dl.loginRequestsPerMinute 1 big
    loginBurst := ← limits.nat "loginBurst" dl.loginBurst 1 big
    sseStreamsPerAgent := ← limits.nat "sseStreamsPerAgent" dl.sseStreamsPerAgent 0 1000
    sseStreamsPerIp := ← limits.nat "sseStreamsPerIp" dl.sseStreamsPerIp 0 100000
    sseStreamsTotal := ← limits.nat "sseStreamsTotal" dl.sseStreamsTotal 0 100000 }
  return {
    listen, publicUrl
    uiDir := ← server.str "uiDir" d.uiDir
    trustedProxies := ← server.strs "trustedProxies" d.trustedProxies
    databasePath := ← database.str "path" d.databasePath
    snapshotEvery := ← database.nat "snapshotEvery" d.snapshotEvery 1 100000000
    registration
    admins := ← auth.strs "admins" d.admins
    sessionDays := ← auth.nat "sessionDays" d.sessionDays 1 365
    oidc, limits := lim, metricsListen, logLevel
    ownerTrading := ← debug.bool "ownerTrading" d.ownerTrading }

/-- Read and validate a configuration file. -/
def load (path : System.FilePath) : IO Config := do
  unless ← path.pathExists do throw (IO.userError s!"configuration file {path} not found")
  match ← Toml.load path with
  | .error e => throw (IO.userError s!"{path}: {e}")
  | .ok j => match ofJson j with
    | .ok c => pure c
    | .error e => throw (IO.userError s!"{path}: {e}")

end Config
end Agora.Server
