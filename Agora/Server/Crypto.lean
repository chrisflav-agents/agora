/-!
# Hashing and random identifiers (docs/design.md §6.2.3, §6.11)

SHA-256 over `ByteArray` (adapted from chrisflav/taxis, Apache-2.0), used to store agent tokens
hashed; lower-case base32 for token ids, secrets and sandbox ids, from the operating system's random
source; constant-time comparison of secrets.
-/

namespace Agora.Server.Crypto

private def rotr (x : UInt32) (n : UInt32) : UInt32 := (x >>> n) ||| (x <<< (32 - n))

private def kConsts : Array UInt32 := #[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

/-- Pad a message per the SHA-256 spec: a `0x80` byte, zero padding to 56 mod 64, then the
    64-bit big-endian bit length. -/
private def pad (msg : ByteArray) : ByteArray := Id.run do
  let bitLen : UInt64 := (UInt64.ofNat msg.size) * 8
  let mut out := msg.push 0x80
  while out.size % 64 != 56 do
    out := out.push 0
  for i in [0:8] do
    let shift : UInt64 := UInt64.ofNat ((7 - i) * 8)
    out := out.push (UInt8.ofNat ((bitLen >>> shift).toNat % 256))
  return out

/-- Compute the SHA-256 digest of `msg` as a 32-byte `ByteArray`. -/
def sha256 (msg : ByteArray) : ByteArray := Id.run do
  let data := pad msg
  let mut h : Array UInt32 :=
    #[0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
  let nchunks := data.size / 64
  for c in [0:nchunks] do
    let base := c * 64
    let mut w : Array UInt32 := Array.replicate 64 0
    for i in [0:16] do
      let b0 := data[base + i*4]!.toUInt32
      let b1 := data[base + i*4 + 1]!.toUInt32
      let b2 := data[base + i*4 + 2]!.toUInt32
      let b3 := data[base + i*4 + 3]!.toUInt32
      w := w.setIfInBounds i ((b0 <<< 24) ||| (b1 <<< 16) ||| (b2 <<< 8) ||| b3)
    for i in [16:64] do
      let w15 := w[i - 15]!
      let w2 := w[i - 2]!
      let s0 := (rotr w15 7) ^^^ (rotr w15 18) ^^^ (w15 >>> 3)
      let s1 := (rotr w2 17) ^^^ (rotr w2 19) ^^^ (w2 >>> 10)
      w := w.setIfInBounds i (w[i - 16]! + s0 + w[i - 7]! + s1)
    let mut a := h[0]!
    let mut b := h[1]!
    let mut cc := h[2]!
    let mut d := h[3]!
    let mut e := h[4]!
    let mut f := h[5]!
    let mut g := h[6]!
    let mut hh := h[7]!
    for i in [0:64] do
      let s1 := (rotr e 6) ^^^ (rotr e 11) ^^^ (rotr e 25)
      let ch := (e &&& f) ^^^ ((~~~e) &&& g)
      let temp1 := hh + s1 + ch + kConsts[i]! + w[i]!
      let s0 := (rotr a 2) ^^^ (rotr a 13) ^^^ (rotr a 22)
      let maj := (a &&& b) ^^^ (a &&& cc) ^^^ (b &&& cc)
      let temp2 := s0 + maj
      hh := g; g := f; f := e; e := d + temp1; d := cc; cc := b; b := a; a := temp1 + temp2
    h := #[h[0]! + a, h[1]! + b, h[2]! + cc, h[3]! + d,
           h[4]! + e, h[5]! + f, h[6]! + g, h[7]! + hh]
  let mut out := ByteArray.empty
  for x in h do
    out := out.push (UInt8.ofNat ((x >>> 24).toNat % 256))
    out := out.push (UInt8.ofNat ((x >>> 16).toNat % 256))
    out := out.push (UInt8.ofNat ((x >>> 8).toNat % 256))
    out := out.push (UInt8.ofNat (x.toNat % 256))
  return out

private def hexChars : Array Char := "0123456789abcdef".toList.toArray

/-- Lowercase hex encoding of a byte array. -/
def toHex (bytes : ByteArray) : String := Id.run do
  let mut s := ""
  for b in bytes do
    s := (s.push hexChars[b.toNat >>> 4]!).push hexChars[b.toNat &&& 0xf]!
  return s

/-- Hex-encoded SHA-256 digest of a string (UTF-8). -/
def sha256Hex (s : String) : String := toHex (sha256 s.toUTF8)

/-- Lower-case RFC 4648 base32 alphabet (`a–z`, `2–7`). -/
def base32Alphabet : Array Char := "abcdefghijklmnopqrstuvwxyz234567".toList.toArray

/-- `n` characters of lower-case base32 from the operating system's random source (5 bits each). -/
def randomBase32 (n : Nat) : IO String := do
  let bytes ← IO.getRandomBytes n.toUSize
  return String.ofList (bytes.toList.map fun b => base32Alphabet[(b % 32).toNat]!)

/-- `n` characters of `[a-z0-9]` (ids of the identity tables). -/
def randomAlnum (n : Nat) : IO String := do
  let alphabet := "abcdefghijklmnopqrstuvwxyz0123456789".toList.toArray
  let bytes ← IO.getRandomBytes (2 * n).toUSize
  let mut out := ""
  for i in [0:n] do
    let v := bytes[2 * i]!.toNat * 256 + bytes[2 * i + 1]!.toNat
    out := out.push alphabet[v % 36]!
  return out

/-- Compare two strings in time that depends only on their lengths. -/
def constEq (a b : String) : Bool :=
  let xs := a.toUTF8
  let ys := b.toUTF8
  if xs.size != ys.size then false
  else Id.run do
    let mut acc : UInt8 := 0
    for i in [0:xs.size] do
      acc := acc ||| (xs[i]! ^^^ ys[i]!)
    return acc == 0

/-! ## Base64 (RFC 4648): standard for password hashes, URL-safe for JWS and PKCE -/

private def b64Std : Array Char := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toList.toArray
private def b64Url : Array Char := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".toList.toArray

private def b64Encode (alpha : Array Char) (bytes : ByteArray) : String := Id.run do
  let mut out := ""
  let n := bytes.size
  let mut i := 0
  while i < n do
    let b0 := bytes[i]!.toNat
    let b1 := if i + 1 < n then bytes[i + 1]!.toNat else 0
    let b2 := if i + 2 < n then bytes[i + 2]!.toNat else 0
    let v := b0 * 65536 + b1 * 256 + b2
    out := out.push alpha[v / 262144 % 64]!
    out := out.push alpha[v / 4096 % 64]!
    if i + 1 < n then out := out.push alpha[v / 64 % 64]!
    if i + 2 < n then out := out.push alpha[v % 64]!
    i := i + 3
  return out

private def b64Decode (alpha : Array Char) (s : String) : Option ByteArray := Id.run do
  let cs := (s.toList.reverse.dropWhile (· == '=')).reverse
  let mut out := ByteArray.empty
  let mut acc := 0
  let mut bits := 0
  for c in cs do
    let some v := alpha.idxOf? c | return none
    acc := (acc * 64 + v) % 16777216
    bits := bits + 6
    if bits ≥ 8 then
      bits := bits - 8
      out := out.push (UInt8.ofNat (acc / 2 ^ bits % 256))
  -- leftover bits must be zero padding of fewer than 6 bits (canonical encoding)
  if bits ≥ 6 || acc % 2 ^ bits != 0 then return none
  return some out

/-- Standard base64 without padding (as in PHC strings). -/
def base64 (bytes : ByteArray) : String := b64Encode b64Std bytes
def unbase64 (s : String) : Option ByteArray := b64Decode b64Std s
/-- Standard base64 with `=` padding (HTTP Basic authentication). -/
def base64Padded (bytes : ByteArray) : String :=
  let s := base64 bytes
  s ++ String.ofList (List.replicate ((4 - s.length % 4) % 4) '=')
/-- URL-safe base64 without padding (JWS, PKCE). -/
def base64url (bytes : ByteArray) : String := b64Encode b64Url bytes
def unbase64url (s : String) : Option ByteArray := b64Decode b64Url s

end Agora.Server.Crypto
