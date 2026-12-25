import Agora.Core.Event
import Agora.Core.Book
import Agora.Core.Bonds
import Agora.Core.Valuation

/-!
# Applying events (§5.1, §5.5)

`apply` is total and checks nothing: every value it needs is in the event. The state is a left
fold of `apply` over the event log.
-/

namespace Agora

open Std

namespace Holder

/-- A holder's side of a fill (§4.8): a buyer pays `p·q + fee` and receives `q` shares, its
reservation shrinks by `released`; a seller receives `p·q − fee − issueFee` and delivers `q`
reserved shares. -/
def applyFill (side : Side) (sym : Symbol) (p q fee issueFee released : Nat) (h : Holder) : Holder :=
  let n : Int := p * q
  match side with
  | .buy =>
    let h := { h with cash := h.cash - n - fee, reservedCash := h.reservedCash - released }
    h.setPosition sym (h.position sym + q)
  | .sell =>
    let h := { h with cash := h.cash + n - fee - issueFee }
    let h := h.setPosition sym (h.position sym - q)
    h.setReserved sym (h.reserved sym - q)

/-- Add `amount` to a holder's cash (the bank's fee income). -/
def creditCash (amount : Nat) (h : Holder) : Holder := { h with cash := h.cash + amount }

end Holder

namespace WorldState

private def subNat (a b : Nat) : Nat := a - b

/-- Record an execution: reference price, last trade, the trailing window of the mark (§3.4.1). -/
def recordExecution (s : WorldState) (sym : Symbol) (ex : Execution) : WorldState :=
  let window : Int := s.config.rules.markWindowSeconds * 1000
  s.modifyInstrument sym fun i =>
    { i with refPrice := ex.price, lastTrade := some (ex.time, ex.price),
             executions := (i.executions.filter (·.time ≥ ex.time - window)).push ex }

/-- Remove an order from the state, its book, the speed-bump queue and the client id index. -/
def dropOrder (s : WorldState) (o : Order) : WorldState :=
  let pending := s.pending.erase { effectiveAt := o.effectiveAt, seq := o.seq }
  let pending := match o.cancelEffectiveAt, o.cancelSeq with
    | some t, some q => pending.erase { effectiveAt := t, seq := q }
    | _, _ => pending
  let s := { s with orders := s.orders.erase o.id, pending,
                    openClientIds := s.openClientIds.erase ⟨o.holder, o.clientOrderId⟩ }
  if o.status == .open then s.modifyInstrument o.symbol (·.removeOrder o) else s

def applyBody (s : WorldState) (time : Time) : EventBody → WorldState
  | .worldOpened sch nextDay nextHouseTurn =>
    { s with status := .open,
             schedule := { marketPhase := sch.phase, round := sch.round,
                           nextPhaseAt := sch.nextPhaseAt, clearAt := none, nextDay,
                           nextHouseTurn } }
  | .configAdjusted p => { s with config := s.config.patch p }
  | .phaseChanged none sch =>
    { s with schedule := { s.schedule with marketPhase := sch.phase, round := sch.round,
                                           nextPhaseAt := sch.nextPhaseAt, clearAt := none } }
  | .phaseChanged (some sym) _ => s.modifyInstrument sym ({ · with volatility := none })
  | .companyFounded c =>
    let h : Holder := { id := c.symbol, kind := .company, ownerId := some c.ownerId }
    { s with companies := s.companies.insert c.symbol c,
             agents := s.agents.insert c.agentId c.symbol,
             holders := s.holders.insert c.symbol h,
             instruments := s.instruments.insert c.symbol
               { symbol := c.symbol, refPrice := c.initialPrice, staticRef := c.initialPrice } }
  | .companyDisqualified sym _ => s.modifyCompany sym ({ · with disqualified := true })
  | .holderFrozen h _ => s.modifyHolder h ({ · with frozen := true })
  | .holderUnfrozen h => s.modifyHolder h ({ · with frozen := false })
  | .cashTransferred src dst amt reason =>
    let s := s.modifyHolder src fun h => { h with cash := h.cash - amt }
    let s := s.modifyHolder dst fun h => { h with cash := h.cash + amt }
    if reason == .houseBudget then
      let hs := s.house
      { s with house := { hs with
          funded := hs.funded.insert dst (hs.funded.getD dst 0 + amt),
          mmDayStartNav := if dst == HolderId.mm then hs.mmDayStartNav + amt else hs.mmDayStartNav } }
    else s
  | .sharesIssued sym qty to =>
    let week : Int := 7 * s.config.dayMs
    let s := s.modifyCompany sym fun c =>
      { c with issued := c.issued + qty,
               issueHistory := if to == sym then
                   (c.issueHistory.filter (·.1 > time - week)).push (time, qty)
                 else c.issueHistory }
    s.modifyHolder to fun h => h.setPosition sym (h.position sym + qty)
  | .sharesRetired sym qty =>
    let s := s.modifyCompany sym fun c => { c with issued := c.issued - qty }
    s.modifyHolder sym fun h => h.setPosition sym (h.position sym - qty)
  | .sharesTransferred src dst sym qty =>
    let s := s.modifyHolder src fun h => h.setPosition sym (h.position sym - qty)
    s.modifyHolder dst fun h => h.setPosition sym (h.position sym + qty)
  | .bondBought h b =>
    let s := s.modifyHolder h fun x => { x with cash := x.cash - b.principal,
                                                bonds := x.bonds.insert b.id b }
    let s := s.modifyHolder HolderId.bank (Holder.creditCash b.principal)
    { s with maturities := s.maturities.insert ⟨b.maturesAt s.config.dayMs, b.id⟩ h,
             nextIds := { s.nextIds with bond := max s.nextIds.bond (b.id + 1) } }
  | .bondRedeemed h id _ amt =>
    let s := match (s.holder h).bonds.get? id with
      | some b => { s with maturities := s.maturities.erase ⟨b.maturesAt s.config.dayMs, b.id⟩ }
      | none => s
    let s := s.modifyHolder h fun x => { x with cash := x.cash + amt, bonds := x.bonds.erase id }
    s.modifyHolder HolderId.bank fun x => { x with cash := x.cash - amt }
  | .dividendDeclared sym d =>
    let s := s.modifyCompany sym fun c =>
      { c with pendingDividend := some d, lastDividendAt := some d.declaredAt }
    s.modifyHolder sym fun h => { h with reservedCash := h.reservedCash + (d.reservedCents : Int) }
  | .dividendPaid sym d payments released =>
    let total : Nat := payments.foldl (fun acc p => acc + p.gross) 0
    let s := s.modifyHolder sym fun h =>
      { h with cash := h.cash - total, reservedCash := h.reservedCash - released }
    let s := payments.foldl (init := s) fun s p =>
      let s := s.modifyHolder p.holder fun h => { h with cash := h.cash + p.gross - p.tax }
      s.modifyHolder HolderId.bank (Holder.creditCash p.tax)
    -- the ex-dividend adjustment (§3.6.1)
    let cut (x : Nat) : Nat := max 1 (x - d)
    let s := s.modifyCompany sym fun c =>
      { c with cumDividendsPerShare := c.cumDividendsPerShare + d, pendingDividend := none,
               bvpsPrev := max 1 (c.bvpsPrev - d), mark := cut c.mark,
               markPrev := if c.markPrev = 0 then 0 else cut c.markPrev,
               markHistory := c.markHistory.map fun (u, m, set) => (u, cut m, set) }
    s.modifyInstrument sym fun i =>
      { i with refPrice := roundDown (cut i.refPrice), staticRef := roundDown (cut i.staticRef),
               closePrice := i.closePrice.map fun p => roundDown (cut p),
               executions := i.executions.map fun e => { e with price := cut e.price } }
  | .lowNavDaysCounted sym n => s.modifyCompany sym ({ · with lowNavDays := n })
  | .companyLiquidated sym _ =>
    let s := { s with holders := s.holders.map fun _ (h : Holder) => (h.setPosition sym 0).setReserved sym 0 }
    let s := s.modifyInstrument sym ({ · with volatility := none })
    s.modifyCompany sym fun c =>
      { c with status := .liquidated, issued := 0, pendingDividend := none,
               liquidatedAt := some time }
  | .valuationComputed v =>
    let s := { s with valuation := v }
    v.companies.foldl (init := s) fun s cv =>
      s.modifyCompany cv.symbol fun c =>
        { c with mark := cv.mark, markPrev := cv.markPrev,
                 markHistory := Valuation.pushMark c.markHistory v.asOf cv.mark cv.markSet
                   (s.config.rules.markWindowSeconds * 1000),
                 bvpsPrev := cv.bvps, nav := cv.nav, score := cv.score }
  | .seasonClosing sch =>
    let sc := s.schedule
    let sc := match sch with
      | some u => { sc with marketPhase := u.phase, round := u.round, nextPhaseAt := u.nextPhaseAt,
                            clearAt := none }
      | none => sc
    { s with schedule := { sc with finalClose := true } }
  | .worldEnded => { s with status := .ended }
  | .orderAccepted o =>
    let s := s.modifyHolder o.holder fun h =>
      match o.side with
      | .buy => { h with reservedCash := h.reservedCash + o.reservedCash }
      | .sell => h.setReserved o.symbol (h.reserved o.symbol + o.remaining)
    let s := { s with orders := s.orders.insert o.id o,
                      openClientIds := s.openClientIds.insert ⟨o.holder, o.clientOrderId⟩ o.id,
                      nextIds := { s.nextIds with order := max s.nextIds.order (o.id + 1),
                                                  accept := max s.nextIds.accept (o.seq + 1) } }
    match o.status with
    | .pending =>
      { s with pending := s.pending.insert ⟨o.effectiveAt, o.seq⟩ (.activate o.id),
               lastEffectiveAt := s.lastEffectiveAt.insert (s.bumpKeyOf o.holder) o.effectiveAt }
    | .open => s.modifyInstrument o.symbol (·.addOrder o)
  | .orderActivated id =>
    match s.order? id with
    | none => s
    | some o =>
      let o' := { o with status := .open }
      let s := { s with orders := s.orders.insert id o',
                        pending := s.pending.erase ⟨o.effectiveAt, o.seq⟩ }
      s.modifyInstrument o.symbol (·.addOrder o')
  | .cancelRequested id eff q =>
    match s.order? id with
    | none => s
    | some o =>
      { s with orders := s.orders.insert id
                 { o with cancelRequestedAt := some time, cancelEffectiveAt := some eff,
                          cancelSeq := some q },
               pending := s.pending.insert ⟨eff, q⟩ (.cancel id),
               lastEffectiveAt := s.lastEffectiveAt.insert (s.bumpKeyOf o.holder) eff,
               nextIds := { s.nextIds with accept := max s.nextIds.accept (q + 1) } }
  | .orderCancelled id _ relCash relShares =>
    match s.order? id with
    | none => s
    | some o =>
      let s := s.modifyHolder o.holder fun h =>
        let h := { h with reservedCash := h.reservedCash - relCash }
        if relShares > 0 then h.setReserved o.symbol (h.reserved o.symbol - relShares) else h
      s.dropOrder o
  | .auctionScheduled kind sym _ clearAt =>
    match kind, sym with
    | .volatility, some x =>
      s.modifyInstrument x fun i =>
        { i with volatility := i.volatility.map ({ · with clearAt := some clearAt }) }
    | _, _ => { s with schedule := { s.schedule with clearAt := some clearAt } }
  | .auctionCleared id kind sym price vol _ _ _ =>
    let s := { s with nextIds := { s.nextIds with auction := max s.nextIds.auction (id + 1) } }
    let s := if kind == .volatility then s.modifyInstrument sym ({ · with volatility := none })
             else s
    match price with
    | some p =>
      if vol > 0 then
        let s := s.recordExecution sym { time, price := p, qty := vol, auctionId := some id }
        s.modifyInstrument sym fun i =>
          { i with staticRef := p, closePrice := if kind == .closing then some p else i.closePrice }
      else s
    | none => s
  | .tradeExecuted id sym p q _ _ =>
    let s := { s with nextIds := { s.nextIds with trade := max s.nextIds.trade (id + 1) } }
    s.recordExecution sym { time, price := p, qty := q, tradeId := some id }
  | .fill id holder sym side p q fee issueFee released =>
    let s := s.modifyHolder holder (Holder.applyFill side sym p q fee issueFee released)
    let s := s.modifyHolder HolderId.bank (Holder.creditCash (fee + issueFee))
    let s := if holder == HolderId.ipo && side == .sell then
        s.modifyCompany sym fun c => { c with ipoSold := c.ipoSold + q }
      else s
    let s := if holder == HolderId.fundamental && side == .buy then
        let hs := s.house
        { s with house := { hs with
            fundamentalBought := hs.fundamentalBought.insert sym (hs.fundamentalBought.getD sym 0 + q) } }
      else s
    match s.order? id with
    | none => s
    | some o =>
      let o' := { o with filled := o.filled + q, reservedCash := o.reservedCash - released }
      if o'.filled ≥ o'.quantity then s.dropOrder o
      else { s with orders := s.orders.insert id o' }
  | .volatilityInterruption sym _ va => s.modifyInstrument sym ({ · with volatility := some va })
  | .tradingHalted none _ =>
    { s with instruments := s.instruments.map fun _ i => { i with halted := true, volatility := none } }
  | .tradingHalted (some sym) _ =>
    s.modifyInstrument sym ({ · with halted := true, volatility := none })
  | .tradingResumed none =>
    { s with instruments := s.instruments.map fun _ i => { i with halted := false } }
  | .tradingResumed (some sym) => s.modifyInstrument sym ({ · with halted := false })
  | .worldDayStarted _ next => { s with schedule := { s.schedule with nextDay := next } }
  | .houseTurn next => { s with schedule := { s.schedule with nextHouseTurn := next } }
  | .prngAdvanced g => { s with prng := g }
  | .clockAdvanced _ => s
  | .houseOrderRejected .. => s
  | .houseDayStarted nav =>
    { s with house := { s.house with mmDayStartNav := nav, mmStopped := false, fundamentalBought := {} } }
  | .marketMakerStopped _ => { s with house := { s.house with mmStopped := true } }

/-- Apply one event (§5.1): total, no validation. -/
def apply (s : WorldState) (e : Event) : WorldState :=
  let s := applyBody s e.time e.body
  { s with seq := e.seq, time := max s.time e.time }

/-- Fold `apply` over events. -/
def applyAll (s : WorldState) (es : Array Event) : WorldState := es.foldl apply s

end WorldState
end Agora
