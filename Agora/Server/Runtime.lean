import Std.Time
import Agora.Server.Store
import Agora.Server.Config

/-!
# World actors and the scheduler (docs/design.md §5.10, §7)

One `WorldActor` per world owns its `WorldState`. Commands are serialised by the actor's lock:
`submit` decides a command on the current state, persists it (§5.9 write path), and only after the
commit publishes the new state through an `IO.Ref`, so readers never block and never see an
uncommitted state. A scheduler task per world with a wall or scaled clock waits for the world's
next deadline and submits a `tick` then; a manual clock moves only through `POST …/clock`.

World time: a wall clock is the server's clock; a scaled clock runs `k` times faster from the
world's creation, `worldTime = createdAt + k · (now − createdWall)`; a manual clock is the state's
own time.

*Clarification:* a scaled sandbox clock starts when the world is created (its `createdAt` is the
configured `startsAt`, so the world opens at once), not when it opens: the server needs the
correspondence between wall and world time before the world opens to know when that happens.
-/

namespace Agora.Server

open Lean

def wallNow : IO Nat := do
  return (← Std.Time.Timestamp.now).toMillisecondsSinceUnixEpoch.toInt.toNat

structure WorldActor where
  row : WorldRow
  state : IO.Ref WorldState
  lock : Std.BaseMutex
  /-- How far the actor was behind its last deadline when it processed it (wall ms). -/
  lagMs : IO.Ref Nat
  /-- Set to stop the scheduler (tests, shutdown). -/
  stop : IO.Ref Bool
  /-- The handles the projection shows (see `Store.cachedNames`). -/
  names : Store.NamesCache

/-- What a submitted command produced. -/
structure Outcome where
  events : Array Event
  state : WorldState
  /-- The status and body of the response (also what an idempotency record stores). -/
  status : Nat := 200
  body : Json := Json.null
  replayed : Bool := false
  deriving Inhabited

/-- An idempotency key in use (§6.5): who, which key, and the request it guards. -/
structure IdemKey where
  principal : String
  key : String
  method : String
  path : String
  bodyHash : String

inductive SubmitError where
  | rejected (r : Rejection)
  | conflict
  | unavailable (msg : String)

namespace WorldActor

def worldTime (a : WorldActor) (wall : Nat) : IO Time := do
  let c := a.row.config
  match c.clock.mode with
  | .wall => return wall
  | .scaled => return a.row.createdAt + c.clock.scale * ((wall : Int) - a.row.createdWall)
  | .manual => return (← a.state.get).time

/-- Wall milliseconds until world time `t` (0 if it has passed; `none` for a manual clock). -/
def wallUntil (a : WorldActor) (t : Time) (wall : Nat) : IO (Option Nat) := do
  let now ← a.worldTime wall
  let c := a.row.config
  match c.clock.mode with
  | .manual => return none
  | .wall => return some (t - now).toNat
  | .scaled => return some ((t - now).toNat / max 1 c.clock.scale)

private def withLock (a : WorldActor) (act : IO α) : IO α := do
  a.lock.lock
  try act finally a.lock.unlock

/-- Decide and persist one command. `mkEnv` builds the envelope from the current state (so that
checks and the time it is accepted at are consistent); `respond` computes the response inside the
transaction, after the read models were updated. With an idempotency key, a remembered key
replays the stored response, and a successful response is remembered in the same transaction. -/
def submit (a : WorldActor) (db : Db) (snapshotEvery : Nat)
    (mkEnv : WorldState → Time → Except Rejection Envelope)
    (respond : WorldState → Array Event → SQLite → IO (Nat × Json))
    (idem : Option IdemKey := none)
    (pre : WorldState → SQLite → IO (Option (Except SubmitError (Nat × Json))) := fun _ _ => pure none) :
    IO (Except SubmitError Outcome) := a.withLock do
  let wall ← wallNow
  let s0 ← a.state.get
  -- a check that needs the database and must not race with other commands (`clientOrderId`)
  match ← db.run (pre s0) with
  | some (.ok (status, body)) => return .ok { events := #[], state := s0, status, body, replayed := true }
  | some (.error e) => return .error e
  | none => pure ()
  -- an idempotency key seen before (§6.5)
  if let some k := idem then
    let prior ← db.run fun c => Db.query1 c
      "SELECT method, path, body_hash, response FROM idempotency WHERE world_id = ? AND principal = ? AND key = ? AND created_at > ?"
      #[.text a.row.id, .text k.principal, .text k.key, .int ((wall : Int) - 86400000)]
    if let some r := prior then
      if r[0]!.str! == k.method && r[1]!.str! == k.path && r[2]!.str! == k.bodyHash then
        let body := (Json.parse r[3]!.str!).toOption.getD Json.null
        return .ok { events := #[], state := s0, status := 200, body, replayed := true }
      else return .error .conflict
  let now ← a.worldTime wall
  let env ← match mkEnv s0 (max now s0.time) with
    | .ok e => pure e
    | .error r => return .error (.rejected r)
  match step s0 env with
  | .error r => return .error (.rejected r)
  | .ok (events, s1) =>
    if events.isEmpty then
      let (status, body) ← db.run fun c => respond s0 events c
      return .ok { events, state := s0, status, body }
    try
      let (status, body) ← db.tx fun c => do
        Store.append c a.row.id snapshotEvery s0 env events s1 wall (names? := some (← Store.cachedNames a.names c))
        let (status, body) ← respond s1 events c
        if let some k := idem then
          if 200 ≤ status && status < 300 then
            Db.execP c "DELETE FROM idempotency WHERE world_id = ? AND principal = ? AND key = ?"
              #[.text a.row.id, .text k.principal, .text k.key]
            Db.execP c ("INSERT INTO idempotency (world_id, principal, key, method, path, body_hash, status, response, created_at) " ++
              "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
              #[.text a.row.id, .text k.principal, .text k.key, .text k.method, .text k.path, .text k.bodyHash,
                .int status, .text body.compress, .int wall]
        return (status, body)
      a.state.set s1
      return .ok { events, state := s1, status, body }
    catch e =>
      return .error (.unavailable (toString e))

/-- Process everything due up to the world's current time (a `tick` by the system). -/
def tick (a : WorldActor) (db : Db) (snapshotEvery : Nat) : IO Unit := do
  match ← a.submit db snapshotEvery (fun _ t => .ok { time := t, actor := .system, command := .tick })
      (fun _ _ _ => pure (200, Json.null)) with
  | .ok _ => pure ()
  | .error (.unavailable msg) => IO.eprintln s!"world {a.row.id}: tick failed: {msg}"
  | .error _ => pure ()

/-- The scheduler of a world with a wall or scaled clock (§5.10): waits for the next deadline and
ticks; checks at least every second (and when the world has nothing due). -/
partial def schedulerLoop (a : WorldActor) (db : Db) (snapshotEvery : Nat) : IO Unit := do
  if ← a.stop.get then return
  let s ← a.state.get
  if s.status == .ended then return
  let wall ← wallNow
  match s.nextDeadline with
  | none => IO.sleep 1000
  | some d =>
    match ← a.wallUntil d wall with
    | none => return
    | some 0 =>
      let now ← a.worldTime wall
      let scale := if a.row.config.clock.mode == .scaled then max 1 a.row.config.clock.scale else 1
      a.lagMs.set ((now - d).toNat / scale)
      a.tick db snapshotEvery
    | some ms => IO.sleep (min ms 1000).toUInt32
  schedulerLoop a db snapshotEvery

/-- The current lag of the actor: how far its clock is past the next deadline (0 if not due). -/
def currentLag (a : WorldActor) : IO Nat := do
  let s ← a.state.get
  if s.status == .ended || a.row.config.clock.mode == .manual then return 0
  match s.nextDeadline with
  | none => return 0
  | some d =>
    let now ← a.worldTime (← wallNow)
    let scale := if a.row.config.clock.mode == .scaled then max 1 a.row.config.clock.scale else 1
    return (now - d).toNat / scale

end WorldActor

/-- Load a world's actor from the database (latest snapshot + later events). -/
def loadActor (db : Db) (w : WorldRow) : IO WorldActor := do
  let s ← db.run fun c => Store.load c w
  return { row := w, state := ← IO.mkRef s, lock := ← Std.BaseMutex.new, lagMs := ← IO.mkRef 0,
           stop := ← IO.mkRef false, names := ← IO.mkRef none }

/-- Start the scheduler of an actor in a dedicated thread (wall and scaled clocks). -/
def startScheduler (a : WorldActor) (db : Db) (snapshotEvery : Nat) : IO Unit := do
  if a.row.config.clock.mode == .manual then return
  let _ ← IO.asTask (prio := .dedicated) do
    try a.schedulerLoop db snapshotEvery
    catch e => IO.eprintln s!"world {a.row.id}: scheduler stopped: {e}"

end Agora.Server
