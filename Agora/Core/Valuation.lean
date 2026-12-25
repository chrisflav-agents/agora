import Std.Data.TreeSet
import Agora.Core.Bonds

/-!
# Valuation, score and leaderboard (docs/design.md §3.4, §3.5)

`Valuation.compute` is one pass over the holders, as §3.4.2 describes: new marks from the
executions of the trailing window (§3.4.1), the valuation price
`v X = max(floor X, min(mark X, max(markPrev X, BVPS_prev X), cap X))` with the floor
`maxMarkdownBps` below and the cap `maxMarkupBps` above `BVPS_prev X`,
every holder's NAV, every AG's BVPS and score, then the leaderboard, the owner table and the house
table. It reads the state only; the engine records the result in a `ValuationComputed` event.

Positions enter the NAV as signed products (`(p : Int) · v`), through `Holder.holdingsValue`
alone, so that position kinds added later (short positions, derivatives) need one more case there
and nothing else.
-/

namespace Agora

open Std

namespace Valuation

/-- The mark price of AG `c` at world time `t` if the trailing window sets it by volume
(§3.4.1): the VWAP of the executions in the trailing `markWindowSeconds`, rounded down, if their
volume reaches `⌈outstanding · markMinVolumeBps / 10 000⌉` (and is not zero); `none` otherwise. The
executions are already ex-dividend adjusted (§3.6.1). -/
def markSetOf (s : WorldState) (c : Company) (t : Time) : Option Nat :=
  match s.instrument? c.symbol with
  | none => none
  | some inst =>
    let w : Int := s.config.rules.markWindowSeconds * 1000
    let (q, pq) := inst.executions.foldl (init := (0, 0)) fun (q, pq) e =>
      if e.time ≥ t - w && e.time ≤ t then (q + e.qty, pq + e.price * e.qty) else (q, pq)
    let need := ceilDiv (s.outstanding c.symbol * s.config.rules.markMinVolumeBps) 10000
    if q > 0 && q ≥ need then some (pq / q) else none

/-- The mark price of AG `c` at world time `t` (§3.4.1): the mark set by volume (`markSetOf`), the
stored mark otherwise (a stale mark, also ex-dividend adjusted). -/
def markOf (s : WorldState) (c : Company) (t : Time) : Nat :=
  (markSetOf s c t).getD c.mark

/-- The mark an hour ago as it counts above book value (§3.4.2): the mark of the last valuation
point before `t` (strictly) if volume set it in that point's window, and `0` if the mark of that
point was stale or there is none. `0` counts as the previous book value, since `v` uses
`max(markPrev, BVPS_prev)`. -/
def markBefore (history : Array (Time × Nat × Bool)) (t : Time) : Nat :=
  match (history.filter (·.1 < t)).back? with
  | some (_, x, true) => x
  | _ => 0

/-- The mark history after a valuation point at `t` with mark `m`, set by volume or not: the point
appended, and the points before `t − w` dropped except for the last of them. -/
def pushMark (history : Array (Time × Nat × Bool)) (t : Time) (m : Nat) (set : Bool) (w : Int) :
    Array (Time × Nat × Bool) :=
  let h := history.push (t, m, set)
  let old := (h.filter (·.1 < t - w)).size
  if old ≤ 1 then h else h.extract (old - 1) h.size

/-- The mark an hour ago of AG `c` for a valuation point at `t` (§3.4.2). If volume sets the mark
at `t`, it is `markBefore` of the history at `t − markWindowSeconds`: the window of that earlier
point ends before the window of the mark at `t` starts, so both windows must have been traded. If
the mark at `t` is stale, the one of the last valuation point is kept, which was taken when volume
last set the mark: a stale mark counts above book only as far as it did when it was set. -/
def markPrevOf (s : WorldState) (c : Company) (t : Time) : Nat :=
  match markSetOf s c t with
  | some _ => markBefore c.markHistory (t - s.config.rules.markWindowSeconds * 1000)
  | none => c.markPrev

/-- The markdown floor (§3.4.2): `⌊BVPS_prev · (10 000 − maxMarkdownBps) / 10 000⌋`, the lowest
valuation price of a share whose issuer had the book value `b` at the previous valuation point. -/
def markdownFloor (maxMarkdownBps : Nat) (b : Nat) : Nat :=
  b * (10000 - min 10000 maxMarkdownBps) / 10000

/-- The markup cap (§3.4.2): `⌊BVPS_prev · (10 000 + maxMarkupBps) / 10 000⌋`, the highest
valuation price of a share whose issuer had the book value `b` at the previous valuation point. -/
def markupCap (maxMarkupBps : Nat) (b : Nat) : Nat :=
  b * (10000 + maxMarkupBps) / 10000

/-- The valuation price (§3.4.2): the mark, of which the part above the previous book value counts
only as far as the mark an hour ago (`markPrev`, `markPrevOf`) also reached it, clamped between the
floor `maxMarkdownBps` below and the cap `maxMarkupBps` above the previous book value,
`v X = max(floor X, min(mark X, max(markPrev X, BVPS_prev X), cap X))`. `markPrev` counts only if
volume set the mark both in its window and in the window of the current mark, which do not
overlap; otherwise it is `0`, and `v X ≤ max(floor X, BVPS_prev X)`. So a mark above book counts
only after two windows with enough volume, and never more than `maxMarkupBps` above book. With `maxMarkupBps = 0`
this is the rule of rules version 2 and before, `min(BVPS_prev X, max(mark X, floor X))`. -/
def valuationPrice (maxMarkdownBps maxMarkupBps : Nat) (mark markPrev : Nat) (bvpsPrev : Int) : Nat :=
  let b := bvpsPrev.toNat
  max (markdownFloor maxMarkdownBps b) (min (min mark (max markPrev b)) (markupCap maxMarkupBps b))

/-- `⌊(BVPS + cumulativeDividendsPerShare) · 10 000 / P₀⌋` in bps (§3.5). -/
def score (bvps : Int) (cumDividendsPerShare : Nat) (initialPrice : Nat) : Int :=
  if initialPrice = 0 then 0 else (bvps + cumDividendsPerShare) * 10000 / initialPrice

/-- Whether entry `a` is listed before `b`: score, then NAV, descending; then symbol, which is
display order only (§3.5). -/
def before (a b : LeaderboardEntry) : Bool :=
  a.score > b.score || (a.score == b.score && (a.nav > b.nav || (a.nav == b.nav && a.symbol < b.symbol)))

/-- Standard competition ranking (1, 2, 2, 4) of a sorted array by a key: equal keys share the
rank of the first of them. -/
def competitionRanks {α β} [Inhabited α] [BEq β] (xs : Array α) (key : α → β) : Array Nat := Id.run do
  let mut out : Array Nat := #[]
  for i in [0:xs.size] do
    let r := match xs[i - 1]?, out.back? with
      | some p, some rp => if i > 0 && key p == key xs[i]! then rp else i + 1
      | _, _ => i + 1
    out := out.push r
  return out

/-- The leaderboard (§3.5): the AGs that are `active` and not disqualified, ranked by score and
NAV with shared ranks, followed by the liquidated and disqualified ones, unranked. -/
def rankEntries (entries : Array LeaderboardEntry) : Array LeaderboardEntry :=
  let isRanked (e : LeaderboardEntry) := e.status == .active && !e.disqualified
  let ranked := (entries.filter isRanked).qsort before
  let ranks := competitionRanks ranked fun e => (e.score, e.nav)
  let ranked := ranked.mapIdx fun i e => { e with rank := some ranks[i]! }
  let unranked := (entries.filter (!isRanked ·)).qsort before |>.map ({ · with rank := none })
  ranked ++ unranked

/-- The owner leaderboard (§3.5): each owner's best-ranked AG, in leaderboard order; owners whose
best AGs are equal in score and NAV share a rank. -/
def ownerTable (board : Array LeaderboardEntry) : Array OwnerEntry := Id.run do
  let mut seen : TreeSet OwnerId := {}
  let mut best : Array LeaderboardEntry := #[]
  for e in board do
    if e.rank.isSome && !seen.contains e.ownerId then
      seen := seen.insert e.ownerId
      best := best.push e
  let ranks := competitionRanks best fun e => (e.score, e.nav)
  return best.mapIdx fun i e =>
    { rank := ranks[i]!, ownerId := e.ownerId, symbol := e.symbol, score := e.score }

/-- Holders with at least 3 % of an AG's issued shares, other than the AG itself (§3.12), by
symbol; in ascending holder id. -/
def holdingsNotices (s : WorldState) : TreeMap Symbol (Array HoldingsNotice) := Id.run do
  let mut out : TreeMap Symbol (Array HoldingsNotice) := {}
  for (hid, h) in s.holders do
    for (sym, p) in h.positions do
      if sym == hid then continue
      let issued := s.issued sym
      if issued > 0 && p * 10000 ≥ issued * 300 then
        let n : HoldingsNotice := { holder := hid, holderKind := h.kind, quantity := p,
                                    shareBps := p * 10000 / issued }
        out := out.insert sym ((out.getD sym #[]).push n)
  return out

end Valuation

/-- The valuation price under the world's rules (§3.4.2), from the mark, the mark an hour ago and
the previous book value. -/
def RulesConfig.valuationPrice (r : RulesConfig) (mark markPrev : Nat) (bvpsPrev : Int) : Nat :=
  Valuation.valuationPrice r.maxMarkdownBps r.maxMarkupBps mark markPrev bvpsPrev

namespace Holder

/-- The value of a holder's shares of other AGs, each at its valuation price; treasury shares
count 0 (§3.4.2). -/
def holdingsValue (h : Holder) (price : Symbol → Nat) : Int :=
  h.positions.foldl (init := (0 : Int)) fun (acc : Int) (sym : Symbol) (p : Nat) =>
    if sym == h.id then acc else acc + Int.ofNat p * Int.ofNat (price sym)

/-- `NAV h = cash + Σ bond values + Σ_{X ≠ h} position h X · v X` (§3.4.2). -/
def navAt (h : Holder) (dayMs : Int) (t : Time) (price : Symbol → Nat) : Int :=
  h.cash + h.bondsValue dayMs t + h.holdingsValue price

end Holder

namespace Valuation

/-- The valuation prices of the listed AGs at `t`, from the new marks (§3.4.2). -/
def prices (s : WorldState) (t : Time) : TreeMap Symbol Nat :=
  s.companies.foldl (init := {}) fun m sym c =>
    if c.status == .active then
      m.insert sym (s.config.rules.valuationPrice (markOf s c t) (markPrevOf s c t) c.bvpsPrev)
    else m

/-- A valuation point at world time `t` (§3.4): one pass over the holders with the previous
BVPS, then the leaderboard. Liquidated AGs keep the figures of their last valuation point. -/
def compute (s : WorldState) (t : Time) (final : Bool) : Valuation := Id.run do
  let d := s.config.dayMs
  let vs := prices s t
  let price (sym : Symbol) : Nat := vs.getD sym 0
  let ns := holdingsNotices s
  let mut companies : Array CompanyValuation := #[]
  let mut entries : Array LeaderboardEntry := #[]
  for (sym, c) in s.companies do
    let cv : CompanyValuation ←
      if c.status == .active then
        let nav := (s.holder sym).navAt d t price
        let out := s.outstanding sym
        let bvps : Int := if out = 0 then 0 else nav / out
        pure { symbol := sym, mark := markOf s c t, markSet := (markSetOf s c t).isSome,
               markPrev := markPrevOf s c t, bvps, nav,
               score := score bvps c.cumDividendsPerShare c.initialPrice, outstanding := out,
               notices := ns.getD sym #[] }
      else
        pure { symbol := sym, mark := c.mark, markPrev := c.markPrev, bvps := c.bvpsPrev, nav := c.nav, score := c.score,
               outstanding := 0 }
    companies := companies.push cv
    entries := entries.push
      { rank := none, symbol := sym, agentId := c.agentId, ownerId := c.ownerId, score := cv.score,
        nav := cv.nav, bvps := cv.bvps, mark := cv.mark,
        marketCap := (cv.mark * cv.outstanding : Nat), cumDividendsPerShare := c.cumDividendsPerShare,
        status := c.status, disqualified := c.disqualified }
  let board := rankEntries entries
  let house := s.holders.foldl (init := #[]) fun acc hid h =>
    if h.kind == .house then
      acc.push { holder := hid, nav := h.navAt d t price, cash := h.cash,
                 budget := s.house.funded.getD hid 0, positions := h.positions.toArray }
    else acc
  return { asOf := t, final, companies, leaderboard := board, owners := ownerTable board, house }

end Valuation
end Agora
