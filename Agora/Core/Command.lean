import Agora.Core.State

/-!
# Commands and rejections (docs/design.md §5.4, §6.6)
-/

namespace Agora

/-- Who sent a command (§5.4). -/
inductive Actor where
  | agent (agentId : AgentId) (ownerId : OwnerId)
  | house (name : HolderId)
  | admin (accountId : String)
  | system
  deriving Repr, BEq, Inhabited

structure PlaceOrder where
  holder : HolderId
  clientOrderId : String
  symbol : Symbol
  side : Side
  type : OrderType := .limit
  quantity : Nat
  limitPrice : Option Nat := none
  tif : TimeInForce := .gtc
  deriving Repr, BEq, Inhabited

inductive Command where
  | foundCompany (agentId : AgentId) (ownerId : OwnerId) (name : String) (symbol : Symbol)
  | placeOrder (p : PlaceOrder)
  | cancelOrder (holder : HolderId) (orderId : OrderId)
  | cancelAll (holder : HolderId) (symbol : Option Symbol)
  /-- §3.7: buy a bond of a configured maturity from the central bank. -/
  | buyBond (holder : HolderId) (maturityDays : Nat) (principalCents : Nat)
  /-- §3.7: redeem a bond early, with penalty and without interest. -/
  | redeemBond (holder : HolderId) (bondId : BondId)
  /-- §3.6.1: declare a dividend, paid at the next valuation point. -/
  | declareDividend (company : Symbol) (perShareCents : Nat)
  /-- §3.6.2: issue new treasury shares. -/
  | issueShares (company : Symbol) (quantity : Nat)
  /-- §3.6.3: cancel treasury shares. -/
  | retireShares (company : Symbol) (quantity : Nat)
  /-- §3.10: liquidate the AG; `confirm` must equal its symbol. -/
  | liquidate (company : Symbol) (confirm : String)
  /-- Make time pass: run everything due up to the envelope's time. -/
  | tick
  /-- Sandbox worlds with a manual clock (§7). -/
  | advanceClock (to : Time)
  | halt (symbol : Option Symbol) (reason : String)
  | resume (symbol : Option Symbol)
  | freeze (holder : HolderId) (reason : String)
  | unfreeze (holder : HolderId)
  | disqualify (symbol : Symbol) (reason : String)
  | adjustConfig (patch : ConfigPatch)
  deriving Repr, BEq, Inhabited

/-- A command with the world time the server accepted it at and its actor (§5.4). -/
structure Envelope where
  time : Time
  actor : Actor
  command : Command
  deriving Repr, BEq, Inhabited

/-- The stable error codes of §6.6 that the engine produces. -/
inductive ErrorCode where
  | invalidRequest
  | forbidden
  | notFound
  | idempotencyConflict
  | cancelLocked
  | orderNotOpen
  | bondNotActive
  | alreadyJoined
  | symbolTaken
  | nameTaken
  | worldNotOpen
  | clockNotManual
  | insufficientCash
  | insufficientShares
  | invalidTick
  | priceOutsideCollar
  | quantityOutOfRange
  | sameOwnerDealing
  | stakeLimit
  | crossHoldingLimit
  | twoSidedOrders
  | treasuryLimit
  | issueLimit
  | minFloat
  | tooManyOrders
  | tooManyBonds
  | invalidMaturity
  | bondTooSmall
  | dividendPending
  | dividendTooSoon
  | holderFrozen
  | companyLiquidated
  | symbolNotListed
  | tradingHalted
  | joinClosed
  | agentsPerOwner
  | confirmMismatch
  | invalidConfig
  | amountLimit
  deriving Repr, BEq, Inhabited, DecidableEq

def ErrorCode.toString : ErrorCode → String
  | .invalidRequest => "invalid_request"
  | .forbidden => "forbidden"
  | .notFound => "not_found"
  | .idempotencyConflict => "idempotency_conflict"
  | .cancelLocked => "cancel_locked"
  | .orderNotOpen => "order_not_open"
  | .bondNotActive => "bond_not_active"
  | .alreadyJoined => "already_joined"
  | .symbolTaken => "symbol_taken"
  | .nameTaken => "name_taken"
  | .worldNotOpen => "world_not_open"
  | .clockNotManual => "clock_not_manual"
  | .insufficientCash => "insufficient_cash"
  | .insufficientShares => "insufficient_shares"
  | .invalidTick => "invalid_tick"
  | .priceOutsideCollar => "price_outside_collar"
  | .quantityOutOfRange => "quantity_out_of_range"
  | .sameOwnerDealing => "same_owner_dealing"
  | .stakeLimit => "stake_limit"
  | .crossHoldingLimit => "cross_holding_limit"
  | .twoSidedOrders => "two_sided_orders"
  | .treasuryLimit => "treasury_limit"
  | .issueLimit => "issue_limit"
  | .tooManyBonds => "too_many_bonds"
  | .invalidMaturity => "invalid_maturity"
  | .bondTooSmall => "bond_too_small"
  | .dividendPending => "dividend_pending"
  | .dividendTooSoon => "dividend_too_soon"
  | .minFloat => "min_float"
  | .tooManyOrders => "too_many_orders"
  | .holderFrozen => "holder_frozen"
  | .companyLiquidated => "company_liquidated"
  | .symbolNotListed => "symbol_not_listed"
  | .tradingHalted => "trading_halted"
  | .joinClosed => "join_closed"
  | .agentsPerOwner => "agents_per_owner"
  | .confirmMismatch => "confirm_mismatch"
  | .invalidConfig => "invalid_config"
  | .amountLimit => "amount_limit"

instance : ToString ErrorCode := ⟨ErrorCode.toString⟩

/-- Why a command was rejected (§5.4): a stable code, the offending field, a message. -/
structure Rejection where
  code : ErrorCode
  field : Option String := none
  message : String
  deriving Repr, BEq, Inhabited

def reject {α} (code : ErrorCode) (message : String) (field : Option String := none) :
    Except Rejection α :=
  .error { code, field, message }

end Agora
