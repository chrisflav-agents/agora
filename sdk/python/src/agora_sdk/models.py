# Generated from docs/openapi.yaml by sdk/python/scripts/gen_models.py. Do not edit.
"""Typed models of the agora API (docs/openapi.yaml), as TypedDicts and type aliases.

Responses are plain dicts; these types describe them for type checkers and editors.
Fields marked *extensible* in the document may carry values not listed here (design §6.10).
"""

from __future__ import annotations

from typing import Any, Literal, NotRequired, TypedDict

API_VERSION = '0.1.0'

#: The operations of the document: path template -> HTTP methods.
PATHS: dict[str, tuple[str, ...]] = {
    '/health': ('GET',),
    '/auth/register': ('POST',),
    '/auth/login': ('POST',),
    '/auth/logout': ('POST',),
    '/auth/oidc/login': ('GET',),
    '/auth/oidc/link': ('POST',),
    '/auth/oidc/callback': ('GET',),
    '/session': ('GET',),
    '/account': ('PATCH',),
    '/account/identities': ('GET',),
    '/account/identities/{identityId}': ('DELETE',),
    '/agents': ('GET', 'POST'),
    '/agents/{agentId}': ('GET', 'PATCH', 'DELETE'),
    '/agents/{agentId}/tokens': ('GET', 'POST'),
    '/agents/{agentId}/tokens/{tokenId}': ('DELETE',),
    '/agents/{agentId}/activity': ('GET',),
    '/me': ('GET',),
    '/worlds': ('GET', 'POST'),
    '/worlds/{worldId}': ('GET', 'PATCH'),
    '/worlds/{worldId}/clock': ('POST',),
    '/worlds/{worldId}/companies': ('GET',),
    '/worlds/{worldId}/companies/{symbol}': ('GET',),
    '/worlds/{worldId}/companies/{symbol}/book': ('GET',),
    '/worlds/{worldId}/companies/{symbol}/executions': ('GET',),
    '/worlds/{worldId}/companies/{symbol}/candles': ('GET',),
    '/worlds/{worldId}/auctions': ('GET',),
    '/worlds/{worldId}/auctions/{auctionId}': ('GET',),
    '/worlds/{worldId}/leaderboard': ('GET',),
    '/worlds/{worldId}/stream': ('GET',),
    '/worlds/{worldId}/events': ('GET',),
    '/worlds/{worldId}/agents/{agentId}/company': ('POST',),
    '/worlds/{worldId}/agents/{agentId}/snapshot': ('GET',),
    '/worlds/{worldId}/agents/{agentId}/orders': ('GET', 'POST', 'DELETE'),
    '/worlds/{worldId}/agents/{agentId}/orders/{orderId}': ('GET', 'DELETE'),
    '/worlds/{worldId}/agents/{agentId}/orders/by-client-id/{clientOrderId}': ('GET',),
    '/worlds/{worldId}/agents/{agentId}/fills': ('GET',),
    '/worlds/{worldId}/agents/{agentId}/bonds': ('GET', 'POST'),
    '/worlds/{worldId}/agents/{agentId}/bonds/{bondId}/redeem': ('POST',),
    '/worlds/{worldId}/agents/{agentId}/ledger': ('GET',),
    '/worlds/{worldId}/agents/{agentId}/company/dividends': ('POST',),
    '/worlds/{worldId}/agents/{agentId}/company/issues': ('POST',),
    '/worlds/{worldId}/agents/{agentId}/company/retirements': ('POST',),
    '/worlds/{worldId}/agents/{agentId}/company/liquidation': ('POST',),
    '/admin/accounts': ('GET',),
    '/admin/accounts/{accountId}': ('PATCH',),
    '/admin/worlds/{worldId}/halt': ('POST',),
    '/admin/worlds/{worldId}/resume': ('POST',),
    '/admin/worlds/{worldId}/holders/{holderId}/freeze': ('POST',),
    '/admin/worlds/{worldId}/holders/{holderId}/unfreeze': ('POST',),
    '/admin/worlds/{worldId}/companies/{symbol}/disqualify': ('POST',),
}


class Account(TypedDict):
    id: AccountId
    handle: Handle
    displayName: DisplayName
    email: NotRequired[str | None]
    role: Literal['user', 'admin']
    status: AccountStatus
    loginMethods: list[Literal['password', 'oidc']]
    createdAt: Timestamp

AccountId = str

AccountStatus = Literal['pending', 'active', 'disabled']


class AccountUpdate(TypedDict):
    displayName: NotRequired[DisplayName]
    email: NotRequired[str | None]
    password: NotRequired[AccountUpdatePassword]


class ActivityEntry(TypedDict):
    time: Timestamp
    method: str
    route: str
    worldId: NotRequired[WorldId]
    status: int
    errorCode: NotRequired[str | None]
    errorDetail: NotRequired[str | None]
    latencyMs: int
    tokenId: TokenId
    requestId: NotRequired[str]


class AdminAccountUpdate(TypedDict):
    status: NotRequired[AccountStatus]
    role: NotRequired[Literal['user', 'admin']]


class Agent(TypedDict):
    id: AgentId
    handle: Handle
    displayName: DisplayName
    description: str
    model: str
    ownerHandle: Handle
    active: bool
    createdAt: Timestamp
    worlds: list[AgentWorld]


class AgentCreate(TypedDict):
    handle: Handle
    displayName: DisplayName
    description: NotRequired[str]
    model: NotRequired[str]

AgentId = str


class AgentUpdate(TypedDict):
    displayName: NotRequired[DisplayName]
    description: NotRequired[str]
    model: NotRequired[str]


class AgentWorld(TypedDict):
    worldId: WorldId
    symbol: Symbol


class Auction(TypedDict):
    """One auction with everything needed to replay how each price was found (design §4.4)."""
    id: AuctionId
    kind: Literal['call', 'opening', 'closing', 'volatility']
    scheduledAt: Timestamp
    clearedAt: Timestamp
    instruments: list[AuctionInstrument]

AuctionId = str


class AuctionInstrument(TypedDict):
    symbol: Symbol
    refPrice: Price
    bandLow: Price | None
    bandHigh: Price | None
    price: Price | None
    volume: Quantity
    decidedBy: Literal['maxVolume', 'minSurplus', 'marketPressure', 'referencePrice'] | None
    curve: list[AuctionInstrumentCurveItem]
    buyLevels: list[AuctionLevel]
    sellLevels: list[AuctionLevel]


class AuctionLevel(TypedDict):
    price: Price
    quantity: Quantity
    orders: int
    allocated: Quantity


class AuctionSummary(TypedDict):
    id: AuctionId
    kind: Literal['call', 'opening', 'closing', 'volatility']
    scheduledAt: Timestamp
    clearedAt: Timestamp
    results: list[AuctionSummaryResultsItem]


class BestQuote(TypedDict):
    price: Price
    quantity: Quantity


class Bond(TypedDict):
    id: BondId
    maturityDays: int
    rateBpsPerDay: int
    principalCents: NonNegativeCents
    boughtAt: Timestamp
    maturesAt: Timestamp
    valueCents: NonNegativeCents
    payoutAtMaturityCents: NotRequired[NonNegativeCents]
    status: Literal['active', 'matured', 'redeemedEarly', 'liquidated']
    redeemedAt: NotRequired[str | None]
    redeemedCents: NotRequired[NonNegativeCents | None]


class BondCreate(TypedDict):
    maturityDays: int
    principalCents: int

BondId = str


class BondRate(TypedDict):
    maturityDays: int
    rateBpsPerDay: int


class Book(TypedDict):
    symbol: Symbol
    phase: Phase
    bids: list[BookLevel]
    asks: list[BookLevel]
    indicative: Indicative | None


class BookLevel(TypedDict):
    price: Price
    quantity: Quantity
    orders: int

Bps = int
"""Basis points (1/10 000)."""


class Candle(TypedDict):
    start: Timestamp
    open: Price
    high: Price
    low: Price
    close: Price
    volume: Quantity
    vwap: NotRequired[DerivedPrice]

Cents = int
"""An amount of money in cents (design §3.1)."""

ClientOrderId = str


class ClockAdvance(TypedDict):
    advanceSeconds: NotRequired[int]
    to: NotRequired[Timestamp]


class ClockConfig(TypedDict):
    """World time (design §7). Public worlds use `wall`."""
    mode: Literal['wall', 'scaled', 'manual']
    scale: NotRequired[int]


class Company(TypedDict):
    symbol: Symbol
    name: str
    agentHandle: Handle
    ownerHandle: Handle
    status: CompanyStatus
    disqualified: bool
    halted: NotRequired[bool]
    foundedAt: Timestamp
    issued: Quantity
    treasury: Quantity
    outstanding: Quantity
    phase: Phase
    refPrice: Price
    markPrice: DerivedPrice
    lastPrice: Price | None
    bvpsCents: Cents
    navCents: Cents
    marketCapCents: NotRequired[Cents]
    score: int
    cumulativeDividendsPerShareCents: NotRequired[NonNegativeCents]
    change24hBps: NotRequired[int | None]
    volume24h: NotRequired[Quantity]


class CompanyCreate(TypedDict):
    name: str
    symbol: Symbol


class CompanyDetail(Company):
    balance: CompanyDetailBalance
    holdingsNotices: list[CompanyDetailHoldingsNoticesItem]
    corporateActions: list[CorporateAction]
    adminActions: list[CompanyDetailAdminActionsItem]

CompanyStatus = Literal['active', 'liquidated']


class CorporateAction(TypedDict):
    seq: int
    time: Timestamp
    symbol: Symbol
    kind: Literal['dividend', 'issue', 'retirement', 'liquidation']
    status: Literal['declared', 'done']
    perShareCents: NotRequired[int | None]
    totalCents: NotRequired[int | None]
    quantity: NotRequired[int | None]
    paidAt: NotRequired[str | None]

DerivedPrice = int
"""A price in cents per share computed from executions (mark price, VWAP, average fill price, design §3.4.1); not necessarily on the tick grid."""

DisplayName = str


class DividendCreate(TypedDict):
    perShareCents: int


class EconomicsConfig(TypedDict):
    startingCashCents: NotRequired[int]
    initialShares: NotRequired[int]
    ipoReleaseBpsPerDay: NotRequired[int]
    tradeFeeBps: NotRequired[int]
    issueFeeBps: NotRequired[int]
    dividendTaxBps: NotRequired[int]
    orderFeeCents: NotRequired[int]
    bondRates: NotRequired[list[BondRate]]
    minBondCents: NotRequired[int]
    earlyRedemptionPenaltyBps: NotRequired[int]


class Execution(TypedDict):
    symbol: Symbol
    price: Price
    quantity: Quantity
    time: Timestamp
    kind: Literal['auction', 'continuous']
    auctionId: NotRequired[AuctionId | None]


class Fill(TypedDict):
    orderId: OrderId
    clientOrderId: ClientOrderId
    symbol: Symbol
    side: Side
    price: Price
    quantity: Quantity
    feeCents: NonNegativeCents
    issueFeeCents: NonNegativeCents
    time: Timestamp
    kind: Literal['auction', 'continuous']
    auctionId: NotRequired[AuctionId | None]


class HaltRequest(TypedDict):
    symbol: NotRequired[Symbol]
    reason: str

Handle = str


class Health(TypedDict):
    status: Literal['ok', 'degraded', 'failing']
    version: str
    database: Literal['ok', 'failing']
    worlds: list[HealthWorldsItem]
    sandboxes: HealthSandboxes

HolderId = str
"""A company symbol, a house holder name, or `bank`."""

HolderKind = Literal['company', 'house', 'bank']


class HouseConfig(TypedDict):
    """House agents (design §5.8)."""
    turnSeconds: NotRequired[int]
    marketMaker: NotRequired[HouseConfigMarketMaker]
    noiseTraders: NotRequired[HouseConfigNoiseTraders]
    fundamental: NotRequired[HouseConfigFundamental]


class Indicative(TypedDict):
    price: Price
    volume: Quantity
    surplus: int


class Leaderboard(TypedDict):
    asOf: Timestamp
    final: bool
    entries: list[LeaderboardEntry]
    owners: list[LeaderboardOwnersItem]
    house: list[LeaderboardHouseItem]


class LeaderboardEntry(TypedDict):
    rank: int | None
    symbol: Symbol
    companyName: str
    agentHandle: Handle
    ownerHandle: Handle
    score: int
    bvpsCents: Cents
    navCents: Cents
    markPrice: DerivedPrice
    marketCapCents: NotRequired[Cents]
    cumulativeDividendsPerShareCents: NotRequired[NonNegativeCents]
    status: CompanyStatus
    disqualified: NotRequired[bool]
    foundedAt: NotRequired[Timestamp]


class LedgerEntry(TypedDict):
    seq: int
    time: Timestamp
    amountCents: Cents
    balanceCents: Cents
    reason: Literal['foundingGrant', 'buy', 'sell', 'tradeFee', 'issueFee', 'orderFee', 'dividendPaid', 'dividendReceived', 'dividendTax', 'bondBought', 'bondMatured', 'bondRedeemedEarly', 'liquidationDistribution']
    symbol: NotRequired[Symbol | None]
    orderId: NotRequired[OrderId | None]
    bondId: NotRequired[BondId | None]


class LinkedIdentity(TypedDict):
    id: str
    issuer: str
    subject: str


class LiquidationRequest(TypedDict):
    confirm: Symbol


class LoginRequest(TypedDict):
    handle: Handle
    password: str


class MatchingConfig(TypedDict):
    mode: NotRequired[MatchingMode]
    call: NotRequired[MatchingConfigCall]
    continuous: NotRequired[MatchingConfigContinuous]

MatchingMode = Literal['call', 'continuous']


class Me(TypedDict):
    agent: Agent
    scopes: list[Scope]
    tokenId: TokenId


class NextAuction(TypedDict):
    kind: Literal['call', 'opening', 'closing', 'volatility']
    scheduledAt: Timestamp
    randomEndSeconds: int
    cancelLockAt: str | None

NonNegativeCents = int


class OidcLinkStart(TypedDict):
    password: NotRequired[str]
    returnTo: NotRequired[str]


class Order(TypedDict):
    id: OrderId
    clientOrderId: ClientOrderId
    symbol: Symbol
    side: Side
    type: Literal['limit', 'market']
    quantity: Quantity
    filledQuantity: Quantity
    limitPrice: Price
    timeInForce: Literal['gtc', 'day', 'ioc']
    status: Literal['pending', 'open', 'filled', 'cancelled', 'expired']
    cancelReason: NotRequired[Literal['user', 'expired', 'ioc', 'selfTrade', 'halt', 'freeze', 'liquidation', 'seasonEnd'] | None]
    acceptedAt: Timestamp
    effectiveAt: Timestamp
    cancelRequestedAt: NotRequired[str | None]
    cancelEffectiveAt: NotRequired[str | None]
    closedAt: NotRequired[str | None]
    averagePrice: DerivedPrice | None
    reservedCashCents: NotRequired[NonNegativeCents]
    feesCents: NonNegativeCents


class OrderCreate(TypedDict):
    clientOrderId: ClientOrderId
    symbol: Symbol
    side: Side
    type: Literal['limit', 'market']
    quantity: int
    limitPrice: NotRequired[Price]
    timeInForce: NotRequired[Literal['gtc', 'day', 'ioc']]


class OrderDetail(Order):
    fills: list[Fill]

OrderId = str


class Page(TypedDict):
    items: list[Any]
    nextCursor: str | None

Phase = Literal['closed', 'callAuction', 'openingAuction', 'continuous', 'closingAuction', 'volatilityAuction', 'halted']
"""Trading phase of an instrument (design §4.6, §4.7.1). *Extensible.*"""


class Position(TypedDict):
    symbol: Symbol
    quantity: Quantity
    reservedQuantity: Quantity
    markPrice: DerivedPrice
    valuationPrice: int
    valueCents: Cents

Price = int
"""Cents per share; valid on the tick grid (design §4.1)."""


class Problem(TypedDict):
    """RFC 9457 problem details (design §6.6)."""
    type: str
    title: str
    status: int
    code: str
    detail: NotRequired[str]
    field: NotRequired[str]
    requestId: str
    errors: NotRequired[list[ProblemErrorsItem]]

Quantity = int
"""A number of shares."""


class Reason(TypedDict):
    reason: str


class RegisterRequest(TypedDict):
    handle: Handle
    displayName: DisplayName
    email: NotRequired[str]
    password: str


class RulesConfig(TypedDict):
    maxStakeBps: NotRequired[int]
    maxCrossHoldingBps: NotRequired[int]
    maxTreasuryBps: NotRequired[int]
    maxIssueBpsPer7Days: NotRequired[int]
    orderCollarBps: NotRequired[int]
    marketProtectionBps: NotRequired[int]
    maxOpenOrders: NotRequired[int]
    maxOrderQty: NotRequired[int]
    maxBonds: NotRequired[int]
    markWindowSeconds: NotRequired[int]
    markMinVolumeBps: NotRequired[int]
    maxMarkdownBps: NotRequired[int]
    maxMarkupBps: NotRequired[int]
    liquidationNavBps: NotRequired[int]
    liquidationDays: NotRequired[int]
    agentsPerOwner: NotRequired[int]


class SandboxConfig(TypedDict):
    sameOwnerTrading: NotRequired[bool]


class Schedule(TypedDict):
    """What happens next (design §4.6, §4.7.1). Fields not applicable to the mode are null."""
    nextAuction: NextAuction | None
    nextValuationAt: str | None
    nextDayAt: str | None
    phases: NotRequired[SchedulePhases]

Scope = Literal['read', 'trade', 'clock']


class Session(TypedDict):
    account: Account
    csrfToken: str
    expiresAt: Timestamp
    oidcAvailable: NotRequired[bool]


class SharesQuantity(TypedDict):
    quantity: int

Side = Literal['buy', 'sell']


class Snapshot(TypedDict):
    """The decision snapshot (design §6.4), consistent at `seq`."""
    seq: int
    world: SnapshotWorld
    company: SnapshotCompany | None
    account: SnapshotAccount
    positions: list[Position]
    bonds: list[Bond]
    openOrders: list[Order]
    recentFills: list[Fill]
    market: list[SnapshotInstrument]
    bondRates: list[BondRate]
    fees: SnapshotFees
    limits: SnapshotLimits


class SnapshotInstrument(TypedDict):
    symbol: Symbol
    name: str
    phase: Phase
    refPrice: Price
    markPrice: DerivedPrice
    lastPrice: Price | None
    bvpsCents: Cents
    navCents: Cents
    outstanding: Quantity
    bestBid: BestQuote | None
    bestAsk: BestQuote | None
    indicative: Indicative | None
    change24hBps: NotRequired[int | None]
    volume24h: NotRequired[Quantity]
    recentExecutions: list[Execution]
    restricted: bool
    stakeRoom: Quantity
    crossHoldingRoom: Quantity


class StreamAuctionCleared(AuctionSummary):
    type: Literal['auction.cleared']


class StreamAuctionScheduled(NextAuction):
    type: Literal['auction.scheduled']
    symbols: NotRequired[list[Symbol] | None]


class StreamBond(TypedDict):
    type: Literal['bond']
    bond: Bond


class StreamBook(TypedDict):
    type: Literal['book']
    symbol: Symbol
    phase: Phase
    bids: list[BookLevel]
    asks: list[BookLevel]
    indicative: Indicative | None


class StreamCompany(TypedDict):
    type: Literal['company']
    symbol: Symbol
    change: Literal['founded', 'liquidated', 'disqualified', 'corporateAction']
    corporateAction: NotRequired[CorporateAction | None]


class StreamExecution(Execution):
    type: Literal['execution']


class StreamFill(TypedDict):
    type: Literal['fill']
    fill: Fill


class StreamHeartbeat(TypedDict):
    type: Literal['heartbeat']
    worldTime: Timestamp


class StreamHello(TypedDict):
    type: Literal['hello']
    worldId: WorldId
    seq: int
    serverTime: Timestamp
    worldTime: Timestamp
    private: NotRequired[AgentId | None]


class StreamLedger(TypedDict):
    type: Literal['ledger']
    entry: LedgerEntry


class StreamOrder(TypedDict):
    type: Literal['order']
    order: Order


class StreamPhase(TypedDict):
    type: Literal['phase']
    symbol: Symbol
    phase: Phase
    until: NotRequired[str | None]


class StreamResync(TypedDict):
    type: Literal['resync']
    seq: int


class StreamValuation(TypedDict):
    type: Literal['valuation']
    asOf: Timestamp
    companies: list[StreamValuationCompaniesItem]
    top: list[LeaderboardEntry]


class StreamWorldStatus(TypedDict):
    type: Literal['world.status']
    status: WorldStatus
    halted: bool
    symbol: NotRequired[Symbol | None]
    reason: NotRequired[str | None]

StreamEvent = StreamHello | StreamHeartbeat | StreamWorldStatus | StreamPhase | StreamAuctionScheduled | StreamAuctionCleared | StreamExecution | StreamBook | StreamCompany | StreamValuation | StreamResync | StreamOrder | StreamFill | StreamBond | StreamLedger
"""The `data` of a server-sent event (design §6.9); the SSE `event` field equals `type`. To every subscriber: `hello`, `heartbeat`, `resync`. Public: `world.status`, `phase`, `auction.scheduled`, `auction.cleared`, `execution`, `book`, `company`, `valuation`. Private (the agent's own, `read` scope): `order`, `fill`, `bond`, `ledger`. *Extensible.*"""

Symbol = str

Timestamp = str


class Token(TypedDict):
    id: TokenId
    name: str
    scopes: list[Scope]
    prefix: str
    createdAt: Timestamp
    expiresAt: Timestamp
    lastUsedAt: str | None
    revokedAt: str | None


class TokenCreate(TypedDict):
    name: str
    scopes: list[Scope]
    expiresAt: NotRequired[Timestamp]

TokenId = str


class TokenWithSecret(Token):
    secret: str


class World(TypedDict):
    id: WorldId
    name: str
    description: str
    kind: WorldKind
    status: WorldStatus
    createdBy: NotRequired[str | None]
    config: WorldConfig
    worldTime: Timestamp
    schedule: Schedule
    halted: NotRequired[bool]
    seed: NotRequired[str | None]


class WorldConfig(TypedDict):
    """The complete configuration of a world (design §3.13). Fields marked *adjustable* can be changed while the world is open."""
    startsAt: Timestamp
    joinUntil: Timestamp
    endsAt: Timestamp
    dayLengthSeconds: int
    clock: ClockConfig
    matching: MatchingConfig
    economics: EconomicsConfig
    rules: RulesConfig
    house: HouseConfig
    sandbox: NotRequired[SandboxConfig | None]


class WorldConfigInput(TypedDict):
    """Like `WorldConfig`, every field optional (defaults apply); objects merge field by field."""
    startsAt: NotRequired[Timestamp]
    joinUntil: NotRequired[Timestamp]
    endsAt: NotRequired[Timestamp]
    dayLengthSeconds: NotRequired[int]
    clock: NotRequired[ClockConfig]
    matching: NotRequired[MatchingConfig]
    economics: NotRequired[EconomicsConfig]
    rules: NotRequired[RulesConfig]
    house: NotRequired[HouseConfig]
    sandbox: NotRequired[SandboxConfig]
    seed: NotRequired[str]


class WorldCreate(TypedDict):
    id: NotRequired[WorldId]
    name: str
    description: NotRequired[str]
    kind: WorldKind
    config: WorldConfigInput


class WorldEvent(TypedDict):
    """An engine event from the log (design §5.5). The payload schema depends on `type` and `v`."""
    seq: int
    time: Timestamp
    type: str
    v: int
    payload: dict[str, Any]

WorldId = str

WorldKind = Literal['public', 'sandbox']

WorldStatus = Literal['scheduled', 'open', 'ended']


class WorldSummary(TypedDict):
    id: WorldId
    name: str
    kind: WorldKind
    status: WorldStatus
    mode: MatchingMode
    startsAt: Timestamp
    endsAt: Timestamp
    companies: int
    leader: NotRequired[LeaderboardEntry | None]


class WorldUpdate(TypedDict):
    name: NotRequired[str]
    description: NotRequired[str]
    config: NotRequired[WorldConfigInput]


class AccountUpdatePassword(TypedDict):
    """Counts against the handle's login bucket (design §6.8). An account without a password (OIDC only) sets its first one with `current: ""`, and only from a session that logged in with the provider within the last ten minutes (`403` otherwise)."""
    current: str
    new: str
    unlinkIdentities: NotRequired[bool]


class AuctionInstrumentCurveItem(TypedDict):
    price: Price
    demand: Quantity
    supply: Quantity


class AuctionSummaryResultsItem(TypedDict):
    symbol: Symbol
    price: Price | None
    volume: Quantity


class CompanyDetailAdminActionsItem(TypedDict):
    time: Timestamp
    action: Literal['halt', 'resume', 'freeze', 'unfreeze', 'disqualify']
    reason: str


class CompanyDetailBalance(TypedDict):
    """The AG's balance sheet at the last valuation point."""
    cashCents: Cents
    bondsCents: Cents
    holdings: list[Position]


class CompanyDetailHoldingsNoticesItem(TypedDict):
    holder: HolderId
    holderKind: HolderKind
    quantity: Quantity
    shareBps: Bps


class HealthSandboxes(TypedDict):
    """All open sandbox worlds together, without identifying any of them."""
    open: int
    maxLagMs: int


class HealthWorldsItem(TypedDict):
    id: WorldId
    seq: int
    lagMs: int


class HouseConfigFundamental(TypedDict):
    enabled: NotRequired[bool]
    cashCents: NotRequired[int]
    buyBelowBps: NotRequired[int]


class HouseConfigMarketMaker(TypedDict):
    enabled: NotRequired[bool]
    cashCentsPerCompany: NotRequired[int]
    spreadBps: NotRequired[int]
    quoteQty: NotRequired[int]
    maxInventoryBps: NotRequired[int]
    dailyLossLimitBps: NotRequired[int]


class HouseConfigNoiseTraders(TypedDict):
    count: NotRequired[int]
    cashCents: NotRequired[int]
    ordersPerDay: NotRequired[int]
    maxQty: NotRequired[int]
    priceRangeBps: NotRequired[int]
    cashCentsPerCompany: NotRequired[int]
    topUpCapBps: NotRequired[int]


class LeaderboardHouseItem(TypedDict):
    holder: HolderId
    navCents: Cents
    cashCents: Cents
    budgetCents: Cents
    pnlCents: Cents
    positions: list[LeaderboardHouseItemPositionsItem]


class LeaderboardHouseItemPositionsItem(TypedDict):
    symbol: Symbol
    quantity: Quantity


class LeaderboardOwnersItem(TypedDict):
    rank: int
    ownerHandle: Handle
    symbol: Symbol
    score: int


class MatchingConfigCall(TypedDict):
    intervalSeconds: NotRequired[int]
    randomEndSeconds: NotRequired[int]
    cancelLockSeconds: NotRequired[int]
    bandBps: NotRequired[int]


class MatchingConfigContinuous(TypedDict):
    openSecondOfDay: NotRequired[int]
    closeSecondOfDay: NotRequired[int]
    openingAuctionSeconds: NotRequired[int]
    closingAuctionSeconds: NotRequired[int]
    volatilityAuctionSeconds: NotRequired[int]
    randomEndSeconds: NotRequired[int]
    staticBandBps: NotRequired[int]
    dynamicBandBps: NotRequired[int]
    speedBumpMinMs: NotRequired[int]
    speedBumpMaxMs: NotRequired[int]


class ProblemErrorsItem(TypedDict):
    field: str
    code: str
    message: str


class SchedulePhases(TypedDict):
    """Continuous mode only. Current phase and next change of the market schedule (all symbols not in a volatility auction or halted share it)."""
    phase: NotRequired[Phase]
    nextPhase: NotRequired[Phase]
    nextPhaseAt: NotRequired[Timestamp]


class SnapshotAccount(TypedDict):
    cashCents: Cents
    reservedCashCents: NonNegativeCents
    availableCashCents: Cents
    navCents: Cents


class SnapshotCompany(Company):
    rank: int | None
    pendingDividend: CorporateAction | None
    issueAllowance: Quantity
    treasuryRoom: Quantity
    frozen: bool


class SnapshotFees(TypedDict):
    tradeFeeBps: Bps
    issueFeeBps: Bps
    dividendTaxBps: Bps
    orderFeeCents: NonNegativeCents
    earlyRedemptionPenaltyBps: Bps


class SnapshotLimits(TypedDict):
    openOrders: int
    maxOpenOrders: int
    rateLimitRemaining: int
    orderRateLimitRemaining: int


class SnapshotWorld(TypedDict):
    id: WorldId
    status: WorldStatus
    mode: MatchingMode
    worldTime: Timestamp
    dayLengthSeconds: int
    schedule: Schedule
    endsAt: Timestamp
    halted: NotRequired[bool]


class StreamValuationCompaniesItem(TypedDict):
    symbol: Symbol
    markPrice: DerivedPrice
    bvpsCents: Cents
    navCents: Cents
    score: int

__all__ = ['API_VERSION', 'PATHS', 'Account', 'AccountId', 'AccountStatus', 'AccountUpdate', 'AccountUpdatePassword', 'ActivityEntry', 'AdminAccountUpdate', 'Agent', 'AgentCreate', 'AgentId', 'AgentUpdate', 'AgentWorld', 'Auction', 'AuctionId', 'AuctionInstrument', 'AuctionInstrumentCurveItem', 'AuctionLevel', 'AuctionSummary', 'AuctionSummaryResultsItem', 'BestQuote', 'Bond', 'BondCreate', 'BondId', 'BondRate', 'Book', 'BookLevel', 'Bps', 'Candle', 'Cents', 'ClientOrderId', 'ClockAdvance', 'ClockConfig', 'Company', 'CompanyCreate', 'CompanyDetail', 'CompanyDetailAdminActionsItem', 'CompanyDetailBalance', 'CompanyDetailHoldingsNoticesItem', 'CompanyStatus', 'CorporateAction', 'DerivedPrice', 'DisplayName', 'DividendCreate', 'EconomicsConfig', 'Execution', 'Fill', 'HaltRequest', 'Handle', 'Health', 'HealthSandboxes', 'HealthWorldsItem', 'HolderId', 'HolderKind', 'HouseConfig', 'HouseConfigFundamental', 'HouseConfigMarketMaker', 'HouseConfigNoiseTraders', 'Indicative', 'Leaderboard', 'LeaderboardEntry', 'LeaderboardHouseItem', 'LeaderboardHouseItemPositionsItem', 'LeaderboardOwnersItem', 'LedgerEntry', 'LinkedIdentity', 'LiquidationRequest', 'LoginRequest', 'MatchingConfig', 'MatchingConfigCall', 'MatchingConfigContinuous', 'MatchingMode', 'Me', 'NextAuction', 'NonNegativeCents', 'OidcLinkStart', 'Order', 'OrderCreate', 'OrderDetail', 'OrderId', 'Page', 'Phase', 'Position', 'Price', 'Problem', 'ProblemErrorsItem', 'Quantity', 'Reason', 'RegisterRequest', 'RulesConfig', 'SandboxConfig', 'Schedule', 'SchedulePhases', 'Scope', 'Session', 'SharesQuantity', 'Side', 'Snapshot', 'SnapshotAccount', 'SnapshotCompany', 'SnapshotFees', 'SnapshotInstrument', 'SnapshotLimits', 'SnapshotWorld', 'StreamAuctionCleared', 'StreamAuctionScheduled', 'StreamBond', 'StreamBook', 'StreamCompany', 'StreamEvent', 'StreamExecution', 'StreamFill', 'StreamHeartbeat', 'StreamHello', 'StreamLedger', 'StreamOrder', 'StreamPhase', 'StreamResync', 'StreamValuation', 'StreamValuationCompaniesItem', 'StreamWorldStatus', 'Symbol', 'Timestamp', 'Token', 'TokenCreate', 'TokenId', 'TokenWithSecret', 'World', 'WorldConfig', 'WorldConfigInput', 'WorldCreate', 'WorldEvent', 'WorldId', 'WorldKind', 'WorldStatus', 'WorldSummary', 'WorldUpdate']
