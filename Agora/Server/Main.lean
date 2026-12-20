import Agora.Server.Http
import Agora.Basic

/-!
# Server startup and the command line (docs/design.md §9.1)

```
agora serve --config agora.toml
agora migrate --config …
agora backup --config … --to <file>
agora verify-world --config … <worldId>
agora rebuild-read-models --config … [<worldId>]
agora create-admin --config … <handle>
agora owner add --config … <handle> [--name <display name>] [--admin]
agora agent add --config … --owner <handle> <handle> [--name …] [--description …] [--model …]
agora token create --config … --agent <handle> --name <name> --scopes read,trade[,clock] [--days <n>]
agora token revoke --config … <tokenId>
agora world create --config … --file <world.json> [--owner <handle>]
agora --version
```

*Clarification:* `agora backup` uses SQLite's `VACUUM INTO`, which writes a consistent copy of the
database while the server keeps running (the binding has no wrapper for the online backup API).
Until worlds can be created through the API, `agora world create` reads a `WorldCreate` document
(docs/openapi.yaml): a public world needs an `id`; a sandbox (`"kind": "sandbox"`) needs `--owner`
and gets a generated `sbx-…` id. A running server picks up new worlds within two seconds.
-/

namespace Agora.Server

open Lean Api

/-- Load every world and start the schedulers of the open ones. -/
def startWorlds (app : App) : IO Unit := do
  let rows ← app.db.run Store.worlds
  for w in rows do
    if (← app.actors.get).contains w.id then continue
    let a ← loadActor app.db w
    app.actors.modify (·.insert w.id a)
    startScheduler a app.db app.config.snapshotEvery

def newApp (config : Config) (db : Db) : IO App := do
  return { config, db, version := Agora.version, actors := ← IO.mkRef {}, buckets := ← IO.mkRef {},
           streams := ← IO.mkRef {}, metrics := ← IO.mkRef {} }

def log (level msg : String) : IO Unit := do
  IO.eprintln (Json.mkObj [("time", jTime (← wallNow)), ("level", Json.str level), ("msg", Json.str msg)]).compress

def serve (config : Config) : IO Unit := do
  let db ← Db.openMigrated config.databasePath
  let app ← newApp config db
  Std.Async.Async.block do
    -- listen first: a second server on the same database fails here, before it runs any world
    let server ← serveHttp app
    (startWorlds app : IO Unit)
    -- worlds created by `agora world create` while the server runs, and pruning the activity
    -- log every five minutes
    let _ ← (IO.asTask (prio := .dedicated) do
      let mut lastPrune : Option Nat := none
      while true do
        IO.sleep 2000
        try startWorlds app catch e => log "error" s!"loading worlds: {e}"
        let t ← IO.monoMsNow
        if lastPrune.all (t - · ≥ 300000) then
          lastPrune := some t
          try pruneActivity app (← wallNow) catch e => log "error" s!"pruning the activity log: {e}" : IO _)
    (log "info" s!"agora {Agora.version} listening on {config.listen}" : IO Unit)
    server.waitShutdown

/-! ## Command line -/

structure Args where
  positional : List String := []
  flags : List (String × String) := []
  switches : List String := []

def parseArgs (xs : List String) (switchNames : List String := ["--admin"]) : Args := Id.run do
  let mut out : Args := {}
  let mut rest := xs
  while !rest.isEmpty do
    match rest with
    | x :: tl =>
      if switchNames.contains x then
        out := { out with switches := x :: out.switches }
        rest := tl
      else if x.startsWith "--" then
        match tl with
        | v :: tl' =>
          out := { out with flags := (x, v) :: out.flags }
          rest := tl'
        | [] =>
          out := { out with switches := x :: out.switches }
          rest := []
      else
        out := { out with positional := out.positional ++ [x] }
        rest := tl
    | [] => rest := []
  return out

def Args.flag? (a : Args) (k : String) : Option String := (a.flags.find? (·.1 == k)).map (·.2)

def Args.flag (a : Args) (k : String) : IO String :=
  match a.flag? k with
  | some v => pure v
  | none => throw (IO.userError s!"missing {k}")

def usage : String := "usage:
  agora serve --config <file>
  agora migrate --config <file>
  agora backup --config <file> --to <file>
  agora verify-world --config <file> <worldId>
  agora rebuild-read-models --config <file> [<worldId>]
  agora create-admin --config <file> <handle>
  agora owner add --config <file> <handle> [--name <display name>] [--admin]
  agora agent add --config <file> --owner <handle> <handle> [--name <name>] [--description <text>] [--model <text>]
  agora token create --config <file> --agent <handle> --name <name> --scopes read,trade[,clock] [--days <n>]
  agora token revoke --config <file> <tokenId>
  agora world create --config <file> --file <world.json> [--owner <handle>]
  agora --version"

def withDb (a : Args) (act : Config → Db → IO UInt32) : IO UInt32 := do
  let config ← Config.load (← a.flag "--config")
  let db ← Db.openMigrated config.databasePath
  act config db

/-- Create a world from a `WorldCreate` document. Returns its id. -/
def createWorld (config : Config) (db : Db) (doc : Json) (ownerHandle : Option String) : IO String := do
  let get (k : String) := (doc.getObjVal? k).toOption
  for (k, _) in (match doc with | .obj kvs => kvs.toArray | _ => #[]) do
    unless ["id", "name", "description", "kind", "config"].contains k do throw (IO.userError s!"unknown field '{k}'")
  let kind : WorldKind := if (get "kind").bind (·.getStr?.toOption) == some "sandbox" then .sandbox else .public
  let name := ((get "name").bind (·.getStr?.toOption)).getD ""
  if name.isEmpty || name.length > 60 then throw (IO.userError "name: 1–60 characters")
  let description := ((get "description").bind (·.getStr?.toOption)).getD ""
  let wall ← wallNow
  let id ← match kind, (get "id").bind (·.getStr?.toOption) with
    | .public, some i =>
      unless 3 ≤ i.length && i.length ≤ 40 && i.all (fun ch => ch.isLower || ch.isDigit || ch == '-') do
        throw (IO.userError "id: 3–40 of [a-z0-9-]")
      if i.startsWith "sbx-" then throw (IO.userError "invalid_config: a public world id must not start with sbx-")
      pure i
    | .public, none => throw (IO.userError "a public world needs an id")
    | .sandbox, some _ => throw (IO.userError "invalid_config: the server generates the id of a sandbox")
    | .sandbox, none => pure ("sbx-" ++ (← Crypto.randomBase32 16))
  let ownerId ← match kind, ownerHandle with
    | .sandbox, some h => match ← db.run (Identity.ownerId? · h) with
      | some o => pure (some o)
      | none => throw (IO.userError s!"no owner '{h}'")
    | .sandbox, none => throw (IO.userError "a sandbox needs --owner")
    | .public, _ => pure none
  if kind == .sandbox then
    let n := ((← db.run (Db.query1 · "SELECT COUNT(*) FROM worlds WHERE owner_id = ? AND status != 'ended'" #[(ownerId : SqlVal)])).map (·[0]!.nat!)).getD 0
    if n ≥ config.limits.sandboxesPerOwner then throw (IO.userError "sandbox_limit: too many active sandboxes")
  let seedBytes ← IO.getRandomBytes 32
  let seed := Crypto.toHex seedBytes
  let cfg ← match configOfInput ((get "config").getD (Json.mkObj [])) kind seed with
    | .ok c => pure c
    | .error e => throw (IO.userError s!"invalid_config: {e}")
  if let .error e := cfg.validate then throw (IO.userError s!"invalid_config: {e}")
  let createdAt : Time := if cfg.clock.mode == .wall then wall else cfg.startsAt
  if (← db.run (Store.world? · id)).isSome then throw (IO.userError "world_id_taken")
  db.run (Store.insertWorld · { id, name, description, kind, ownerId, config := cfg, createdAt, createdWall := wall })
  return id

def runCli (args : List String) : IO UInt32 := do
  match args with
  | ["--version"] =>
    IO.println s!"agora {Agora.version}"
    return 0
  | "serve" :: rest =>
    let a := parseArgs rest
    serve (← Config.load (← a.flag "--config"))
    return 0
  | "migrate" :: rest => withDb (parseArgs rest) fun _ _ => do
    IO.println "migrations applied"
    return 0
  | "backup" :: rest =>
    let a := parseArgs rest
    withDb a fun _ db => do
      let to_ ← a.flag "--to"
      if ← System.FilePath.pathExists to_ then throw (IO.userError s!"{to_} exists")
      db.run fun c => Db.execP c "VACUUM INTO ?" #[.text to_]
      IO.println s!"backup written to {to_}"
      return 0
  | "verify-world" :: rest =>
    let a := parseArgs rest
    withDb a fun _ db => do
      let [id] := a.positional | throw (IO.userError usage)
      let some w ← db.run (Store.world? · id) | throw (IO.userError s!"no world {id}")
      match ← db.run (Store.verify · w) with
      | .ok (e, s, c) =>
        IO.println s!"world {id}: {e} events, {s} snapshots and {c} commands verified"
        return 0
      | .error msg =>
        IO.eprintln s!"world {id}: verification failed: {msg}"
        return 1
  | "rebuild-read-models" :: rest =>
    let a := parseArgs rest
    withDb a fun _ db => do
      let ws ← db.run Store.worlds
      let ws := match a.positional with
        | [id] => ws.filter (fun (w : WorldRow) => w.id == id)
        | _ => ws
      for w in ws do
        let n ← db.tx fun c => do Store.rebuildReadModels c w (← wallNow)
        IO.println s!"world {w.id}: read models rebuilt from {n} events"
      return 0
  | "create-admin" :: rest =>
    let a := parseArgs rest
    withDb a fun _ db => do
      let [h] := a.positional | throw (IO.userError usage)
      let id ← db.run fun c => do Identity.addOwner c h h "admin" (← wallNow)
      IO.println id
      return 0
  | "owner" :: "add" :: rest =>
    let a := parseArgs rest
    withDb a fun _ db => do
      let [h] := a.positional | throw (IO.userError usage)
      let role := if a.switches.contains "--admin" then "admin" else "user"
      let id ← db.run fun c => do Identity.addOwner c h ((a.flag? "--name").getD h) role (← wallNow)
      IO.println id
      return 0
  | "agent" :: "add" :: rest =>
    let a := parseArgs rest
    withDb a fun config db => do
      let [h] := a.positional | throw (IO.userError usage)
      let owner ← a.flag "--owner"
      let id ← db.run fun c => do
        Identity.addAgent c owner h ((a.flag? "--name").getD h) ((a.flag? "--description").getD "")
          ((a.flag? "--model").getD "") config.limits.agentsPerOwner (← wallNow)
      IO.println id
      return 0
  | "token" :: "create" :: rest =>
    let a := parseArgs rest
    withDb a fun config db => do
      let scopes := ((← a.flag "--scopes").splitOn ",").map (·.trimAscii.toString)
      let days := ((a.flag? "--days").bind (·.toNat?)).getD config.limits.tokenMaxDays
      let (_, token) ← db.run fun c => do
        Identity.createToken c (← a.flag "--agent") (← a.flag "--name") scopes days config.limits.tokenMaxDays (← wallNow)
      IO.println token
      return 0
  | "token" :: "revoke" :: rest =>
    let a := parseArgs rest
    withDb a fun _ db => do
      let [id] := a.positional | throw (IO.userError usage)
      if ← db.run fun c => do Identity.revokeToken c id (← wallNow) then
        IO.println s!"token {id} revoked"
        return 0
      else
        IO.eprintln s!"no active token {id}"
        return 1
  | "world" :: "create" :: rest =>
    let a := parseArgs rest
    withDb a fun config db => do
      let doc ← match Json.parse (← IO.FS.readFile (← a.flag "--file")) with
        | .ok j => pure j
        | .error e => throw (IO.userError s!"world file: {e}")
      IO.println (← createWorld config db doc (a.flag? "--owner"))
      return 0
  | _ =>
    IO.eprintln usage
    return 2

end Agora.Server
