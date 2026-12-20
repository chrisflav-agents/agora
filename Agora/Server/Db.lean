import SQLite
import Lean.Data.Json
import Std.Sync.Mutex

/-!
# SQLite access and migrations (docs/design.md §5.9)

One connection per server process, in WAL mode with `synchronous = FULL`, guarded by one lock:
every access goes through `Db.run`, which holds the lock for the whole closure, so a closure that
opens a transaction has the connection to itself until it commits.

Migrations are numbered SQL scripts compiled into the binary; `migrate` applies the ones the
database has not seen, each in its own transaction, and records them in `schema_migrations`.
-/

namespace Agora.Server

/-- A value bound to or read from a statement. -/
inductive SqlVal where
  | int (n : Int)
  | text (s : String)
  | null
  deriving Repr, BEq, Inhabited

instance : Coe String SqlVal := ⟨.text⟩
instance : Coe Int SqlVal := ⟨.int⟩
instance : Coe Nat SqlVal := ⟨fun n => .int n⟩
instance : Coe (Option String) SqlVal := ⟨fun | some s => .text s | none => .null⟩

def SqlVal.int! : SqlVal → Int
  | .int n => n
  | .text s => s.toInt?.getD 0
  | .null => 0

def SqlVal.nat! (v : SqlVal) : Nat := v.int!.toNat

def SqlVal.str! : SqlVal → String
  | .text s => s
  | .int n => toString n
  | .null => ""

def SqlVal.str? : SqlVal → Option String
  | .text s => some s
  | .int n => some (toString n)
  | .null => none

def SqlVal.int? : SqlVal → Option Int
  | .int n => some n
  | .text s => s.toInt?
  | .null => none

abbrev Row := Array SqlVal

/-- The connection and the lock that serialises its use. -/
structure Db where
  conn : SQLite
  lock : Std.BaseMutex

namespace Db

/-- The migrations, in order. Never edit one that was released: add a new one. -/
def migrations : Array String := #[
  -- 1: worlds, the event log, snapshots, read models, identity, activity, idempotency
  "CREATE TABLE worlds (
     id TEXT PRIMARY KEY,
     name TEXT NOT NULL,
     description TEXT NOT NULL DEFAULT '',
     kind TEXT NOT NULL,
     status TEXT NOT NULL,
     owner_id TEXT,
     config TEXT NOT NULL,
     created_at INTEGER NOT NULL,
     created_wall INTEGER NOT NULL);
   CREATE TABLE commands (
     world_id TEXT NOT NULL,
     cmd_seq INTEGER NOT NULL,
     time INTEGER NOT NULL,
     actor TEXT NOT NULL,
     command TEXT NOT NULL,
     first_seq INTEGER NOT NULL,
     last_seq INTEGER NOT NULL,
     PRIMARY KEY (world_id, cmd_seq));
   CREATE TABLE events (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     time INTEGER NOT NULL,
     type TEXT NOT NULL,
     v INTEGER NOT NULL,
     payload TEXT NOT NULL,
     PRIMARY KEY (world_id, seq));
   CREATE TABLE snapshots (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     state TEXT NOT NULL,
     created_at INTEGER NOT NULL,
     PRIMARY KEY (world_id, seq));
   CREATE TABLE orders (
     world_id TEXT NOT NULL,
     id INTEGER NOT NULL,
     holder TEXT NOT NULL,
     client_order_id TEXT NOT NULL,
     symbol TEXT NOT NULL,
     side TEXT NOT NULL,
     type TEXT NOT NULL,
     quantity INTEGER NOT NULL,
     filled INTEGER NOT NULL DEFAULT 0,
     limit_price INTEGER NOT NULL,
     tif TEXT NOT NULL,
     status TEXT NOT NULL,
     cancel_reason TEXT,
     accepted_at INTEGER NOT NULL,
     effective_at INTEGER NOT NULL,
     cancel_requested_at INTEGER,
     cancel_effective_at INTEGER,
     closed_at INTEGER,
     notional INTEGER NOT NULL DEFAULT 0,
     fees INTEGER NOT NULL DEFAULT 0,
     reserved_cash INTEGER NOT NULL DEFAULT 0,
     updated_seq INTEGER NOT NULL,
     PRIMARY KEY (world_id, id));
   CREATE UNIQUE INDEX orders_client ON orders (world_id, holder, client_order_id);
   CREATE INDEX orders_holder ON orders (world_id, holder, id);
   CREATE TABLE fills (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     holder TEXT NOT NULL,
     order_id INTEGER NOT NULL,
     data TEXT NOT NULL,
     PRIMARY KEY (world_id, seq));
   CREATE INDEX fills_holder ON fills (world_id, holder, seq);
   CREATE INDEX fills_order ON fills (world_id, order_id, seq);
   CREATE TABLE executions (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     symbol TEXT NOT NULL,
     time INTEGER NOT NULL,
     price INTEGER NOT NULL,
     quantity INTEGER NOT NULL,
     auction_id INTEGER,
     PRIMARY KEY (world_id, seq));
   CREATE INDEX executions_symbol ON executions (world_id, symbol, seq);
   CREATE TABLE auctions (
     world_id TEXT NOT NULL,
     id INTEGER NOT NULL,
     seq INTEGER NOT NULL,
     symbol TEXT NOT NULL,
     data TEXT NOT NULL,
     PRIMARY KEY (world_id, id));
   CREATE INDEX auctions_symbol ON auctions (world_id, symbol, id);
   CREATE TABLE ledger (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     k INTEGER NOT NULL,
     holder TEXT NOT NULL,
     data TEXT NOT NULL,
     PRIMARY KEY (world_id, holder, seq, k));
   CREATE TABLE bonds (
     world_id TEXT NOT NULL,
     id INTEGER NOT NULL,
     holder TEXT NOT NULL,
     maturity_days INTEGER NOT NULL,
     rate_bps_per_day INTEGER NOT NULL,
     principal INTEGER NOT NULL,
     bought_at INTEGER NOT NULL,
     status TEXT NOT NULL,
     redeemed_at INTEGER,
     redeemed_cents INTEGER,
     PRIMARY KEY (world_id, id));
   CREATE INDEX bonds_holder ON bonds (world_id, holder, id);
   CREATE TABLE corporate_actions (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     symbol TEXT NOT NULL,
     kind TEXT NOT NULL,
     status TEXT NOT NULL,
     time INTEGER NOT NULL,
     per_share INTEGER,
     total INTEGER,
     quantity INTEGER,
     paid_at INTEGER,
     PRIMARY KEY (world_id, seq, symbol, kind));
   CREATE INDEX corporate_symbol ON corporate_actions (world_id, symbol, seq);
   CREATE TABLE valuations (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     time INTEGER NOT NULL,
     data TEXT NOT NULL,
     PRIMARY KEY (world_id, seq));
   CREATE TABLE stream (
     world_id TEXT NOT NULL,
     seq INTEGER NOT NULL,
     k INTEGER NOT NULL,
     wall INTEGER NOT NULL,
     holder TEXT,
     type TEXT NOT NULL,
     data TEXT NOT NULL,
     PRIMARY KEY (world_id, seq, k));
   CREATE TABLE accounts (
     id TEXT PRIMARY KEY,
     handle TEXT NOT NULL UNIQUE,
     display_name TEXT NOT NULL,
     email TEXT,
     role TEXT NOT NULL,
     status TEXT NOT NULL,
     password_hash TEXT,
     created_at INTEGER NOT NULL);
   CREATE TABLE oidc_identities (
     issuer TEXT NOT NULL,
     subject TEXT NOT NULL,
     account_id TEXT NOT NULL,
     PRIMARY KEY (issuer, subject));
   CREATE TABLE sessions (
     id_hash TEXT PRIMARY KEY,
     account_id TEXT NOT NULL,
     csrf TEXT NOT NULL,
     created_at INTEGER NOT NULL,
     expires_at INTEGER NOT NULL);
   CREATE TABLE agents (
     id TEXT PRIMARY KEY,
     owner_id TEXT NOT NULL,
     handle TEXT NOT NULL UNIQUE,
     display_name TEXT NOT NULL,
     description TEXT NOT NULL DEFAULT '',
     model TEXT NOT NULL DEFAULT '',
     active INTEGER NOT NULL DEFAULT 1,
     created_at INTEGER NOT NULL);
   CREATE TABLE tokens (
     id TEXT PRIMARY KEY,
     agent_id TEXT NOT NULL,
     name TEXT NOT NULL,
     scopes TEXT NOT NULL,
     hash TEXT NOT NULL UNIQUE,
     prefix TEXT NOT NULL,
     created_at INTEGER NOT NULL,
     expires_at INTEGER NOT NULL,
     last_used_at INTEGER,
     revoked_at INTEGER);
   CREATE INDEX tokens_agent ON tokens (agent_id);
   CREATE TABLE activity (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     agent_id TEXT NOT NULL,
     token_id TEXT NOT NULL,
     time INTEGER NOT NULL,
     method TEXT NOT NULL,
     route TEXT NOT NULL,
     world_id TEXT,
     status INTEGER NOT NULL,
     error_code TEXT,
     error_detail TEXT,
     latency_ms INTEGER NOT NULL,
     request_id TEXT NOT NULL);
   CREATE INDEX activity_agent ON activity (agent_id, id);
   CREATE TABLE idempotency (
     world_id TEXT NOT NULL,
     principal TEXT NOT NULL,
     key TEXT NOT NULL,
     method TEXT NOT NULL,
     path TEXT NOT NULL,
     body_hash TEXT NOT NULL,
     status INTEGER NOT NULL,
     response TEXT NOT NULL,
     created_at INTEGER NOT NULL);
   CREATE UNIQUE INDEX idempotency_key ON idempotency (world_id, principal, key);",
  -- 2: pruning the activity log by time, candles by time range
  "CREATE INDEX activity_time ON activity (time);
   CREATE INDEX executions_time ON executions (world_id, symbol, time);",
  -- 3: owner logins: pending OIDC logins, the session index, linked identities by account
  "CREATE TABLE oidc_logins (
     state_hash TEXT PRIMARY KEY,
     browser_hash TEXT NOT NULL,
     nonce TEXT NOT NULL,
     verifier TEXT NOT NULL,
     return_to TEXT NOT NULL,
     link_account_id TEXT,
     created_at INTEGER NOT NULL);
   CREATE INDEX sessions_account ON sessions (account_id);
   CREATE INDEX oidc_account ON oidc_identities (account_id);",
  -- 4: when a session last logged in with the OIDC provider (setting a first password needs a
  -- recent one), and how an account was created (only `create-admin` accounts become admins)
  "ALTER TABLE sessions ADD COLUMN oidc_auth_at INTEGER;
   ALTER TABLE accounts ADD COLUMN origin TEXT NOT NULL DEFAULT 'unknown';",
  -- 5: the event log filtered by type (`GET /worlds/{id}/events?type=…`, e.g. the valuation history)
  "CREATE INDEX events_type ON events (world_id, type, seq);"
]

def bindAll (stmt : SQLite.Stmt) (ps : Array SqlVal) : IO Unit := do
  for h : i in [0:ps.size] do
    let idx : Int32 := (i + 1).toInt32
    match ps[i] with
    | .int n => stmt.bindInt64 idx n.toInt64
    | .text s => stmt.bindText idx s
    | .null => stmt.bindNull idx

/-- Run a statement that returns no rows. -/
def execP (c : SQLite) (sql : String) (ps : Array SqlVal := #[]) : IO Unit := do
  let stmt ← c.prepare sql
  bindAll stmt ps
  let _ ← stmt.step

/-- Run a query and read all rows. -/
def queryP (c : SQLite) (sql : String) (ps : Array SqlVal := #[]) : IO (Array Row) := do
  let stmt ← c.prepare sql
  bindAll stmt ps
  let n := stmt.columnCount
  let mut rows := #[]
  while ← stmt.step do
    let mut row : Row := #[]
    for i in [0:n.toNat] do
      let col : Int32 := i.toInt32
      match ← stmt.columnType col with
      | .null => row := row.push .null
      | .integer => row := row.push (.int (← stmt.columnInt64 col).toInt)
      | _ => row := row.push (.text (← stmt.columnText col))
    rows := rows.push row
  return rows

def query1 (c : SQLite) (sql : String) (ps : Array SqlVal := #[]) : IO (Option Row) := do
  return (← queryP c sql ps)[0]?

/-- Run `act` with the connection, holding the lock. -/
def run (db : Db) (act : SQLite → IO α) : IO α := do
  db.lock.lock
  try act db.conn finally db.lock.unlock

/-- Run `act` in one transaction (`BEGIN IMMEDIATE`), holding the lock. -/
def tx (db : Db) (act : SQLite → IO α) : IO α :=
  db.run fun c => c.transaction (act c) (mode := .immediate)

/-- The migrations applied so far. -/
def appliedVersion (c : SQLite) : IO Nat := do
  c.exec "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)"
  match ← query1 c "SELECT COALESCE(MAX(version), 0) FROM schema_migrations" with
  | some r => pure r[0]!.nat!
  | none => pure 0

/-- Apply the pending migrations; returns how many were applied. -/
def migrate (db : Db) : IO Nat := db.run fun c => do
  let have_ ← appliedVersion c
  let mut n := 0
  for h : i in [0:migrations.size] do
    if i + 1 > have_ then
      c.transaction (mode := .immediate) do
        c.exec migrations[i]
        execP c "INSERT INTO schema_migrations (version, applied_at) VALUES (?, ?)"
          #[.int (i + 1), .int (← IO.monoMsNow)]
      n := n + 1
  return n

/-- Open the database (creating it), in WAL mode with full synchronisation. -/
def openFile (path : System.FilePath) : IO Db := do
  if let some dir := path.parent then
    if dir.toString != "" then IO.FS.createDirAll dir
  let conn ← SQLite.open path (busyTimeoutMs := 5000)
  conn.exec "PRAGMA journal_mode = WAL"
  conn.exec "PRAGMA synchronous = FULL"
  conn.exec "PRAGMA foreign_keys = ON"
  return { conn, lock := ← Std.BaseMutex.new }

/-- Open and migrate. -/
def openMigrated (path : System.FilePath) : IO Db := do
  let db ← openFile path
  let _ ← db.migrate
  return db

end Db
end Agora.Server
