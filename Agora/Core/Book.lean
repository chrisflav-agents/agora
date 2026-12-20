import Agora.Core.State

/-!
# Order books (§4.7.2, §4.9)

Each instrument keeps its open orders per side in a `TreeMap BookKey OrderId`: best price first,
then earliest `effectiveAt`, then acceptance order. Quantities are read from the order map.
-/

namespace Agora

open Std

namespace Instrument

def addOrder (i : Instrument) (o : Order) : Instrument :=
  match o.side with
  | .buy => { i with bids := i.bids.insert (BookKey.ofOrder o) o.id }
  | .sell => { i with asks := i.asks.insert (BookKey.ofOrder o) o.id }

def removeOrder (i : Instrument) (o : Order) : Instrument :=
  match o.side with
  | .buy => { i with bids := i.bids.erase (BookKey.ofOrder o) }
  | .sell => { i with asks := i.asks.erase (BookKey.ofOrder o) }

/-- Order ids of one side, in priority order. -/
def side (i : Instrument) (s : Side) : List OrderId :=
  match s with
  | .buy => i.bids.values
  | .sell => i.asks.values

def bestBid (i : Instrument) : Option Nat := i.bids.minKey?.map (fun k => (-k.price).toNat)
def bestAsk (i : Instrument) : Option Nat := i.asks.minKey?.map (fun k => k.price.toNat)

/-- Whether best bid ≥ best ask. -/
def crossed (i : Instrument) : Bool :=
  match i.bestBid, i.bestAsk with
  | some b, some a => b ≥ a
  | _, _ => false

end Instrument

/-- An aggregated price level of the public book (§4.9). -/
structure Level where
  price : Nat
  quantity : Nat
  orders : Nat
  deriving Repr, BEq, Inhabited

/-- The aggregated book of one side, best first, at most `depth` levels. -/
def aggregateLevels (orders : List Order) (depth : Nat) : Array Level := Id.run do
  let mut out : Array Level := #[]
  for o in orders do
    match out.back? with
    | some l =>
      if l.price == o.limit then
        out := out.pop.push { l with quantity := l.quantity + o.remaining, orders := l.orders + 1 }
      else
        if out.size ≥ depth then break
        out := out.push { price := o.limit, quantity := o.remaining, orders := 1 }
    | none =>
      if depth = 0 then break
      out := out.push { price := o.limit, quantity := o.remaining, orders := 1 }
  return out

end Agora
