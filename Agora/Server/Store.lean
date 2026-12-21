import Agora.Server.Project

/-!
# World persistence (docs/design.md §5.9)

The write path of a world: one accepted command, its events, the read-model updates and the
stream messages derived from them, and (every `snapshotEvery` events, at every world-day boundary
and at the end of the world) a snapshot, all in one transaction. Loading a world takes its latest
snapshot and applies the events after it. `verify` replays a world from its first event, compares
the result with every snapshot and re-decides every stored command, comparing the events.
-/

namespace Agora.Server

open Lean

/-- A row of `worlds`. -/
structure WorldRow where
  id : WorldId
  name : String
  description : String
  kind : WorldKind
  ownerId : Option String
  config : WorldConfig
  createdAt : Time
  createdWall : Nat
  deriving Inhabited

namespace Store

def worldCols : String := "id, name, description, kind, owner_id, config, created_at, created_wall"

/-- A world whose events an older engine wrote cannot be run by this one (§5.9): the event version
changes whenever the engine would decide the same commands differently, so its log would no longer
replay against `verify`'s re-decision and its configuration may lack fields this engine needs. -/
def checkEventVersion (c : SQLite) (id : WorldId) : IO Unit := do
  let some r ← Db.query1 c "SELECT MIN(v), MAX(v) FROM events WHERE world_id = ?" #[.text id] | return
  if r[0]! == .null then return
  let (lo, hi) := (r[0]!.nat!, r[1]!.nat!)
  if lo != eventVersion || hi != eventVersion then
    throw (IO.userError (s!"world {id} was recorded with event version {lo}" ++
      (if hi != lo then s!"–{hi}" else "") ++ s!", but this engine writes and runs version {eventVersion} " ++
      "only: its rules decide commands differently, so the world cannot be continued or verified " ++
      "by this version; run it with the engine that created it, or remove it"))

def worldOfRow (r : Row) : IO WorldRow := do
  let cfg ← match (Json.parse r[5]!.str!) >>= fromJson? with
    | .ok c => pure c
    | .error e => throw (IO.userError s!"world {r[0]!.str!}: bad configuration: {e}")
  return { id := r[0]!.str!, name := r[1]!.str!, description := r[2]!.str!,
           kind := if r[3]!.str! == "sandbox" then .sandbox else .public,
           ownerId := r[4]!.str?, config := cfg, createdAt := r[6]!.int!, createdWall := r[7]!.nat! }

def insertWorld (c : SQLite) (w : WorldRow) : IO Unit :=
  Db.execP c ("INSERT INTO worlds (" ++ worldCols ++ ", status) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'scheduled')")
    #[.text w.id, .text w.name, .text w.description, .text (enumStr w.kind), (w.ownerId : SqlVal),
      .text (toJson w.config).compress, .int w.createdAt, .int w.createdWall]

def worlds (c : SQLite) : IO (Array WorldRow) := do
  (← Db.queryP c ("SELECT " ++ worldCols ++ " FROM worlds ORDER BY created_wall, id")).mapM fun r => do
    checkEventVersion c r[0]!.str!
    worldOfRow r

def world? (c : SQLite) (id : WorldId) : IO (Option WorldRow) := do
  match ← Db.query1 c ("SELECT " ++ worldCols ++ " FROM worlds WHERE id = ?") #[.text id] with
  | some r =>
    checkEventVersion c id
    some <$> worldOfRow r
  | none => pure none

/-- The handles of agents and owners, for the views. -/
def names (c : SQLite) : IO Names := do
  let agents ← Db.queryP c "SELECT id, handle FROM agents"
  let owners ← Db.queryP c "SELECT id, handle FROM accounts"
  let am : Std.HashMap String String := agents.foldl (fun m r => m.insert r[0]!.str! r[1]!.str!) {}
  let om : Std.HashMap String String := owners.foldl (fun m r => m.insert r[0]!.str! r[1]!.str!) {}
  -- unknown ids (house funds, tests) are shown as a valid handle
  let handle (m : Std.HashMap String String) (id : String) : String :=
    m.getD id ((id.toLower.toList.filter fun ch => ch.isAlphanum || ch == '-' || ch == '_').asString.take 32 |>.toString)
  return { agentHandle := handle am, ownerHandle := handle om }

/-- The handles of `names`, cached with the largest row ids of `agents` and `accounts` they were
read at: rows there are only ever added, and handles never change, so the cache is valid while
these ids stay the same. -/
abbrev NamesCache := IO.Ref (Option ((Int × Int) × Names))

def cachedNames (cache : NamesCache) (c : SQLite) : IO Names := do
  let key := match ← Db.query1 c
      "SELECT (SELECT COALESCE(MAX(rowid), 0) FROM agents), (SELECT COALESCE(MAX(rowid), 0) FROM accounts)" with
    | some r => (r[0]!.int!, r[1]!.int!)
    | none => (0, 0)
  if let some (k, n) ← cache.get then
    if k == key then return n
  let n ← names c
  cache.set (some (key, n))
  return n

/-- Execute the projection of `events` (applied one by one from `s0`): read models and stream
messages. Returns the final state. -/
def projectAll (c : SQLite) (world : WorldId) (names : Names) (s0 : WorldState)
    (events : Array Event) (wall : Nat) : IO WorldState := do
  let mut s := s0
  let mut ctx : ProjCtx := {}
  for e in events do
    let s1 := s.apply e
    let (ops, ctx') := project world names s e s1 ctx
    ctx := ctx'
    let mut k := 0
    for op in ops do
      match op with
      | .exec sql ps => Db.execP c sql ps
      | .msg h ty data =>
        Db.execP c "INSERT INTO stream (world_id, seq, k, wall, holder, type, data) VALUES (?, ?, ?, ?, ?, ?, ?)"
          #[.text world, .int e.seq, .int k, .int wall, (h : SqlVal), .text ty, .text data.compress]
        k := k + 1
      | .orderMsg h oid =>
        Db.execP c "INSERT INTO stream (world_id, seq, k, wall, holder, type, data) VALUES (?, ?, ?, ?, ?, 'order', ?)"
          #[.text world, .int e.seq, .int k, .int wall, .text h, .text "{}"]
        -- the order is read back when the message is sent, as it is then (see `Api`)
        Db.execP c "UPDATE stream SET data = ? WHERE world_id = ? AND seq = ? AND k = ?"
          #[.text (Json.mkObj [("type", "order"), ("orderId", jNat oid)]).compress, .text world, .int e.seq, .int k]
        k := k + 1
      | .bondMsg h bid =>
        Db.execP c "INSERT INTO stream (world_id, seq, k, wall, holder, type, data) VALUES (?, ?, ?, ?, ?, 'bond', ?)"
          #[.text world, .int e.seq, .int k, .int wall, .text h,
            .text (Json.mkObj [("type", "bond"), ("bondId", jNat bid)]).compress]
        k := k + 1
    s := s1
  return s

def eventRow (world : WorldId) (e : Event) : Array SqlVal :=
  let j := e.toJson
  #[.text world, .int e.seq, .int e.time, .text ((j.getObjValAs? String "type").toOption.getD ""),
    .int eventVersion, .text j.compress]

def snapshot (c : SQLite) (world : WorldId) (s : WorldState) (wall : Nat) : IO Unit := do
  Db.execP c "INSERT OR REPLACE INTO snapshots (world_id, seq, state, created_at) VALUES (?, ?, ?, ?)"
    #[.text world, .int s.seq, .text s.encode, .int wall]
  -- stream messages are replayable for 24 hours (§6.9)
  Db.execP c "DELETE FROM stream WHERE world_id = ? AND wall < ?" #[.text world, .int ((wall : Int) - 86400000)]

def wantsSnapshot (every : Nat) (s0 s1 : WorldState) (events : Array Event) : Bool :=
  s0.seq / every != s1.seq / every ||
  events.any fun e => e.body matches .worldDayStarted .. | .worldEnded

/-- Whether `append` compares the state the events produce with the decided state: about every
`crossCheckEvery` events, and at every snapshot. -/
def crossCheckEvery : Nat := 256

def crossCheckDue (s0 s1 : WorldState) : Bool :=
  s0.seq / crossCheckEvery != s1.seq / crossCheckEvery

/-- Persist one accepted command (§5.9 write path), with `extra` (e.g. the idempotency record) in
the same transaction. -/
def append (c : SQLite) (world : WorldId) (snapshotEvery : Nat) (s0 : WorldState) (env : Envelope)
    (events : Array Event) (s1 : WorldState) (wall : Nat) (extra : SQLite → IO Unit := fun _ => pure ())
    (names? : Option Names := none) : IO Unit := do
  let names ← match names? with
    | some n => pure n
    | none => names c
  let cmdSeq := match ← Db.query1 c "SELECT COALESCE(MAX(cmd_seq), 0) FROM commands WHERE world_id = ?" #[.text world] with
    | some r => r[0]!.nat! + 1
    | none => 1
  Db.execP c "INSERT INTO commands (world_id, cmd_seq, time, actor, command, first_seq, last_seq) VALUES (?, ?, ?, ?, ?, ?, ?)"
    #[.text world, .int cmdSeq, .int env.time, .text (toJson env.actor).compress, .text (toJson env).compress,
      .int (s0.seq + 1), .int s1.seq]
  for e in events do
    Db.execP c "INSERT INTO events (world_id, seq, time, type, v, payload) VALUES (?, ?, ?, ?, ?, ?)" (eventRow world e)
  let s ← projectAll c world names s0 events wall
  -- a consistency check of `apply` against `step`, sampled: it encodes the whole state twice
  let snap := wantsSnapshot snapshotEvery s0 s1 events
  if snap || crossCheckDue s0 s1 then
    if s.encode != s1.encode then
      throw (IO.userError s!"world {world}: applying the events does not reproduce the decided state")
  let status := enumStr s1.status
  Db.execP c "UPDATE worlds SET status = ? WHERE id = ?" #[.text status, .text world]
  if snap then snapshot c world s1 wall
  extra c

def initialState (w : WorldRow) : IO WorldState :=
  match WorldState.init w.config w.createdAt with
  | .ok s => pure s
  | .error e => throw (IO.userError s!"world {w.id}: {e}")

def decodeEvent (payload : String) : IO Event :=
  match Json.parse payload >>= Event.fromJson? with
  | .ok e => pure e
  | .error err => throw (IO.userError s!"undecodable event: {err}")

/-- The events of a world after `afterSeq`, in order. -/
def eventsAfter (c : SQLite) (world : WorldId) (afterSeq : Nat) (limit : Nat := 1000000000) : IO (Array Event) := do
  (← Db.queryP c "SELECT payload FROM events WHERE world_id = ? AND seq > ? ORDER BY seq LIMIT ?"
    #[.text world, .int afterSeq, .int limit]).mapM fun r => decodeEvent r[0]!.str!

/-- Load a world: its latest snapshot plus the events after it (§5.9). -/
def load (c : SQLite) (w : WorldRow) : IO WorldState := do
  let base ← match ← Db.query1 c "SELECT state FROM snapshots WHERE world_id = ? ORDER BY seq DESC LIMIT 1" #[.text w.id] with
    | some r => match WorldState.decode r[0]!.str! with
      | .ok s => pure s
      | .error e => throw (IO.userError s!"world {w.id}: undecodable snapshot: {e}")
    | none => initialState w
  let events ← eventsAfter c w.id base.seq
  return events.foldl WorldState.apply base

/-- Delete and rebuild the read models and stream messages of a world from its events. -/
def rebuildReadModels (c : SQLite) (w : WorldRow) (wall : Nat) : IO Nat := do
  for t in ["orders", "fills", "executions", "auctions", "ledger", "bonds", "corporate_actions",
            "valuations", "stream"] do
    Db.execP c s!"DELETE FROM {t} WHERE world_id = ?" #[.text w.id]
  let names ← names c
  let events ← eventsAfter c w.id 0
  let s0 ← initialState w
  let _ ← projectAll c w.id names s0 events wall
  return events.size

/-- Replay a world from its first event: every snapshot must equal the replayed state at its
sequence number, and re-deciding every stored command must produce the stored events. -/
def verify (c : SQLite) (w : WorldRow) : IO (Except String (Nat × Nat × Nat)) := do
  let s0 ← initialState w
  let events ← eventsAfter c w.id 0
  -- snapshots
  let snaps ← Db.queryP c "SELECT seq, state FROM snapshots WHERE world_id = ? ORDER BY seq" #[.text w.id]
  let mut s := s0
  let mut i := 0
  for r in snaps do
    let seq := r[0]!.nat!
    while i < events.size && events[i]!.seq ≤ seq do
      s := s.apply events[i]!
      i := i + 1
    if s.seq != seq then return .error s!"snapshot at seq {seq}: the event log ends at {s.seq}"
    if s.encode != r[1]!.str! then return .error s!"snapshot at seq {seq} differs from the replayed state"
  -- commands
  let cmds ← Db.queryP c "SELECT cmd_seq, command, first_seq, last_seq FROM commands WHERE world_id = ? ORDER BY cmd_seq" #[.text w.id]
  let mut st := s0
  for r in cmds do
    let env : Envelope ← match Json.parse r[1]!.str! >>= fromJson? with
      | .ok e => pure e
      | .error e => return .error s!"command {r[0]!.nat!}: undecodable: {e}"
    match step st env with
    | .error rej => return .error s!"command {r[0]!.nat!} is rejected on re-decision: {rej.message}"
    | .ok (es, st') =>
      let first := r[2]!.nat!
      let last := r[3]!.nat!
      let stored := events.filter fun e => first ≤ e.seq && e.seq ≤ last
      if es.map (·.toJson.compress) != stored.map (·.toJson.compress) then
        return .error s!"command {r[0]!.nat!}: re-decided events differ from the stored events {first}–{last}"
      st := st'
  if events.size > 0 && st.seq != events.back!.seq then
    return .error s!"the commands produce events up to {st.seq}, the log has {events.back!.seq}"
  return .ok (events.size, snaps.size, cmds.size)

end Store
end Agora.Server
