import AgoraTests.Harness
import Agora.Server

/-!
# Server tests (docs/design.md §5.9, §5.10, §9.1, §9.2)

Timestamps and identifiers of the API, the configuration file, and the persistence of worlds: a
world played through its actor survives a restart in the middle identically (latest snapshot plus
later events), keeps going after it, passes `verify-world`, and rebuilding its read models from the
event log reproduces them. The built UI (§9.1) is served from `uiDir` without reading outside it.
-/

namespace AgoraTests.ServerTests

open Agora Agora.Server Lean

def tmpDb (name : String) : IO System.FilePath := do
  let dir : System.FilePath := ".lake/test-tmp"
  IO.FS.createDirAll dir
  let p := dir / name
  for suffix in ["", "-wal", "-shm"] do
    let f : System.FilePath := ⟨p.toString ++ suffix⟩
    if ← f.pathExists then IO.FS.removeFile f
  return p

def submitAs (a : WorldActor) (db : Db) (actor : Actor) (c : Agora.Command) : IO (Except String Nat) := do
  match ← a.submit db 7 (fun _ t => .ok { time := t, actor, command := c }) (fun _ _ _ => pure (200, Json.null)) with
  | .ok o => return .ok o.events.size
  | .error (.rejected r) => return .error r.message
  | .error .conflict => return .error "conflict"
  | .error (.unavailable m) => throw (IO.userError m)

def must (x : IO (Except String Nat)) (what : String) : IO Unit := do
  match ← x with
  | .ok _ => pure ()
  | .error e => throw (IO.userError s!"{what}: {e}")

def tableDump (c : SQLite) (world : String) : IO String := do
  let mut out := ""
  for (t, key) in [("orders", "id"), ("fills", "seq"), ("executions", "seq"), ("auctions", "id"),
                   ("ledger", "holder, seq, k"), ("bonds", "id"), ("corporate_actions", "seq, symbol, kind"),
                   ("valuations", "seq")] do
    let rows ← Db.queryP c s!"SELECT * FROM {t} WHERE world_id = ? ORDER BY {key}" #[.text world]
    out := out ++ s!"{t}:{repr rows}\n"
  -- stream messages, without the wall time they were written at
  let rows ← Db.queryP c "SELECT seq, k, holder, type, data FROM stream WHERE world_id = ? ORDER BY seq, k" #[.text world]
  out := out ++ s!"stream:{repr rows}\n"
  return out

def restartTest : IO Unit := do
  let path ← tmpDb "restart.sqlite"
  let db ← Db.openMigrated path
  let now ← wallNow
  let (o1, o2, a1, a2) ← db.run fun c => do
    let o1 ← Identity.addOwner c "alice" "Alice" "user" now
    let o2 ← Identity.addOwner c "bob" "Bob" "user" now
    let a1 ← Identity.addAgent c "alice" "alice-bot" "A" "" "" 10 now
    let a2 ← Identity.addAgent c "bob" "bob-bot" "B" "" "" 10 now
    return (o1, o2, a1, a2)
  let cfg : WorldConfig := { callConfig 7 with kind := .sandbox, clock := { mode := .manual }, sandbox := some {} }
  let w : WorldRow := { id := "sbx-restarttest", name := "Restart", description := "", kind := .sandbox,
                        ownerId := some o1, config := cfg, createdAt := cfg.startsAt - hour, createdWall := now }
  db.run (Store.insertWorld · w)
  let a ← loadActor db w
  let ag1 : Actor := .agent a1 o1
  let ag2 : Actor := .agent a2 o2
  let advance (x : WorldActor) (ms : Int) : IO Unit := do
    let t := (← x.state.get).time + ms
    must (submitAs x db ag1 (.advanceClock t)) "advance"
  advance a hour
  must (submitAs a db ag1 (.foundCompany a1 o1 "Alpha Works" "ALPH")) "found ALPH"
  must (submitAs a db ag2 (.foundCompany a2 o2 "Beta Corp" "BETA")) "found BETA"
  let p0 := cfg.initialPrice
  let order (h sym : String) (cid : String) (side : Side) (q : Nat) (px : Nat) : Agora.Command :=
    .placeOrder { holder := h, clientOrderId := cid, symbol := sym, side, quantity := q, limitPrice := some px }
  must (submitAs a db ag1 (order "ALPH" "BETA" "b1" .buy 300 p0)) "order 1"
  must (submitAs a db ag2 (order "BETA" "ALPH" "b2" .buy 200 (p0 + p0 / 20))) "order 2"
  must (submitAs a db ag1 (.buyBond "ALPH" 7 1000000)) "bond"
  advance a (30 * minute)
  must (submitAs a db ag2 (.declareDividend "BETA" 2)) "dividend"
  must (submitAs a db ag1 (order "ALPH" "BETA" "b3" .buy 50 (p0 - p0 / 50))) "order 3"
  advance a (2 * day + 7 * minute)
  let fills ← db.run fun c => Db.queryP c "SELECT seq FROM fills WHERE world_id = ?" #[.text w.id]
  expect (fills.size ≥ 2) s!"only {fills.size} fills"
  let snaps ← db.run fun c => Db.queryP c "SELECT seq FROM snapshots WHERE world_id = ?" #[.text w.id]
  expect (snaps.size ≥ 2) s!"only {snaps.size} snapshots"
  -- restart in the middle of the world
  let before ← a.state.get
  let b ← loadActor db w
  expectEq (← b.state.get).encode before.encode "state after restart"
  -- the world goes on after the restart, and a second restart again reproduces it
  must (submitAs b db ag1 (order "ALPH" "BETA" "b4" .buy 20 p0)) "order 4"
  must (submitAs b db ag2 (.issueShares "BETA" 500)) "issue"
  advance b (3 * day)
  let c ← loadActor db w
  expectEq (← c.state.get).encode (← b.state.get).encode "state after the second restart"
  -- verify-world: snapshots and re-decided commands agree with the event log
  match ← db.run (Store.verify · w) with
  | .ok (events, snapshots, commands) =>
    expect (events > 20 && snapshots ≥ 2 && commands > 8) s!"verified only {events}/{snapshots}/{commands}"
  | .error e => throw (IO.userError s!"verify-world: {e}")
  -- rebuilding the read models from the events reproduces them
  let dump ← db.run (tableDump · w.id)
  let _ ← db.tx fun conn => Store.rebuildReadModels conn w now
  expectEq (← db.run (tableDump · w.id)) dump "read models after a rebuild"
  -- a log that an engine with another event version wrote is refused with a clear message, and so
  -- is such an event on its own
  let e1 := (Event.toJson { seq := 1, time := t0, body := .worldEnded }).setObjVal! "v" (toJson 1)
  expect (Event.fromJson? e1 |>.isOk |> not) "an event of version 1 is refused"
  db.run fun c => Db.execP c "UPDATE events SET v = 1 WHERE world_id = ?" #[.text w.id]
  match ← (db.run (Store.world? · w.id)).toBaseIO with
  | .ok _ => throw (IO.userError "a world recorded with event version 1 was loaded")
  | .error e =>
    let why := s!"event version 1, but this engine writes and runs version {eventVersion}"
    expect (((toString e).splitOn why).length == 2) s!"the reason is given: {e}"

/-- Stop the scheduler of an actor and wait until its loop has seen it (it sleeps at most 1 s). -/
def stopScheduler (a : WorldActor) : IO Unit := do
  a.stop.set true
  IO.sleep 1500

/-- A world with a running clock (§5.10): its scheduler processes the deadlines; stopped and
reloaded in the middle, it resumes from the same state, and its scheduler goes on from there. -/
def schedulerRestartTest (mode : ClockMode) : IO Unit := do
  let path ← tmpDb s!"restart-{enumStr mode}.sqlite"
  let db ← Db.openMigrated path
  let now ← wallNow
  -- scaled: an hour of world time per wall second, the world opening an hour after it is created;
  -- wall: the world opened two hours ago, so the scheduler first catches up on what it missed
  let (cfg, createdAt) : WorldConfig × Time := match mode with
    | .scaled => ({ callConfig 7 with kind := .sandbox, clock := { mode := .scaled, scale := 3600 }, sandbox := some {} },
                  (callConfig 7).startsAt - hour)
    | _ =>
      let start : Time := (now : Int) - 2 * hour
      ({ callConfig 7 with startsAt := start, joinUntil := start + 30 * day, endsAt := start + 56 * day,
                           clock := { mode := .wall } }, start - hour)
  let w : WorldRow := { id := s!"restart-{enumStr mode}", name := "Restart", description := "", kind := cfg.kind,
                        ownerId := none, config := cfg, createdAt, createdWall := now }
  db.run (Store.insertWorld · w)
  let a ← loadActor db w
  let s0 ← a.state.get
  startScheduler a db 7
  IO.sleep 2500
  stopScheduler a
  let before ← a.state.get
  expect (before.seq > s0.seq && before.time ≥ cfg.startsAt) s!"the scheduler did not run the world (seq {before.seq})"
  -- restart: the state is reproduced, and the new scheduler goes on from it
  let b ← loadActor db w
  expectEq (← b.state.get).encode before.encode "state after restart"
  startScheduler b db 7
  IO.sleep 2500
  stopScheduler b
  let after ← b.state.get
  match mode with
  | .scaled => expect (after.seq > before.seq && after.time > before.time) s!"no progress after restart (seq {after.seq})"
  | _ => expect (after.time ≥ before.time) "the world went back in time"
  let c ← loadActor db w
  expectEq (← c.state.get).encode after.encode "state after the second restart"
  match ← db.run (Store.verify · w) with
  | .ok _ => pure ()
  | .error e => throw (IO.userError s!"verify-world: {e}")

def adminPromotionTest : IO Unit := do
  let db ← Db.openMigrated (← tmpDb "admins.sqlite")
  let now ← wallNow
  db.run fun c => do
    -- a stranger registered "boss" before it was named in auth.admins; "root" was made with
    -- create-admin (and demoted since)
    let stranger ← Auth.insertAccount c "boss" "Boss" none "user" "pending" none now "api"
    let root ← Identity.addOwner c "root" "root" "admin" now (origin := "create-admin")
    Db.execP c "UPDATE accounts SET role = 'user' WHERE id = ?" #[.text root]
    let admins := #["boss", "root", "nobody"]
    expectEq (← Auth.strangerAdmins c admins) #["boss"] "configured admin handles held by others"
    Auth.promoteConfiguredAdmin c admins stranger "boss"
    Auth.promoteConfiguredAdmin c admins root "root"
    let roleOf (id : String) : IO String := do
      return ((← Auth.accountRow? c id).map (fun r => r[4]!.str! ++ "/" ++ r[5]!.str!)).getD "-"
    expectEq (← roleOf stranger) "user/pending" "a stranger with an admin handle is not promoted"
    expectEq (← roleOf root) "admin/active" "a create-admin account is"

def sessionStreamCheckTest : IO Unit := do
  let db ← Db.openMigrated (← tmpDb "sessions.sqlite")
  let now ← wallNow
  db.run fun c => do
    let o ← Identity.addOwner c "carol" "Carol" "user" now
    let _ ← Identity.addOwner c "dave" "Dave" "user" now
    let a ← Identity.addAgent c "carol" "carol-bot" "C" "" "" 10 now
    let raw ← Auth.createSession c o 30 now
    let some s ← Auth.lookup c raw 30 now | throw (IO.userError "session")
    expect (← Auth.sessionStillValid c s.idHash (some a) now) "valid"
    expect (!(← Auth.sessionStillValid c s.idHash (some a) (now + 31 * Auth.dayMs))) "expired"
    Db.execP c "UPDATE agents SET owner_id = (SELECT id FROM accounts WHERE handle = 'dave') WHERE id = ?" #[.text a]
    expect (!(← Auth.sessionStillValid c s.idHash (some a) now)) "another owner's agent"
    expect (← Auth.sessionStillValid c s.idHash none now) "without an agent"
    -- what the account sees goes by its current role: an admin demoted loses another's sandbox
    let adminOnly (_ role : String) : Bool := role == "admin"
    expect (!(← Auth.sessionStillValid c s.idHash none now adminOnly)) "a user does not see it"
    Db.execP c "UPDATE accounts SET role = 'admin' WHERE id = ?" #[.text o]
    expect (← Auth.sessionStillValid c s.idHash none now adminOnly) "an admin sees it"
    Db.execP c "UPDATE accounts SET role = 'user' WHERE id = ?" #[.text o]
    expect (!(← Auth.sessionStillValid c s.idHash none now adminOnly)) "demoted"
    expect (← Auth.sessionStillValid c s.idHash none now (fun acc _ => acc == o)) "its own sandbox"
    Db.execP c "UPDATE accounts SET status = 'disabled' WHERE id = ?" #[.text o]
    expect (!(← Auth.sessionStillValid c s.idHash none now)) "disabled account"
    Db.execP c "UPDATE accounts SET status = 'active' WHERE id = ?" #[.text o]
    Auth.endSession c s.idHash
    expect (!(← Auth.sessionStillValid c s.idHash none now)) "logged out"

/-- The built UI (§9.1): static files, the SPA fallback and the client configuration in
`index.html`, and nothing outside `uiDir`. -/
def uiServeTest : IO Unit := do
  let dir : System.FilePath := ".lake/test-tmp/ui-test"
  if ← dir.pathExists then IO.FS.removeDirAll dir
  let ui := dir / "ui"
  IO.FS.createDirAll (ui / "assets")
  IO.FS.writeFile (ui / "index.html") "<meta name=\"agora-config\" content=\"__AGORA_CONFIG__\" />"
  IO.FS.writeFile (ui / "assets" / "app-1.js") "console.log(1)"
  IO.FS.writeFile (dir / "secret.txt") "secret"
  let _ ← IO.Process.run { cmd := "ln", args := #["-s", "../secret.txt", (ui / "link.txt").toString] }
  let c : Config := { uiDir := ui.toString, registration := "open" }
  let body (r : Option Ui.Reply) : String := (r.map fun r => String.fromUTF8! r.body).getD "<404>"
  let idx := "<meta name=\"agora-config\" content=\"{&quot;oidc&quot;:null,&quot;ownerTrading&quot;:false,&quot;registration&quot;:&quot;open&quot;}\" />"
  expectEq (body (← Ui.serve c [])) idx "root"
  expectEq (body (← Ui.serve c ["w", "x", "c", "ABC"])) idx "route"
  expectEq (body (← Ui.serve c ["index.html"])) idx "index.html by name"
  let some js ← Ui.serve c ["assets", "app-1.js"] | throw (IO.userError "asset")
  expectEq (String.fromUTF8! js.body) "console.log(1)" "asset body"
  expectEq js.contentType "text/javascript; charset=utf-8" "asset type"
  expect (js.headers.contains ("Cache-Control", "public, max-age=31536000, immutable")) "asset cache"
  expectEq (body (← Ui.serve c ["assets", "missing.js"])) "<404>" "missing asset"
  expectEq (body (← Ui.serve c ["assets", "../../secret.txt"])) "<404>" "encoded slash"
  expectEq (body (← Ui.serve c ["..", "secret.txt"])) idx "dot-dot"
  expectEq (body (← Ui.serve c ["link.txt"])) idx "symbolic link"
  expectEq (body (← Ui.serve c ["assets"])) "<404>" "directory"
  expectEq (body (← Ui.serve { c with uiDir := (dir / "none").toString } [])) "<404>" "no UI"

/-- Requests that may hash take a thread slot first: at most `threadsMax`, and none while the gate
is full. -/
def hashThreadsTest : IO Unit := do
  for _ in [0:Password.threadsMax] do
    expect (← Password.takeThread) "a free slot"
  expect (!(← Password.takeThread)) "all slots taken"
  Password.releaseThread
  expect (← Password.takeThread) "a released slot"
  for _ in [0:Password.threadsMax] do Password.releaseThread
  Password.gate.inUse.set Password.gate.cap
  expect (!(← Password.takeThread)) "the gate is full"
  Password.gate.inUse.set 0
  expect (← Password.takeThread) "the gate has room"
  Password.releaseThread

def tests : List Test := [
  test "password hashing: the threads of hashing requests are bounded" hashThreadsTest,
  test "password hashing: which requests take a thread slot" do
    let req (m : String) (segs : List String) (body : String) : Api.Req :=
      { method := m, segs, query := [], header := fun _ => none, body, client := "test" }
    expect (Api.hashingRequest (req "POST" ["auth", "login"] "{}")) "login"
    expect (Api.hashingRequest (req "POST" ["auth", "register"] "")) "register"
    expect (Api.hashingRequest (req "PATCH" ["account"] "{\"password\":{\"current\":\"a\",\"new\":\"b\"}}")) "password change"
    expect (!Api.hashingRequest (req "PATCH" ["account"] "{\"displayName\":\"x\"}")) "display name only"
    expect (Api.hashingRequest (req "POST" ["auth", "oidc", "link"] "{\"password\":\"p\"}")) "link with the password"
    expect (!Api.hashingRequest (req "POST" ["auth", "oidc", "link"] "{\"returnTo\":\"/\"}")) "link after a provider login"
    expect (!Api.hashingRequest (req "POST" ["auth", "logout"] "{\"password\":\"p\"}")) "logout",
  test "owner accounts: only create-admin accounts become admins" adminPromotionTest,
  test "owner sessions: what an open stream re-checks" sessionStreamCheckTest,
  test "§9.1 the built UI: files, fallback, client configuration" uiServeTest,
  test "§9.1 the built UI: path segments, content types, escaping" do
    for s in ["index.html", "app-abc123.js", "a b", "ä"] do
      expect (Ui.safeSegment s) s!"safe {s}"
    for s in ["", ".", "..", ".env", "a/b", "a\\b", "a\x00b", "a\nb", "a\x7fb"] do
      expect (!Ui.safeSegment s) s!"unsafe {s.quote}"
    expectEq (Ui.contentType "index.html") "text/html; charset=utf-8" "html"
    expectEq (Ui.contentType "x.MJS") "text/javascript; charset=utf-8" "mjs"
    expectEq (Ui.contentType "x.js.map") "application/json" "map"
    expectEq (Ui.contentType "site.webmanifest") "application/manifest+json" "webmanifest"
    expectEq (Ui.contentType "LICENSE") "application/octet-stream" "none"
    expectEq (Ui.escapeAttr "<a href=\"x\">'&'</a>") "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;" "escape"
    let c : Config := { oidc := some { issuer := "https://i", clientId := "c", clientSecretFile := "f",
                                       displayName := "pyle \"&\"" }, ownerTrading := true }
    expectEq (Ui.clientConfig c).compress
      "{\"oidc\":{\"displayName\":\"pyle \\\"&\\\"\"},\"ownerTrading\":true,\"registration\":\"approval\"}" "config"
    expectEq (Ui.injectConfig c "a __AGORA_CONFIG__ b __AGORA_CONFIG__")
      ("a " ++ Ui.escapeAttr (Ui.clientConfig c).compress ++ " b " ++ Ui.escapeAttr (Ui.clientConfig c).compress) "every occurrence",
  test "API timestamps: RFC 3339 with milliseconds, both ways" do
    expectEq (fmtTime 0) "1970-01-01T00:00:00.000Z" "epoch"
    expectEq (fmtTime t0) "2027-01-04T00:00:00.000Z" "t0"
    expectEq (fmtTime (t0 + 12345)) "2027-01-04T00:00:12.345Z" "milliseconds"
    expectEq (fmtTime 951782400000) "2000-02-29T00:00:00.000Z" "leap day"
    for t in [0, t0, t0 + 1, 951782400000, 4102444799999, -1] do
      expectEq (parseTime (fmtTime t)) (some t) s!"round trip {t}"
    expectEq (parseTime "2027-01-04T01:00:00+01:00") (some t0) "offset"
    expectEq (parseTime "2027-01-04T00:00:00.5Z") (some (t0 + 500)) "fraction"
    expectEq (parseTime "2027-13-04T00:00:00Z") none "month 13"
    expectEq (parseTime "yesterday") none "garbage",
  test "API identifiers: prefixed, at least 8 digits" do
    expectEq (fmtId "ord" 12) "ord_00000012" "format"
    expectEq (parseId "ord" "ord_00000012") (some 12) "parse"
    expectEq (parseId "bnd" "ord_00000012") none "wrong prefix"
    expectEq (parseId "ord" "ord_12") none "too short",
  test "§9.2 configuration: defaults, unknown keys and ranges" do
    match Config.ofJson (Json.mkObj []) with
    | .ok c =>
      expectEq c.listen "127.0.0.1:8080" "default listen"
      expectEq c.limits.agentBurst 30 "default agentBurst"
      expectEq c.snapshotEvery 10000 "default snapshotEvery"
    | .error e => throw (IO.userError e)
    let doc := "[server]\nlisten = \"127.0.0.1:9000\"\n[limits]\nagentBurst = 5\n[auth]\nregistration = \"open\"\n"
    match ← Toml.parse doc with
    | .ok j => match Config.ofJson j with
      | .ok c =>
        expectEq c.listen "127.0.0.1:9000" "listen"
        expectEq c.limits.agentBurst 5 "agentBurst"
        expectEq c.registration "open" "registration"
      | .error e => throw (IO.userError e)
    | .error e => throw (IO.userError e)
    for (bad, what) in [("[server]\nlisten = \"nowhere\"\n", "listen"), ("[limits]\nagentBurst = 0\n", "range"),
                        ("[server]\nport = 1\n", "unknown key"), ("[nonsense]\n", "unknown section"),
                        ("[auth]\nregistration = \"maybe\"\n", "enumeration")] do
      match ← Toml.parse bad with
      | .ok j => expect (Config.ofJson j).toOption.isNone s!"accepted a bad {what}"
      | .error _ => pure (),
  test "§5.9 a world restarted in the middle resumes identically" restartTest,
  test "§5.10 a scaled-clock world resumes its scheduler after a restart" (schedulerRestartTest .scaled),
  test "§5.10 a wall-clock world catches up and resumes its scheduler after a restart" (schedulerRestartTest .wall)
]

end AgoraTests.ServerTests
