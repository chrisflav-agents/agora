import Agora.Server.Native
import Agora.Server.Crypto
import Std.Sync.Mutex

/-!
# Password hashing (docs/design.md §2.1, §6.11)

Passwords are hashed with Argon2id (RFC 9106) with the parameters of §6.11 (64 MiB, 3 passes,
1 lane), a 16-byte random salt and a 32-byte tag, stored as a PHC string
`$argon2id$v=19$m=65536,t=3,p=1$<salt>$<hash>`. The implementation is OpenSSL's (≥ 3.2), from the
`libcrypto` that the Lean toolchain links into every executable: a maintained, vetted
implementation rather than one written for this project. Verification reads the parameters from
the stored string, so they can be raised later; `needsRehash` tells when a stored hash uses weaker
ones. Hashing takes 64 MiB and on the order of 100 ms, so at most one runs at a time
(`hashLock`); the login rate limits (§6.8) bound how often that happens.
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

initialize hashLock : Std.BaseMutex ← Std.BaseMutex.new

private def derive (pw : String) (salt : ByteArray) (ps : Params) : IO ByteArray := do
  hashLock.lock
  try Native.argon2id pw.toUTF8 salt .empty .empty ps.t.toUInt32 ps.m.toUInt32 ps.p.toUInt32 32
  finally hashLock.unlock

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
  hashLock.lock
  let out ← try Native.argon2id pw.toUTF8 salt .empty .empty ps.t.toUInt32 ps.m.toUInt32 ps.p.toUInt32 tag.size.toUInt32
    finally hashLock.unlock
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

end Agora.Server.Password
