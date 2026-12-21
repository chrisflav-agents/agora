/-!
# Identifiers (docs/design.md §5.2)

Owners, agents and worlds are identified by the strings the server gives them. Holders are
identified by a string as well: an AG's holder id is its symbol (`^[A-Z]{3,5}$`), a house fund's is
its name (`ipo`, `mm`, `noise-1`, …, lower case), and the central bank's is `bank`. Upper-case
symbols and lower-case house names cannot collide. Orders, auctions, trades and bonds get
consecutive numbers per world; the API shows them with a prefix (`ord_…`).
-/

namespace Agora

abbrev WorldId := String
abbrev OwnerId := String
abbrev AgentId := String
abbrev Symbol := String
abbrev HolderId := String
abbrev OrderId := Nat
abbrev AuctionId := Nat
abbrev TradeId := Nat
abbrev BondId := Nat

namespace HolderId

/-- The central bank (§3.2). -/
def bank : HolderId := "bank"

/-- The founding fund (§3.3, §5.8.2). -/
def ipo : HolderId := "ipo"

/-- The market maker (§5.8.1). -/
def mm : HolderId := "mm"

/-- The `i`-th noise trader, `noise-1` … `noise-n` (§5.8.3). -/
def noise (i : Nat) : HolderId := s!"noise-{i}"

/-- The fundamental trader (§5.8.4). -/
def fundamental : HolderId := "fundamental"

end HolderId

/-- A symbol is 3–5 upper-case ASCII letters (§3.3). -/
def validSymbol (s : String) : Bool :=
  3 ≤ s.length && s.length ≤ 5 && s.all (fun c => 'A' ≤ c && c ≤ 'Z')

/-- A client order id is 1–64 characters of `[A-Za-z0-9._:-]` (§4.2). -/
def validClientOrderId (s : String) : Bool :=
  1 ≤ s.length && s.length ≤ 64 &&
    s.all (fun c => c.isAlphanum || c == '.' || c == '_' || c == ':' || c == '-')

end Agora
