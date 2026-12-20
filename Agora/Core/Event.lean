import Agora.Core.Command

/-!
# Events (docs/design.md §5.5)

Events are facts. Each carries every value needed to apply it, so `apply` never re-checks a rule
or draws a random number. Every event has a world-wide, gap-free sequence number and the world
time it happened at.
-/

namespace Agora

inductive CancelReason where
  | user
  | expired
  | ioc
  | selfTrade
  | halt
  | freeze
  | liquidation
  | seasonEnd
  deriving Repr, BEq, Inhabited, DecidableEq

inductive TransferReason where
  | grant
  | orderFee
  | houseBudget
  /-- §3.10 step 3: a holder's share of a liquidated AG's cash, or a remainder to the bank. -/
  | liquidation
  /-- §3.10 step 3: the bank pays the value at `v Y` instead of shares a holder may not receive. -/
  | cashInLieu
  deriving Repr, BEq, Inhabited, DecidableEq

/-- Why a bond was redeemed (§3.7, §3.10). The API's `Bond.status` names them `matured`,
`redeemedEarly` and `liquidated`. -/
inductive RedemptionReason where
  | matured
  | early
  | liquidation
  deriving Repr, BEq, Inhabited, DecidableEq

/-- One holder's dividend (§3.6.1): `gross = perShareCents · position`, of which `tax` goes to
the bank. -/
structure DividendPayment where
  holder : HolderId
  gross : Nat
  tax : Nat
  deriving Repr, BEq, Inhabited

inductive AuctionKind where
  | call
  | opening
  | closing
  | volatility
  deriving Repr, BEq, Inhabited, DecidableEq

/-- One point of the supply and demand curves of an auction (§4.9): at a breakpoint `price`,
the executable demand `D(p)` and supply `Σ(p)`. -/
structure CurvePoint where
  price : Nat
  demand : Nat
  supply : Nat
  deriving Repr, BEq, Inhabited

/-- The market-wide schedule after a phase change. -/
structure ScheduleUpdate where
  phase : Phase
  round : Nat
  nextPhaseAt : Time
  deriving Repr, BEq, Inhabited

inductive EventBody where
  /-- `startsAt` reached; the market-wide schedule starts. -/
  | worldOpened (schedule : ScheduleUpdate) (nextDay : Time) (nextHouseTurn : Time)
  | configAdjusted (patch : ConfigPatch)
  /-- A market-wide phase change (`symbol = none`, carrying the new schedule) or one
  instrument's (only `closingAuction` when it leaves a volatility auction for the close). -/
  | phaseChanged (symbol : Option Symbol) (schedule : ScheduleUpdate)
  | companyFounded (company : Company)
  | companyDisqualified (symbol : Symbol) (reason : String)
  | holderFrozen (holder : HolderId) (reason : String)
  | holderUnfrozen (holder : HolderId)
  | cashTransferred (src dst : HolderId) (amount : Nat) (reason : TransferReason)
  /-- New shares of `symbol` delivered to `to`: the initial shares to the founding fund, or an
  issue as treasury shares (`to = symbol`, §3.6.2), which counts toward the 7-day limit. -/
  | sharesIssued (symbol : Symbol) (quantity : Nat) (to : HolderId)
  /-- Treasury shares cancelled (§3.6.3). -/
  | sharesRetired (symbol : Symbol) (quantity : Nat)
  /-- Shares moved between holders outside the market (liquidation in kind, §3.10). -/
  | sharesTransferred (src dst : HolderId) (symbol : Symbol) (quantity : Nat)
  /-- A bond bought from the bank: the principal moves to the bank (§3.7). -/
  | bondBought (holder : HolderId) (bond : Bond)
  /-- The bank pays `amount` for a bond, which leaves the holder (§3.7). -/
  | bondRedeemed (holder : HolderId) (bondId : BondId) (reason : RedemptionReason) (amount : Nat)
  /-- `perShareCents · outstanding` reserved until the record point (§3.6.1). -/
  | dividendDeclared (symbol : Symbol) (dividend : PendingDividend)
  /-- The record point of a dividend (§3.6.1): the payer's reservation `released` is paid out as
  `payments`, the withholding tax goes to the bank, and the AG's `BVPS_prev`, stored mark,
  reference prices and the executions of its mark window are lowered by `perShareCents` (to at
  least 1 cent; reference prices rounded down to the tick grid). -/
  | dividendPaid (symbol : Symbol) (perShareCents : Nat) (payments : Array DividendPayment)
      (released : Nat)
  /-- The count of consecutive day boundaries below the liquidation floor changed (§3.10). -/
  | lowNavDaysCounted (symbol : Symbol) (days : Nat)
  /-- The last step of a liquidation (§3.10 step 4): all positions in `symbol` are cancelled and
  the AG is delisted. -/
  | companyLiquidated (symbol : Symbol) (forced : Bool)
  /-- A valuation point (§3.4): every AG's figures, the leaderboard and the house table. -/
  | valuationComputed (valuation : Valuation)
  /-- Continuous mode (§3.11 step 1): the final closing auction is arranged (`schedule`, if the
  market is trading), and no opening auction follows. -/
  | seasonClosing (schedule : Option ScheduleUpdate)
  /-- `endsAt` reached (§3.11): the world is read-only. -/
  | worldEnded
  /-- The order as accepted: `pending` (speed bump running) or `open`, with its reservation. -/
  | orderAccepted (order : Order)
  | orderActivated (orderId : OrderId)
  | cancelRequested (orderId : OrderId) (effectiveAt : Time) (cancelSeq : Nat)
  /-- The order leaves the state. `reason = expired` means the final state `expired`. -/
  | orderCancelled (orderId : OrderId) (reason : CancelReason) (releasedCash : Nat)
      (releasedShares : Nat)
  /-- The random end of an auction was drawn: it clears at `clearAt` (§4.6). -/
  | auctionScheduled (kind : AuctionKind) (symbol : Option Symbol) (scheduledAt clearAt : Time)
  | auctionCleared (auctionId : AuctionId) (kind : AuctionKind) (symbol : Symbol)
      (price : Option Nat) (volume : Nat) (band : Band) (curve : Array CurvePoint)
      (allocations : Array (OrderId × Nat))
  | tradeExecuted (tradeId : TradeId) (symbol : Symbol) (price qty : Nat)
      (buyOrder sellOrder : OrderId)
  /-- One order's share of an execution (§4.8). `releasedCash` is the reservation released for
  the filled shares (buys). -/
  | fill (orderId : OrderId) (holder : HolderId) (symbol : Symbol) (side : Side) (price qty : Nat)
      (fee issueFee : Nat) (releasedCash : Nat)
  | volatilityInterruption (symbol : Symbol) (price : Nat) (auction : VolatilityAuction)
  /-- A house agent's order failed validation; nothing changes, but the attempt is on record. -/
  | houseOrderRejected (order : PlaceOrder) (code : ErrorCode) (message : String)
  | tradingHalted (symbol : Option Symbol) (reason : String)
  | tradingResumed (symbol : Option Symbol)
  | worldDayStarted (dayStart : Time) (nextDay : Time)
  | houseTurn (nextHouseTurn : Time)
  /-- A world day starts for the house agents (§5.8): the market maker's NAV is the base of its
  daily loss limit, the fundamental trader's daily quotas start again. -/
  | houseDayStarted (marketMakerNav : Int)
  /-- The market maker lost more than its daily loss limit and stops quoting for the rest of the
  world day (§5.8.1). -/
  | marketMakerStopped (marketMakerNav : Int)
  | prngAdvanced (prng : Prng)
  | clockAdvanced (to : Time)
  deriving Repr, BEq, Inhabited

structure Event where
  seq : Nat
  time : Time
  body : EventBody
  deriving Repr, BEq, Inhabited

end Agora
