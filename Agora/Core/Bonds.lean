import Agora.Core.State

/-!
# Central bank and bonds (docs/design.md §3.7)

A bond is a deposit at the central bank with a fixed maturity and a rate in bps per world day,
simple interest, fixed at purchase. Its value accrues linearly until maturity; at maturity the
bank pays principal plus the full interest, early redemption pays the principal minus a penalty
and no interest. These are the pure formulas; the engine (`Step`) turns them into events.
-/

namespace Agora

namespace Bond

/-- When the bond matures: `boughtAt + maturityDays · d` (`d` the world-day length in ms). -/
def maturesAt (b : Bond) (dayMs : Int) : Time := b.boughtAt + b.maturityDays * dayMs

/-- What the bank pays at maturity: `principal + ⌊principal · rate · maturityDays / 10 000⌋`. -/
def payout (b : Bond) : Nat := b.principal + b.principal * b.rateBpsPerDay * b.maturityDays / 10000

/-- The value at world time `t` (for NAV): `principal + ⌊principal · rate · min(t − boughtAt,
maturityDays · d) / (10 000 · d)⌋`. Before the purchase (never used) it is the principal. -/
def valueAt (b : Bond) (dayMs : Int) (t : Time) : Nat :=
  let elapsed := (min (t - b.boughtAt) (b.maturityDays * dayMs)).toNat
  b.principal + b.principal * b.rateBpsPerDay * elapsed / (10000 * dayMs.toNat)

/-- What the bank pays for an early redemption (and in a liquidation, §3.10):
`principal − ⌈principal · penaltyBps / 10 000⌉`, no interest. -/
def earlyAmount (b : Bond) (penaltyBps : Bps) : Nat := b.principal - bpsCeil b.principal penaltyBps

end Bond

namespace Holder

/-- The value of a holder's bonds at `t`. -/
def bondsValue (h : Holder) (dayMs : Int) (t : Time) : Nat :=
  h.bonds.foldl (fun acc _ b => acc + b.valueAt dayMs t) 0

end Holder

/-- The rate of a maturity, if it is one of the configured maturities. -/
def EconomicsConfig.bondRate? (e : EconomicsConfig) (maturityDays : Nat) : Option Nat :=
  (e.bondRates.find? (·.maturityDays == maturityDays)).map (·.rateBpsPerDay)

end Agora
