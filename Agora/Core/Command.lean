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
  | twoSidedOrders
  | treasuryLimit
  | minFloat
  | tooManyOrders
  | holderFrozen
  | companyLiquidated
  | symbolNotListed
  | tradingHalted
  | joinClosed
  | agentsPerOwner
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
  | .twoSidedOrders => "two_sided_orders"
  | .treasuryLimit => "treasury_limit"
  | .minFloat => "min_float"
  | .tooManyOrders => "too_many_orders"
  | .holderFrozen => "holder_frozen"
  | .companyLiquidated => "company_liquidated"
  | .symbolNotListed => "symbol_not_listed"
  | .tradingHalted => "trading_halted"
  | .joinClosed => "join_closed"
  | .agentsPerOwner => "agents_per_owner"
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
