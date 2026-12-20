import Agora.Core.Units
import Agora.Core.Ids
import Agora.Core.Prng

/-!
# Call auctions: clearing price (§4.4) and allocation (§4.5)

Pure functions on a list of buy and sell orders. `clearingPrice` evaluates the definition of
§4.4 on the segments between breakpoints; `clearingPriceBrute` evaluates it on every candidate
price, and the tests compare the two.
-/

namespace Agora.Auction

/-- What an auction needs of an order: its id, limit and remaining quantity. -/
structure AOrder where
  id : OrderId
  limit : Nat
  qty : Nat
  deriving Repr, BEq, Inhabited

/-- Executable demand `D(p)`. -/
def demand (buys : Array AOrder) (p : Nat) : Nat :=
  buys.foldl (fun acc b => if b.limit ≥ p then acc + b.qty else acc) 0

/-- Executable supply `Σ(p)`. -/
def supply (sells : Array AOrder) (p : Nat) : Nat :=
  sells.foldl (fun acc s => if s.limit ≤ p then acc + s.qty else acc) 0

structure Clearing where
  price : Nat
  volume : Nat
  deriving Repr, BEq, Inhabited

/-- The candidate range for an opening auction (no band): the lowest and highest limit. -/
def openingBand (buys sells : Array AOrder) : Option Band :=
  let ls := (buys ++ sells).map (·.limit)
  match ls.min?, ls.max? with
  | some lo, some hi => some { lo, hi }
  | _, _ => none

/-- The valid prices of a band, normalised: `[roundUp lo, roundDown hi]` within `[1, maxPrice]`. -/
def normBand (b : Band) : Band := { lo := roundUp (max b.lo 1), hi := roundDown (min b.hi maxPrice) }

/-- A run of consecutive candidate prices `[lo, hi]` on which `D` and `Σ` are constant. -/
structure Segment where
  lo : Nat
  hi : Nat
  volume : Nat
  surplus : Int
  deriving Repr, BEq, Inhabited

private def absI (x : Int) : Nat := x.natAbs

/-- Of two prices, the one closer to `ref`; of two equally close, the higher one (§4.4 step 4). -/
def better (ref a b : Nat) : Nat :=
  let da := absI ((a : Int) - ref)
  let db := absI ((b : Int) - ref)
  if da < db then a else if db < da then b else max a b

/-- The price of a segment closest to `ref` (clamped into the segment, which changes nothing for
a valid `ref`). -/
def closestIn (ref : Nat) (s : Segment) : Nat :=
  if ref ≤ s.lo then s.lo
  else if ref ≥ s.hi then s.hi
  else max s.lo (min s.hi (better ref (roundDown ref) (roundUp ref)))

/-- Steps 1–4 of §4.4 over segments (a single price is a segment with `lo = hi`). -/
def choose (segs : Array Segment) (ref : Nat) : Option Clearing :=
  let maxV := segs.foldl (fun m s => max m s.volume) 0
  if maxV = 0 then none else
  let p1 := segs.toList.filter (·.volume == maxV)
  match p1 with
  | [] => none
  | s1 :: _ =>
    let minU := p1.foldl (fun m s => min m (absI s.surplus)) (absI s1.surplus)
    match p1.filter (fun s => absI s.surplus == minU) with
    | [] => none
    | s0 :: rest =>
      if (s0 :: rest).all (·.surplus > 0) then
        some { price := rest.foldl (fun m s => max m s.hi) s0.hi, volume := maxV }
      else if (s0 :: rest).all (·.surplus < 0) then
        some { price := rest.foldl (fun m s => min m s.lo) s0.lo, volume := maxV }
      else
        -- step 4: the price closest to `ref`; of two equally close, the higher one
        some { price := rest.foldl (fun m s => better ref m (closestIn ref s)) (closestIn ref s0),
               volume := maxV }

/-- All valid prices in a normalised band (for the brute-force reference). -/
def candidates (b : Band) : Array Nat := Id.run do
  let b := normBand b
  let mut out := #[]
  let mut p := b.lo
  for _ in [0:maxPrice] do
    if p > b.hi then break
    out := out.push p
    if p ≥ maxPrice then break
    p := nextPrice p
  return out

/-- §4.4 by definition: every candidate price is evaluated. -/
def clearingPriceBrute (buys sells : Array AOrder) (band : Band) (ref : Nat) : Option Clearing :=
  let segs := (candidates band).map fun p =>
    let d := demand buys p
    let s := supply sells p
    { lo := p, hi := p, volume := min d s, surplus := (d : Int) - s : Segment }
  choose segs ref

/-- One segment starting at `lo` and ending at `hi`, clamped into the band (which changes nothing
for the starts `segments` computes). -/
def mkSeg (b : Band) (buys sells : Array AOrder) (lo hi : Nat) : Segment :=
  let lo := min (max lo b.lo) b.hi
  let hi := max lo (min hi b.hi)
  let d := demand buys lo
  let s := supply sells lo
  { lo, hi, volume := min d s, surplus := (d : Int) - s }

/-- Segments from sorted, distinct start prices: each ends right before the next start. -/
def mkSegs (b : Band) (buys sells : Array AOrder) : List Nat → List Segment
  | [] => []
  | [lo] => [mkSeg b buys sells lo b.hi]
  | lo :: next :: rest => mkSeg b buys sells lo (prevPrice next) :: mkSegs b buys sells (next :: rest)

/-- The segments of the candidate range between breakpoints: `Σ` changes at sell limits, `D`
right after buy limits. -/
def segments (buys sells : Array AOrder) (band : Band) : Array Segment :=
  let b := normBand band
  if b.lo > b.hi then #[] else
  let starts :=
    #[b.lo] ++ (sells.filter (fun s => b.lo < s.limit && s.limit ≤ b.hi)).map (·.limit) ++
      (buys.filter (fun x => b.lo ≤ x.limit && x.limit < b.hi)).map (fun x => nextPrice x.limit)
  let starts := (starts.qsort (· < ·)).toList.eraseDups
  (mkSegs b buys sells starts).toArray

/-- §4.4, evaluated on segments. Equal to `clearingPriceBrute` (tested on random books). -/
def clearingPrice (buys sells : Array AOrder) (band : Band) (ref : Nat) : Option Clearing :=
  choose (segments buys sells band) ref

/-- The curves `D(p)`, `Σ(p)` at the breakpoints (§4.9): every distinct limit price in the band
and the band's ends. -/
def curve (buys sells : Array AOrder) (band : Band) : Array (Nat × Nat × Nat) :=
  let b := normBand band
  if b.lo > b.hi then #[] else
  let ps := #[b.lo, b.hi] ++ ((buys ++ sells).map (·.limit)).filter (fun p => b.lo ≤ p && p ≤ b.hi)
  let ps := (ps.qsort (· < ·)).toList.eraseDups.toArray
  ps.map fun p => (p, demand buys p, supply sells p)

/-! ## Allocation (§4.5) -/

/-- One order during allocation: quantity `q`, allocation so far `a`, and whether it is one of the
orders that get a leftover share at the marginal level. -/
structure Item where
  id : OrderId
  q : Nat
  a : Nat
  bonus : Bool := false
  deriving Repr, BEq, Inhabited

def sumA (xs : List Item) : Nat := (xs.map (·.a)).sum
def sumQ (xs : List Item) : Nat := (xs.map (·.q)).sum

/-- Cap the allocations so that they sum to at most `budget` (a no-op for the allocations
`baseAllocation` computes; it makes `finalize` exact without that fact). -/
def clip : Nat → List Item → List Item
  | _, [] => []
  | budget, x :: xs =>
    let a := min x.a budget
    { x with a } :: clip (budget - a) xs

/-- Give one more share to each of up to `k` orders marked `bonus` that have room. -/
def giveBonus : Nat → List Item → List Item
  | 0, xs => xs
  | _, [] => []
  | k + 1, x :: xs =>
    if x.bonus && x.a < x.q then { x with a := x.a + 1 } :: giveBonus k xs
    else x :: giveBonus (k + 1) xs

/-- Give `k` more shares to the orders in list order, as many as each has room for. Never adds
anything to allocations from `baseAllocation` and `giveBonus` (they already sum to `V`); it
makes exactness provable without the pro-rata arithmetic. Because it would also hide a wrong
pro-rata step, `greedyTopUp` measures it and `Invariants.checkStep` requires it to be zero. -/
def fillGreedy : Nat → List Item → List Item
  | _, [] => []
  | k, x :: xs =>
    let t := min k (x.q - x.a)
    { x with a := x.a + t } :: fillGreedy (k - t) xs

/-- The last steps of an allocation of `v` shares. -/
def finalize (v : Nat) (xs : List Item) : List Item :=
  let xs := clip v xs
  let xs := giveBonus (v - sumA xs) xs
  fillGreedy (v - sumA xs) xs

/-- Steps 1–4 of §4.5 without the leftover shares: complete levels are filled, the marginal level
gets `⌊qᵢ · R / Q⌋`, later levels nothing. Returns the items, `R` and the marginal level's items
with their remainders `(qᵢ · R) mod Q`. -/
def baseAllocation (levels : List (List AOrder)) (v : Nat) :
    List Item × Option (Nat × List (AOrder × Nat)) :=
  go levels v
where
  go : List (List AOrder) → Nat → List Item × Option (Nat × List (AOrder × Nat))
    | [], _ => ([], none)
    | lvl :: rest, r =>
      let total := (lvl.map (·.qty)).sum
      if total ≤ r then
        let (xs, m) := go rest (r - total)
        (lvl.map (fun o => { id := o.id, q := o.qty, a := o.qty }) ++ xs, m)
      else if r = 0 then
        ((lvl ++ rest.flatten).map (fun o => { id := o.id, q := o.qty, a := 0 }), none)
      else
        let items := lvl.map (fun o => { id := o.id, q := o.qty, a := o.qty * r / total : Item })
        let rems := lvl.map (fun o => (o, o.qty * r % total))
        (items ++ rest.flatten.map (fun o => { id := o.id, q := o.qty, a := 0 }), some (r, rems))

/-- Group adjacent orders with equal limits. -/
def groupByLimit : List AOrder → List (List AOrder)
  | [] => []
  | x :: xs =>
    match groupByLimit xs with
    | g :: rest => if (g.head?.map (·.limit)) == some x.limit then (x :: g) :: rest else [x] :: g :: rest
    | [] => [[x]]

/-- Group orders into price levels, most aggressive first; orders within a level by id. -/
def levels (isBuy : Bool) (orders : Array AOrder) : List (List AOrder) :=
  let sorted := orders.toList.mergeSort fun a b =>
    if a.limit != b.limit then (if isBuy then a.limit > b.limit else a.limit < b.limit)
    else a.id ≤ b.id
  groupByLimit sorted

/-- Which orders of the marginal level get one of the `k` leftover shares: the largest
remainders; ties at the cut are broken by a permutation drawn from the PRNG (§4.5). -/
def pickLeftover (k : Nat) (rems : List (AOrder × Nat)) (g : Prng) : List OrderId × Prng :=
  if k = 0 then ([], g) else
  let sorted := (rems.toArray.qsort fun a b =>
    if a.2 != b.2 then a.2 > b.2 else a.1.id < b.1.id).toList
  let cut := (sorted[k - 1]?.map (·.2)).getD 0
  let above := sorted.filter (·.2 > cut)
  let tied := sorted.filter (·.2 == cut)
  let need := k - above.length
  if need ≥ tied.length then ((above ++ tied).map (·.1.id), g)
  else
    let (perm, g') := g.shuffle tied.toArray
    ((above ++ (perm.toList.take need)).map (·.1.id), g')

/-- Allocate `v` shares to one side's executable orders (§4.5). The result lists every
executable order with its allocation. -/
def allocate (isBuy : Bool) (executable : Array AOrder) (v : Nat) (g : Prng) :
    List Item × Prng :=
  let (base, marginal) := baseAllocation (levels isBuy executable) v
  match marginal with
  | none => (finalize v base, g)
  | some (r, rems) =>
    let total := (rems.map (·.1.qty)).sum
    let k := r - (rems.map (fun (o, _) => o.qty * r / total)).sum
    let (winners, g') := pickLeftover k rems g
    let base := base.map fun x => { x with bonus := winners.contains x.id }
    (finalize v base, g')

/-- How many shares `fillGreedy` adds in `allocate` (no PRNG needed: the leftover shares go to
exactly `k` orders of the marginal level, all of which have room). Zero whenever the pro-rata
steps are right; `Invariants.checkStep` flags anything else, because `allocate_spec` alone would
not notice it. -/
def greedyTopUp (isBuy : Bool) (executable : Array AOrder) (v : Nat) : Nat :=
  let (base, marginal) := baseAllocation (levels isBuy executable) v
  let bonus := match marginal with
    | none => 0
    | some (r, rems) =>
      let total := (rems.map (·.1.qty)).sum
      min (r - (rems.map (fun (o, _) => o.qty * r / total)).sum) rems.length
  v - (sumA (clip v base) + bonus)

/-- The executable orders of a side at `p`. -/
def executable (isBuy : Bool) (orders : Array AOrder) (p : Nat) : Array AOrder :=
  orders.filter fun o => if isBuy then o.limit ≥ p else o.limit ≤ p

end Agora.Auction
