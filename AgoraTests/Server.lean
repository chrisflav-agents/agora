import AgoraTests.Harness
import Agora.Server

/-!
# Server tests (docs/design.md §5.9, §5.10, §9.2)

Timestamps and identifiers of the API, the configuration file, and the persistence of worlds: a
world played through its actor survives a restart in the middle identically (latest snapshot plus
later events), keeps going after it, passes `verify-world`, and rebuilding its read models from the
event log reproduces them.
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

def tests : List Test := [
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
  test "§5.9 a world restarted in the middle resumes identically" restartTest
]

end AgoraTests.ServerTests
