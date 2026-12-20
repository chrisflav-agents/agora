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
  deriving Repr, BEq, Inhabited, DecidableEq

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
  | sharesIssued (symbol : Symbol) (quantity : Nat) (to : HolderId)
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
  | prngAdvanced (prng : Prng)
  | clockAdvanced (to : Time)
  deriving Repr, BEq, Inhabited

structure Event where
  seq : Nat
  time : Time
  body : EventBody
  deriving Repr, BEq, Inhabited

end Agora
