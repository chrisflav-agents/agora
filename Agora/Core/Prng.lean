/-!
# Pseudo-random numbers (docs/design.md §5.6)

xoshiro256** on `UInt64`, seeded from the world's 256-bit seed through SplitMix64: each of the
four 64-bit words of the seed is passed through one SplitMix64 step, so that a seed of zeros
still gives a valid (non-zero) state. The engine draws from the PRNG in its state; events carry
the drawn values, so replaying events never needs the PRNG.
-/

namespace Agora

structure Prng where
  s0 : UInt64
  s1 : UInt64
  s2 : UInt64
  s3 : UInt64
  deriving Repr, BEq, Inhabited

namespace Prng

/-- One SplitMix64 step: the next state and its output. -/
def splitMix64 (x : UInt64) : UInt64 × UInt64 :=
  let x := x + 0x9E3779B97F4A7C15
  let z := x
  let z := (z ^^^ (z >>> 30)) * 0xBF58476D1CE4E5B9
  let z := (z ^^^ (z >>> 27)) * 0x94D049BB133111EB
  (x, z ^^^ (z >>> 31))

/-- Seed from four 64-bit words. -/
def ofWords (w0 w1 w2 w3 : UInt64) : Prng :=
  { s0 := (splitMix64 w0).2, s1 := (splitMix64 w1).2,
    s2 := (splitMix64 w2).2, s3 := (splitMix64 w3).2 }

private def rotl (x : UInt64) (k : UInt64) : UInt64 := (x <<< k) ||| (x >>> (64 - k))

/-- xoshiro256**: the next 64-bit output and the advanced state. -/
def next (g : Prng) : UInt64 × Prng :=
  let result := rotl (g.s1 * 5) 7 * 9
  let t := g.s1 <<< 17
  let s2 := g.s2 ^^^ g.s0
  let s3 := g.s3 ^^^ g.s1
  let s1 := g.s1 ^^^ s2
  let s0 := g.s0 ^^^ s3
  let s2 := s2 ^^^ t
  let s3 := rotl s3 45
  (result, { s0, s1, s2, s3 })

/-- A uniform draw from `[0, n)` (`0` if `n = 0`), by rejection sampling so that it is exactly
uniform. `n` must be below `2⁶⁴`. -/
partial def below (g : Prng) (n : Nat) : Nat × Prng :=
  if n ≤ 1 then (0, g)
  else
    let range := 2 ^ 64
    let limit := range - range % n
    let rec loop (g : Prng) : Nat × Prng :=
      let (x, g') := g.next
      if x.toNat < limit then (x.toNat % n, g') else loop g'
    loop g

/-- A uniform draw from `[lo, hi]` (`lo` if `hi < lo`). -/
def range (g : Prng) (lo hi : Int) : Int × Prng :=
  if hi < lo then (lo, g)
  else
    let (x, g') := g.below (hi - lo + 1).toNat
    (lo + x, g')

/-- A uniformly random permutation of `xs` (Fisher–Yates, drawing from the last position). -/
def shuffle {α} (g : Prng) (xs : Array α) : Array α × Prng := Id.run do
  let mut a := xs
  let mut g := g
  let n := a.size
  for k in [0:n] do
    let i := n - 1 - k
    if i > 0 then
      let (j, g') := g.below (i + 1)
      g := g'
      a := a.swapIfInBounds i j
  return (a, g)

/-- Lower-case hexadecimal of a word, 16 digits. -/
def wordHex (w : UInt64) : String :=
  let digits := Nat.toDigits 16 w.toNat
  String.ofList (List.replicate (16 - digits.length) '0' ++ digits)

private def hexVal (c : Char) : Option Nat :=
  if '0' ≤ c && c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
  else none

/-- Parse lower-case hexadecimal into a natural number. -/
def parseHex (s : String) : Option Nat :=
  if s.isEmpty then none
  else s.toList.foldlM (fun acc c => (hexVal c).map (acc * 16 + ·)) 0

/-- The four words of a 64-hex-digit seed (§5.6, `config.seed`). -/
def seedWords (seed : String) : Option (UInt64 × UInt64 × UInt64 × UInt64) := do
  if seed.length != 64 then none
  let cs := seed.toList
  let w (i : Nat) : Option UInt64 :=
    (parseHex (String.ofList ((cs.drop (16 * i)).take 16))).map UInt64.ofNat
  return (← w 0, ← w 1, ← w 2, ← w 3)

/-- Seed the PRNG from a 64-hex-digit seed. -/
def ofSeed (seed : String) : Option Prng :=
  (seedWords seed).map fun (a, b, c, d) => ofWords a b c d

/-- The state as four hex words (for JSON). -/
def toHex (g : Prng) : Array String := #[wordHex g.s0, wordHex g.s1, wordHex g.s2, wordHex g.s3]

def ofHex (a : Array String) : Option Prng := do
  if a.size != 4 then none
  let w (i : Nat) : Option UInt64 := do
    let s := a[i]!
    if s.length != 16 then none
    return UInt64.ofNat (← parseHex s)
  return { s0 := ← w 0, s1 := ← w 1, s2 := ← w 2, s3 := ← w 3 }

end Prng
end Agora
