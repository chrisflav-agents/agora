import Agora.Server.Native
import Agora.Server.Crypto
import Std.Sync.Semaphore

/-!
# Password hashing (docs/design.md §2.1, §6.11)

Passwords are hashed with Argon2id (RFC 9106) with the parameters of §6.11 (64 MiB, 3 passes,
1 lane), a 16-byte random salt and a 32-byte tag, stored as a PHC string
`$argon2id$v=19$m=65536,t=3,p=1$<salt>$<hash>`. The implementation is OpenSSL's (≥ 3.2), from the
`libcrypto` that the Lean toolchain links into every executable: a maintained, vetted
implementation rather than one written for this project. Verification reads the parameters from
the stored string, so they can be raised later; `needsRehash` tells when a stored hash uses weaker
ones. Hashing takes 64 MiB and on the order of 100 ms, so at most `hashSlots` run at once and at
most `hashQueueMax` wait or run (`gate`): beyond that, `hash` and `verify` throw (`isBusy`) instead of
queueing, which the API answers with `503 unavailable`. The request pipeline runs the endpoints
that hash on dedicated threads, so a queue of logins never holds the threads that serve the rest of
the API; it checks the rate limits (§6.8) first, which bound how often each client gets to hash,
and starts at most `threadsMax` such threads at once (`takeThread`), answering `503` beyond.
-/

namespace Agora.Server.Password

structure Params where
  m : Nat := 65536
  t : Nat := 3
  p : Nat := 1
  deriving Repr, BEq, Inhabited

def defaultParams : Params := {}

/-- Passwords are 12–256 characters (§6.11). -/
def acceptable (pw : String) : Bool := 12 ≤ pw.length && pw.length ≤ 256

/-- How many Argon2id computations run at once. -/
def hashSlots : Nat := 2
/-- How many may wait or run in total; more are refused (`isBusy`). -/
def hashQueueMax : Nat := 16

deriving instance Nonempty for Std.Semaphore

/-- A bounded semaphore with a cap on its waiters. -/
structure Gate where
  sem : Std.Semaphore
  inUse : IO.Ref Nat
  cap : Nat
  deriving Nonempty

def Gate.new (slots cap : Nat) : BaseIO Gate :=
  return { sem := ← Std.Semaphore.new slots, inUse := ← IO.mkRef 0, cap }

/-- The message of the error that `Gate.run` throws when the gate is full. -/
def busyMessage : String := "password hashing is busy"

def isBusy (e : IO.Error) : Bool := toString e == busyMessage

/-- Run `act` with a permit of the gate; throws `busyMessage` at once if `cap` already wait or run. -/
def Gate.run (g : Gate) (act : IO α) : IO α := do
  let admitted ← g.inUse.modifyGet fun n => if n ≥ g.cap then (false, n) else (true, n + 1)
  unless admitted do throw (IO.userError busyMessage)
  try
    let permit ← g.sem.acquire
    let _ ← IO.wait permit.result?
    try act finally g.sem.release
  finally
    g.inUse.modify (· - 1)

initialize gate : Gate ← Gate.new hashSlots hashQueueMax

/-- How many requests that may hash run on their own threads: as many as the gate lets wait or
run, so that a flood of logins starts no more threads than it could use. -/
def threadsMax : Nat := hashQueueMax

initialize threads : IO.Ref Nat ← IO.mkRef 0

/-- Take a thread slot for a request that may hash, if one is free and the gate is not full. -/
def takeThread : BaseIO Bool := do
  if (← gate.inUse.get) ≥ gate.cap then return false
  threads.modifyGet fun n => if n ≥ threadsMax then (false, n) else (true, n + 1)

def releaseThread : BaseIO Unit := threads.modify (· - 1)

private def derive (pw : String) (salt : ByteArray) (ps : Params) : IO ByteArray :=
  gate.run (Native.argon2id pw.toUTF8 salt .empty .empty ps.t.toUInt32 ps.m.toUInt32 ps.p.toUInt32 32)

def encode (ps : Params) (salt tag : ByteArray) : String :=
  s!"$argon2id$v=19$m={ps.m},t={ps.t},p={ps.p}${Crypto.base64 salt}${Crypto.base64 tag}"

/-- Hash a password for storage. -/
def hash (pw : String) (ps : Params := defaultParams) : IO String := do
  let salt ← IO.getRandomBytes 16
  return encode ps salt (← derive pw salt ps)

/-- The parameters, salt and tag of a stored hash. -/
def decode (stored : String) : Option (Params × ByteArray × ByteArray) := do
  let parts := stored.splitOn "$"
  -- "", argon2id, v=19, m=…,t=…,p=…, salt, hash
  guard (parts.length == 6 && parts[0]! == "" && parts[1]! == "argon2id" && parts[2]! == "v=19")
  let kv := (parts[3]!.splitOn ",").map fun s => match s.splitOn "=" with
    | [k, v] => (k, v.toNat?)
    | _ => ("", none)
  let get (k : String) : Option Nat := (kv.find? (·.1 == k)).bind (·.2)
  let ps : Params := { m := ← get "m", t := ← get "t", p := ← get "p" }
  -- bounds, so that a corrupted row cannot make the server allocate without limit
  guard (8 ≤ ps.m && ps.m ≤ 1048576 && 1 ≤ ps.t && ps.t ≤ 16 && 1 ≤ ps.p && ps.p ≤ 16)
  let salt ← Crypto.unbase64 parts[4]!
  let tag ← Crypto.unbase64 parts[5]!
  guard (salt.size ≥ 8 && 16 ≤ tag.size && tag.size ≤ 64)
  return (ps, salt, tag)

/-- Whether `pw` matches the stored hash (constant-time comparison of the tags). -/
def verify (pw stored : String) : IO Bool := do
  let some (ps, salt, tag) := decode stored | return false
  let out ← gate.run (Native.argon2id pw.toUTF8 salt .empty .empty ps.t.toUInt32 ps.m.toUInt32 ps.p.toUInt32 tag.size.toUInt32)
  return Native.ctEqual out tag

/-- Whether a stored hash uses other parameters than the current ones. -/
def needsRehash (stored : String) : Bool :=
  match decode stored with
  | some (ps, _, _) => ps != defaultParams
  | none => true

/-- A hash of a random password, verified against when the handle is unknown, so that a login
takes as long for an unknown handle as for a wrong password (§6.2.2). -/
initialize dummyHash : IO.Ref (Option String) ← IO.mkRef none

def dummy : IO String := do
  match ← dummyHash.get with
  | some h => return h
  | none =>
    let h ← hash (Crypto.toHex (← IO.getRandomBytes 16))
    dummyHash.set (some h)
    return h

/-- Argon2id against the test vector of RFC 9106 §5.3: run once when the server starts, so that a
`libcrypto` whose ABI differs from the prototypes declared in `c/agora_native.c` stops the server
instead of producing wrong hashes. -/
def selfCheck : IO Unit := do
  let rep (n : Nat) (b : UInt8) : ByteArray := ByteArray.mk (Array.replicate n b)
  let out ← Native.argon2id (rep 32 1) (rep 16 2) (rep 8 3) (rep 12 4) 3 32 4 32
  unless Crypto.toHex out == "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659" do
    throw (IO.userError "Argon2id self-check failed: libcrypto does not compute the RFC 9106 test vector")

end Agora.Server.Password
