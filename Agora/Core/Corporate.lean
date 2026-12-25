import Agora.Core.Rules
import Agora.Core.Bonds

/-!
# Corporate actions and bonds: validation (docs/design.md §3.6, §3.7, §3.10)

Each function checks one command in the order of §4.2 (world and holder, formats, rules,
cash) and returns what the engine needs to emit the command's events. The engine (`Step`) does
the rest: the record point of dividends, maturities, and the liquidation itself.
-/

namespace Agora

namespace WorldState

/-- The largest share quantity a corporate action takes (`SharesQuantity` in the API). -/
def maxActionQty : Nat := 100000000

/-- A corporate action needs an open world and a listed, unfrozen AG. -/
def checkCompany (s : WorldState) (sym : Symbol) : Except Rejection Company := do
  if s.status != .open then reject .worldNotOpen "the world is not open"
  let some c := s.company? sym | reject .notFound "unknown AG" "company"
  if c.status != .active then reject .companyLiquidated "the AG is liquidated"
  if (s.holder sym).frozen then reject .holderFrozen "the holder is frozen"
  return c

/-- `DeclareDividend` (§3.6.1): at most one pending dividend and one per world day; no open
orders in the AG's own symbol (`outstanding` is frozen until the record point); the available
cash covers `perShareCents · outstanding`, which is reserved. -/
def validateDividend (s : WorldState) (now : Time) (sym : Symbol) (perShare : Nat) :
    Except Rejection PendingDividend := do
  let c ← s.checkCompany sym
  if perShare < 1 || perShare > maxPrice then
    reject .invalidRequest s!"perShareCents must be between 1 and {maxPrice}" "perShareCents"
  if c.pendingDividend.isSome then reject .dividendPending "a dividend is already pending"
  if let some t := c.lastDividendAt then
    if s.dayStartOf t == s.dayStartOf now then
      reject .dividendTooSoon "at most one dividend per world day"
  if (s.ordersOf sym).any (·.symbol == sym) then
    reject .dividendPending
      "the AG has open orders in its own symbol; outstanding shares must stay fixed until the dividend is paid"
  let total := perShare * s.outstanding sym
  if (s.holder sym).availableCash < total then
    reject .insufficientCash
      s!"the dividend needs {total} cents but {(s.holder sym).availableCash} are available"
      "perShareCents"
  return { perShareCents := perShare, declaredAt := now, reservedCents := total }

/-- Shares issued in the trailing 7 world days `(now − 7·d, now]` (§3.6.2). -/
def issuedLastWeek (s : WorldState) (c : Company) (now : Time) : Nat :=
  let week : Int := 7 * s.config.dayMs
  c.issueHistory.foldl (fun acc (t, q) => if t > now - week then acc + q else acc) 0

/-- `IssueShares` (§3.6.2): the 7-day issue limit against the outstanding shares, and the
treasury limit after the issue (counting open buybacks, as rule 2 counts open buys). -/
def validateIssue (s : WorldState) (now : Time) (sym : Symbol) (qty : Nat) : Except Rejection Unit := do
  let c ← s.checkCompany sym
  if qty < 1 || qty > maxActionQty then
    reject .invalidRequest s!"quantity must be between 1 and {maxActionQty}" "quantity"
  let r := s.config.rules
  if (s.issuedLastWeek c now + qty) * 10000 > s.outstanding sym * r.maxIssueBpsPer7Days then
    reject .issueLimit
      s!"at most {r.maxIssueBpsPer7Days} bps of the outstanding shares may be issued per 7 days" "quantity"
  let buys := s.openQty sym sym .buy
  if (s.treasury sym + buys + qty) * 10000 > (c.issued + qty) * r.maxTreasuryBps then
    reject .treasuryLimit "treasury shares would exceed the treasury limit" "quantity"

/-- `RetireShares` (§3.6.3): only treasury shares not reserved for sell orders; rejected if the
smaller `issued` would put a non-house holder above the stake limit or the AGs holding it above the
cross-holding limit, counting open buy orders.
`outstanding` does not change, so neither the minimum float nor BVPS does. -/
def validateRetire (s : WorldState) (sym : Symbol) (qty : Nat) : Except Rejection Unit := do
  let c ← s.checkCompany sym
  if qty < 1 || qty > maxActionQty then
    reject .invalidRequest s!"quantity must be between 1 and {maxActionQty}" "quantity"
  let avail := (s.holder sym).availableShares sym
  if avail < qty then
    reject .insufficientShares s!"only {avail} treasury shares are available" "quantity"
  for (hid, h) in s.holders do
    if h.kind != .company || hid == sym then continue
    let held := h.position sym + s.openQty hid sym .buy
    if held > 0 && held * 10000 > (c.issued - qty) * s.config.rules.maxStakeBps then
      reject .stakeLimit s!"the retirement would put {hid} above the stake limit" "quantity"
  let cross := s.crossHeld sym
  if cross * 10000 > (c.issued - qty) * s.config.rules.maxCrossHoldingBps then
    reject .crossHoldingLimit
      s!"the retirement would leave {cross} shares with other AGs, above the cross-holding limit" "quantity"

/-- `Liquidate` (§3.10): `confirm` must repeat the symbol. -/
def validateLiquidation (s : WorldState) (sym : Symbol) (confirm : String) : Except Rejection Unit := do
  let _ ← s.checkCompany sym
  if confirm != sym then reject .confirmMismatch "confirm must equal the AG's symbol" "confirm"

/-- `BuyBond` (§3.7): a configured maturity, at least `minBondCents`, at most `maxBonds`
unredeemed bonds, the principal from available cash. The bank's balance after paying the
interest at maturity must stay within `maxAmountCents` (§3.1, Clarification). -/
def validateBuyBond (s : WorldState) (now : Time) (holder : HolderId) (maturityDays principal : Nat) :
    Except Rejection Bond := do
  if s.status != .open then reject .worldNotOpen "the world is not open"
  let some h := s.holder? holder | reject .notFound "unknown holder" "holder"
  if h.kind != .company then reject .forbidden "only AGs buy bonds"
  if let some c := s.company? holder then
    if c.status != .active then reject .companyLiquidated "the AG is liquidated"
  if h.frozen then reject .holderFrozen "the holder is frozen"
  let e := s.config.economics
  let some rate := e.bondRate? maturityDays |
    reject .invalidMaturity s!"{maturityDays} days is not one of the configured maturities" "maturityDays"
  if principal < e.minBondCents then
    reject .bondTooSmall s!"the principal must be at least {e.minBondCents} cents" "principalCents"
  if (principal : Int) > maxAmountCents then
    reject .invalidRequest "the principal exceeds the amount limit" "principalCents"
  if h.bonds.size ≥ s.config.rules.maxBonds then
    reject .tooManyBonds s!"at most {s.config.rules.maxBonds} unredeemed bonds"
  if h.availableCash < principal then
    reject .insufficientCash
      s!"the bond needs {principal} cents but {h.availableCash} are available" "principalCents"
  let b : Bond := { id := s.nextIds.bond, principal, rateBpsPerDay := rate, maturityDays,
                    boughtAt := now }
  if (s.holder HolderId.bank).cash + principal - b.payout < -maxAmountCents then
    reject .amountLimit "the central bank's balance would exceed the amount limit"
  return b

/-- `RedeemBond` (§3.7): an unredeemed bond of the holder. -/
def validateRedeemBond (s : WorldState) (holder : HolderId) (id : BondId) : Except Rejection Bond := do
  if s.status != .open then reject .worldNotOpen "the world is not open"
  let some h := s.holder? holder | reject .notFound "unknown holder" "holder"
  if h.frozen then reject .holderFrozen "the holder is frozen"
  let some b := h.bonds.get? id | reject .bondNotActive "the bond is not active" "bondId"
  return b

end WorldState
end Agora
