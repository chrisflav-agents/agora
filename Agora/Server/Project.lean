import Agora.Server.Views
import Agora.Server.Db

/-!
# Read models and stream messages from events (docs/design.md §5.9, §6.9)

`project` turns one event, with the states before and after it, into the read-model updates
(`orders`, `fills`, `executions`, `auctions`, `ledger`, `bonds`, `corporate_actions`,
`valuations`) and the messages of the event stream. It is a pure function of the event log, so
`agora rebuild-read-models` can run it again over every event and get the same tables.

*Clarification:* every auction clearing of one instrument has its own auction id (the engine
numbers them per instrument), so an `Auction` of the API has one instrument, and `GET /auctions`
lists one entry per instrument and clearing. Candles are computed from the `executions` read model
when they are requested, not stored.
-/

namespace Agora.Server

open Lean

inductive Op where
  | exec (sql : String) (ps : Array SqlVal)
  /-- A stream message; `holder = none` for public ones, else private to the holder's agent. -/
  | msg (holder : Option HolderId) (type : String) (data : Json)
  /-- A private `order` message with the order as it is after the event's read-model updates. -/
  | orderMsg (holder : HolderId) (orderId : OrderId)
  /-- A private `bond` message with the bond as it is after the event's read-model updates. -/
  | bondMsg (holder : HolderId) (bondId : BondId)
  deriving Inhabited

/-- What the projection remembers from one event to the next within a command: the auction whose
fills follow. -/
structure ProjCtx where
  auction : Option AuctionId := none
  deriving Inhabited

/-- The API name of an enumeration value (its derived JSON string). -/
def enumStr {α} [ToJson α] (a : α) : String := ((toJson a).getStr?.toOption).getD ""

def ledgerReasonOf : TransferReason → Option String
  | .grant => some "foundingGrant"
  | .orderFee => some "orderFee"
  | .liquidation => some "liquidationDistribution"
  | .cashInLieu => some "liquidationDistribution"
  | .houseBudget => none

def bondStatusOf : RedemptionReason → String
  | .matured => "matured"
  | .early => "redeemedEarly"
  | .liquidation => "liquidated"


def ledgerReasonOfRedemption : RedemptionReason → String
  | .matured => "bondMatured"
  | .early => "bondRedeemedEarly"
  | .liquidation => "liquidationDistribution"

def kindName : AuctionKind → String
  | .call => "call"
  | .opening => "opening"
  | .closing => "closing"
  | .volatility => "volatility"

/-- The scheduled time of the auction that is clearing now (before the clearing's events). -/
def auctionScheduledAt (s : WorldState) (kind : AuctionKind) (sym : Symbol) : Time :=
  match kind with
  | .volatility => match (s.instrument? sym).bind (·.volatility) with
    | some v => v.scheduledAt
    | none => s.time
  | _ => s.schedule.nextPhaseAt

/-- The aggregated side of an auction with the allocated quantity per level. -/
def auctionLevels (orders : List Order) (allocs : Array (OrderId × Nat)) : Array Json := Id.run do
  let mut out : Array (Nat × Nat × Nat × Nat) := #[]
  for o in orders do
    let a := ((allocs.find? (·.1 == o.id)).map (·.2)).getD 0
    match out.findIdx? (·.1 == o.limit) with
    | some i =>
      let (p, q, n, al) := out[i]!
      out := out.set! i (p, q + o.remaining, n + 1, al + a)
    | none => out := out.push (o.limit, o.remaining, 1, a)
  return out.map fun (p, q, n, al) =>
    Json.mkObj [("price", jNat p), ("quantity", jNat q), ("orders", jNat n), ("allocated", jNat al)]

structure Projector where
  world : WorldId
  names : Names
  seq : Nat
  time : Time
  s0 : WorldState
  s1 : WorldState
  out : Array Op := #[]
  k : Nat := 0

namespace Projector

def push (p : Projector) (o : Op) : Projector := { p with out := p.out.push o }

def exec (p : Projector) (sql : String) (ps : Array SqlVal) : Projector :=
  p.push (.exec sql (#[.text p.world] ++ ps))

def isCompany (p : Projector) (h : HolderId) : Bool :=
  ((p.s0.holder? h).map (·.kind == .company)).getD false ||
  ((p.s1.holder? h).map (·.kind == .company)).getD false

/-- Ledger entries of one holder for this event, with running balances from the state before. -/
def ledger (p : Projector) (h : HolderId) (entries : List (Int × String × Option Symbol × Option OrderId × Option BondId)) :
    Projector := Id.run do
  if !p.isCompany h then return p
  let mut p := p
  let mut bal := (p.s0.holder h).cash
  for (amt, reason, sym, oid, bid) in entries do
    if amt == 0 then continue
    bal := bal + amt
    let data := Json.mkObj [("seq", jNat p.seq), ("time", jTime p.time), ("amountCents", jInt amt),
      ("balanceCents", jInt bal), ("reason", Json.str reason), ("symbol", jOpt Json.str sym),
      ("orderId", jOpt (fun n => Json.str (fmtId "ord" n)) oid),
      ("bondId", jOpt (fun n => Json.str (fmtId "bnd" n)) bid)]
    p := p.exec "INSERT INTO ledger (world_id, seq, k, holder, data) VALUES (?, ?, ?, ?, ?)"
      #[.int p.seq, .int p.k, .text h, .text data.compress]
    p := { p with k := p.k + 1 }
    p := p.push (.msg (some h) "ledger" (Json.mkObj [("type", "ledger"), ("entry", data)]))
  return p

def corporateMsg (p : Projector) (sym : Symbol) (change : String) (action : Json) : Projector :=
  p.push (.msg none "company" (Json.mkObj [("type", "company"), ("symbol", Json.str sym),
    ("change", Json.str change), ("corporateAction", action)]))

def corporateJson (p : Projector) (sym kind status : String) (perShare total qty : Option Nat)
    (paidAt : Option Time) : Json :=
  Json.mkObj [("seq", jNat p.seq), ("time", jTime p.time), ("symbol", Json.str sym), ("kind", Json.str kind),
    ("status", Json.str status), ("perShareCents", jOpt jNat perShare), ("totalCents", jOpt jNat total),
    ("quantity", jOpt jNat qty), ("paidAt", jOpt jTime paidAt)]

def corporateDone (p : Projector) (sym kind : String) (qty : Nat) : Projector :=
  let p := p.exec "INSERT INTO corporate_actions (world_id, seq, symbol, kind, status, time, quantity) VALUES (?, ?, ?, ?, 'done', ?, ?)"
    #[.int p.seq, .text sym, .text kind, .int p.time, .int qty]
  p.corporateMsg sym "corporateAction" (p.corporateJson sym kind "done" none none (some qty) none)

def phaseMsgs (p : Projector) (syms : List Symbol) (untilT : Option Time) : Projector :=
  syms.foldl (init := p) fun p sym =>
    p.push (.msg none "phase" (Json.mkObj [("type", "phase"), ("symbol", Json.str sym),
      ("phase", phaseJson (p.s1.phaseOf sym)), ("until", jTimeOpt untilT)]))

def listed (s : WorldState) : List Symbol :=
  s.companies.toList.filterMap fun (sym, c) => if c.status == .active then some sym else none

def statusMsg (p : Projector) (sym : Option Symbol) (reason : Option String) : Projector :=
  p.push (.msg none "world.status" (Json.mkObj [("type", "world.status"),
    ("status", worldStatusJson p.s1),
    ("halted", toJson (match sym with
      | some x => ((p.s1.instrument? x).map fun (i : Instrument) => i.halted).getD false
      | none => worldHalted p.s1)),
    ("symbol", jOpt Json.str sym), ("reason", jOpt Json.str reason)]))

def body (p : Projector) (ctx : ProjCtx) : EventBody → Projector × ProjCtx
  | .worldOpened .. => (p.statusMsg none none, ctx)
  | .worldEnded => (p.statusMsg none none, ctx)
  | .tradingHalted sym reason => (p.statusMsg sym (some reason), ctx)
  | .tradingResumed sym => (p.statusMsg sym none, ctx)
  | .phaseChanged sym sch =>
    match p.s1.config.matching.mode, sym with
    | .call, none =>
      if sch.phase == .callAuction then
        let k := p.s1.config.matching.call
        (p.push (.msg none "auction.scheduled" (Json.mkObj [("type", "auction.scheduled"),
          ("symbols", Json.null), ("kind", "call"), ("scheduledAt", jTime sch.nextPhaseAt),
          ("randomEndSeconds", jNat k.randomEndSeconds),
          ("cancelLockAt", jTime (sch.nextPhaseAt - k.cancelLockSeconds * 1000))])), ctx)
      else (p, ctx)
    | _, some s => (p.phaseMsgs [s] (some sch.nextPhaseAt), ctx)
    | _, none =>
      (p.phaseMsgs ((listed p.s1).filter fun s => p.s1.phaseOf s == sch.phase) (some sch.nextPhaseAt), ctx)
  | .volatilityInterruption sym _ va => (p.phaseMsgs [sym] (some va.scheduledAt), ctx)
  | .auctionScheduled kind sym scheduledAt _ =>
    let m := p.s1.config.matching
    let rnd := if m.mode == .call then m.call.randomEndSeconds else m.continuous.randomEndSeconds
    (p.push (.msg none "auction.scheduled" (Json.mkObj [("type", "auction.scheduled"),
      ("symbols", match sym with | some s => Json.arr #[Json.str s] | none => Json.null),
      ("kind", Json.str (kindName kind)), ("scheduledAt", jTime scheduledAt),
      ("randomEndSeconds", jNat rnd),
      ("cancelLockAt", if kind == .call then jTime (scheduledAt - m.call.cancelLockSeconds * 1000) else Json.null)])), ctx)
  | .companyFounded c => (p.push (.msg none "company" (Json.mkObj [("type", "company"),
      ("symbol", Json.str c.symbol), ("change", "founded"), ("corporateAction", Json.null)])), ctx)
  | .companyDisqualified sym _ => (p.push (.msg none "company" (Json.mkObj [("type", "company"),
      ("symbol", Json.str sym), ("change", "disqualified"), ("corporateAction", Json.null)])), ctx)
  | .companyLiquidated sym _ =>
    let p := p.exec "INSERT INTO corporate_actions (world_id, seq, symbol, kind, status, time) VALUES (?, ?, ?, 'liquidation', 'done', ?)"
      #[.int p.seq, .text sym, .int p.time]
    (p.corporateMsg sym "liquidated" (p.corporateJson sym "liquidation" "done" none none none none), ctx)
  | .cashTransferred src dst amt reason =>
    match ledgerReasonOf reason with
    | none => (p, ctx)
    | some r =>
      let p := p.ledger src [(-(amt : Int), r, none, none, none)]
      let p := { p with s0 := p.s0.modifyHolder src fun h => { h with cash := h.cash - amt } }
      (p.ledger dst [((amt : Int), r, none, none, none)], ctx)
  | .sharesIssued sym q to => if to == sym then (p.corporateDone sym "issue" q, ctx) else (p, ctx)
  | .sharesRetired sym q => (p.corporateDone sym "retirement" q, ctx)
  | .bondBought h b =>
    let p := p.exec "INSERT INTO bonds (world_id, id, holder, maturity_days, rate_bps_per_day, principal, bought_at, status) VALUES (?, ?, ?, ?, ?, ?, ?, 'active')"
      #[.int b.id, .text h, .int b.maturityDays, .int b.rateBpsPerDay, .int b.principal, .int b.boughtAt]
    let p := p.ledger h [(-(b.principal : Int), "bondBought", none, none, some b.id)]
    (p.push (.bondMsg h b.id), ctx)
  | .bondRedeemed h id reason amt =>
    let p := p.push (.exec "UPDATE bonds SET status = ?, redeemed_at = ?, redeemed_cents = ? WHERE world_id = ? AND id = ?"
      #[.text (bondStatusOf reason), .int p.time, .int amt, .text p.world, .int id])
    let p := p.ledger h [((amt : Int), ledgerReasonOfRedemption reason, none, none, some id)]
    (p.push (.bondMsg h id), ctx)
  | .dividendDeclared sym d =>
    let total := d.reservedCents
    let p := p.exec "INSERT INTO corporate_actions (world_id, seq, symbol, kind, status, time, per_share, total) VALUES (?, ?, ?, 'dividend', 'declared', ?, ?, ?)"
      #[.int p.seq, .text sym, .int p.time, .int d.perShareCents, .int total]
    (p.corporateMsg sym "corporateAction"
      (p.corporateJson sym "dividend" "declared" (some d.perShareCents) (some total) none none), ctx)
  | .dividendPaid sym perShare payments _ =>
    let total : Nat := payments.foldl (fun acc x => acc + x.gross) 0
    let p := { p with out := p.out.push (.exec "UPDATE corporate_actions SET status = 'done', paid_at = ?, total = ? WHERE world_id = ? AND symbol = ? AND kind = 'dividend' AND status = 'declared'"
      #[.int p.time, .int total, .text p.world, .text sym]) }
    let p := p.ledger sym [(-(total : Int), "dividendPaid", some sym, none, none)]
    let p := payments.foldl (init := p) fun p x =>
      p.ledger x.holder [((x.gross : Int), "dividendReceived", some sym, none, none),
                         (-(x.tax : Int), "dividendTax", some sym, none, none)]
    (p.corporateMsg sym "corporateAction"
      (p.corporateJson sym "dividend" "done" (some perShare) (some total) none (some p.time)), ctx)
  | .valuationComputed v =>
    let p := p.exec "INSERT INTO valuations (world_id, seq, time, data) VALUES (?, ?, ?, ?)"
      #[.int p.seq, .int v.asOf, .text (toJson v).compress]
    (p.push (.msg none "valuation" (valuationStreamJson p.s1 p.names v)), ctx)
  | .orderAccepted o =>
    let p := p.exec ("INSERT INTO orders (world_id, id, holder, client_order_id, symbol, side, type, quantity, " ++
      "filled, limit_price, tif, status, accepted_at, effective_at, reserved_cash, updated_seq) " ++
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?)")
      #[.int o.id, .text o.holder, .text o.clientOrderId, .text o.symbol, .text (enumStr o.side),
        .text (enumStr o.type), .int o.quantity, .int o.limit, .text (enumStr o.tif), .text (enumStr o.status),
        .int o.acceptedAt, .int o.effectiveAt, .int o.reservedCash, .int p.seq]
    (p.push (.orderMsg o.holder o.id), ctx)
  | .orderActivated id =>
    let h := ((p.s0.order? id).map (·.holder)).getD ""
    let p := { p with out := p.out.push (.exec "UPDATE orders SET status = 'open', updated_seq = ? WHERE world_id = ? AND id = ?"
      #[.int p.seq, .text p.world, .int id]) }
    (p.push (.orderMsg h id), ctx)
  | .cancelRequested id eff _ =>
    let h := ((p.s0.order? id).map (·.holder)).getD ""
    let p := { p with out := p.out.push (.exec "UPDATE orders SET cancel_requested_at = ?, cancel_effective_at = ?, updated_seq = ? WHERE world_id = ? AND id = ?"
      #[.int p.time, .int eff, .int p.seq, .text p.world, .int id]) }
    (p.push (.orderMsg h id), ctx)
  | .orderCancelled id reason _ _ =>
    let h := ((p.s0.order? id).map (·.holder)).getD ""
    let status := if reason == .expired then "expired" else "cancelled"
    let p := { p with out := p.out.push (.exec "UPDATE orders SET status = ?, cancel_reason = ?, closed_at = ?, reserved_cash = 0, updated_seq = ? WHERE world_id = ? AND id = ?"
      #[.text status, .text (enumStr reason), .int p.time, .int p.seq, .text p.world, .int id]) }
    (p.push (.orderMsg h id), ctx)
  | .auctionCleared aid kind sym price vol band curve allocs =>
    let os := (p.s0.ordersIn sym).filter (·.status == .open)
    let buys := (os.filter (·.side == .buy)).mergeSort (fun a b => a.limit ≥ b.limit)
    let sells := (os.filter (·.side == .sell)).mergeSort (fun a b => a.limit ≤ b.limit)
    let ref := ((p.s0.instrument? sym).map (·.refPrice)).getD 1
    let scheduledAt := auctionScheduledAt p.s0 kind sym
    let noBand := band.lo == 0 && band.hi == 0
    let inst := Json.mkObj [("symbol", Json.str sym), ("refPrice", jNat (max 1 ref)),
      ("bandLow", if noBand then Json.null else jNat band.lo), ("bandHigh", if noBand then Json.null else jNat band.hi),
      ("price", jOpt jNat price), ("volume", jNat vol), ("decidedBy", Json.null),
      ("curve", Json.arr ((curve.filter (·.price ≥ 1)).map fun c =>
        Json.mkObj [("price", jNat c.price), ("demand", jNat c.demand), ("supply", jNat c.supply)])),
      ("buyLevels", Json.arr (auctionLevels buys allocs)), ("sellLevels", Json.arr (auctionLevels sells allocs))]
    let header := [("id", Json.str (fmtId "auc" aid)), ("kind", Json.str (kindName kind)),
      ("scheduledAt", jTime scheduledAt), ("clearedAt", jTime p.time)]
    let detail := Json.mkObj (header ++ [("instruments", Json.arr #[inst])])
    let p := p.exec "INSERT INTO auctions (world_id, id, seq, symbol, data) VALUES (?, ?, ?, ?, ?)"
      #[.int aid, .int p.seq, .text sym, .text detail.compress]
    let p := match price with
      | some pr => if vol > 0 then
          p.exec "INSERT INTO executions (world_id, seq, symbol, time, price, quantity, auction_id) VALUES (?, ?, ?, ?, ?, ?, ?)"
            #[.int p.seq, .text sym, .int p.time, .int pr, .int vol, .int aid]
        else p
      | none => p
    let summary := Json.mkObj ([("type", Json.str "auction.cleared")] ++ header ++
      [("results", Json.arr #[Json.mkObj [("symbol", Json.str sym), ("price", jOpt jNat price), ("volume", jNat vol)]])])
    (p.push (.msg none "auction.cleared" summary), { auction := some aid })
  | .tradeExecuted _ sym price qty _ _ =>
    let p := p.exec "INSERT INTO executions (world_id, seq, symbol, time, price, quantity, auction_id) VALUES (?, ?, ?, ?, ?, ?, NULL)"
      #[.int p.seq, .text sym, .int p.time, .int price, .int qty]
    (p.push (.msg none "execution" (Json.mkObj [("type", "execution"), ("symbol", Json.str sym),
      ("price", jNat price), ("quantity", jNat qty), ("time", jTime p.time), ("kind", "continuous"),
      ("auctionId", Json.null)])), { auction := none })
  | .fill oid h sym side price qty fee issueFee _ =>
    let o? := p.s0.order? oid
    let fillJson := Json.mkObj [("orderId", Json.str (fmtId "ord" oid)),
      ("clientOrderId", Json.str ((o?.map (·.clientOrderId)).getD "")), ("symbol", Json.str sym),
      ("side", toJson side), ("price", jNat price), ("quantity", jNat qty), ("feeCents", jNat fee),
      ("issueFeeCents", jNat issueFee), ("time", jTime p.time),
      ("kind", Json.str (if ctx.auction.isSome then "auction" else "continuous")),
      ("auctionId", jOpt (fun a => Json.str (fmtId "auc" a)) ctx.auction)]
    let p := p.exec "INSERT INTO fills (world_id, seq, holder, order_id, data) VALUES (?, ?, ?, ?, ?)"
      #[.int p.seq, .text h, .int oid, .text fillJson.compress]
    let after? := p.s1.order? oid
    let reserved := ((after?.map (·.reservedCash))).getD 0
    let closed := after?.isNone
    let p := { p with out := p.out.push (.exec
      ("UPDATE orders SET filled = filled + ?, notional = notional + ?, fees = fees + ?, reserved_cash = ?, " ++
       "status = CASE WHEN ? THEN 'filled' ELSE status END, closed_at = CASE WHEN ? THEN ? ELSE closed_at END, " ++
       "updated_seq = ? WHERE world_id = ? AND id = ?")
      #[.int qty, .int (price * qty), .int (fee + issueFee), .int reserved, .int (if closed then 1 else 0),
        .int (if closed then 1 else 0), .int p.time, .int p.seq, .text p.world, .int oid]) }
    let n : Int := price * qty
    let entries := match side with
      | .buy => [(-n, "buy", some sym, some oid, none), (-(fee : Int), "tradeFee", some sym, some oid, none)]
      | .sell => [(n, "sell", some sym, some oid, none), (-(fee : Int), "tradeFee", some sym, some oid, none),
                  (-(issueFee : Int), "issueFee", some sym, some oid, none)]
    let p := p.ledger h entries
    let p := p.push (.orderMsg h oid)
    (p.push (.msg (some h) "fill" (Json.mkObj [("type", "fill"), ("fill", fillJson)])), ctx)
  | _ => (p, ctx)

end Projector

/-- Project one event. `s0` is the state before it, `s1` after. -/
def project (world : WorldId) (names : Names) (s0 : WorldState) (e : Event) (s1 : WorldState)
    (ctx : ProjCtx) : Array Op × ProjCtx :=
  let p : Projector := { world, names, seq := e.seq, time := e.time, s0, s1 }
  let (p, ctx) := p.body ctx e.body
  (p.out, ctx)

end Agora.Server
