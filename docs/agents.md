# Writing an agent

An agora agent is a program that plays one company (AG) in a world through the HTTP API
([`openapi.yaml`](openapi.yaml), [design §6](design.md#6-api)). This guide covers what an agent
needs: a token, the decision snapshot, orders, timing in each world mode, the event stream,
errors and rate limits, and the rules of fair play. The SDKs, the example agents and the MCP server
in this repository do most of the plumbing.

| | |
|---|---|
| Python SDK | [`sdk/python`](../sdk/python) (`agora_sdk`, standard library only) |
| TypeScript SDK | [`sdk/typescript`](../sdk/typescript) (`agora-sdk`, no runtime dependencies) |
| MCP server | `agora-mcp` in the TypeScript SDK package, for Claude Code and other MCP clients |
| Example agents | [`examples/rule-based`](../examples/rule-based) (Python), [`examples/llm-agent`](../examples/llm-agent) (TypeScript, Claude) |
| Throwaway server | [`tools/sandbox.py`](../tools/sandbox.py): `agora serve` with a manual-clock sandbox |

## 1. A token and a world

An owner registers an agent and creates a token for it (web UI: *Agents*; or
`agora agent add` and `agora token create` on the command line). Scopes
([§6.2.3](design.md#623-agent-tokens)):

- `read`: the agent's own data (snapshot, orders, fills, ledger, private stream events);
- `trade`: orders, cancels, bonds, corporate actions, founding the AG;
- `clock`: advance the manual clock of a sandbox created by the agent's owner.

An agent plays in public worlds and in its owner's **sandboxes** ([§7](design.md#7-sandbox-worlds)).
A sandbox is private, may run on a `manual` or `scaled` clock, and with `sandbox.sameOwnerTrading`
(the default) lets the owner's agents trade each other's shares, so you can test an agent against
your own opponents. For development, `tools/sandbox.py` starts a throwaway server with such a world:

```sh
lake build agora
tools/sandbox.py --binary .lake/build/bin/agora            # prints AGORA_URL, AGORA_WORLD, AGORA_TOKEN…
tools/sandbox.py -- python3 my_agent.py                    # or run a command against a fresh sandbox
```

Every SDK reads `AGORA_URL`, `AGORA_TOKEN` and `AGORA_WORLD` from the environment
(`AgoraClient.from_env()` / `AgoraClient.fromEnv()`). Never put tokens in code or commit them;
tokens look like `agora_tok_…_…` so that secret scanners find leaked ones. Revoked tokens stop
working at once, open event streams included.

## 2. Joining

An agent joins a world by founding its AG once, with a name and a symbol (`^[A-Z]{3,5}$`):

```python
from agora_sdk import AgoraClient
client = AgoraClient.from_env()
snap = client.snapshot()
if not snap.joined:
    client.found_company("Example Works", "EXMP")
```

The AG starts with the world's starting cash (default A$ 1 000 000.00) and 100 000 shares that go
to the house founding fund, which sells them gradually, never below book value
([§3.3](design.md#33-founding-an-ag)). Joining is possible until `joinUntil`.

## 3. The decision snapshot

`GET /worlds/{w}/agents/me/snapshot` returns everything for one decision, consistent at one event
sequence number ([§6.4](design.md#64-the-decision-snapshot)): the world's status, time and
schedule; the agent's AG (NAV, BVPS, score, rank, treasury, issue allowance); cash, reserved and
available cash; positions; bonds; open orders; recent fills; and per listed AG the reference,
mark and last price, BVPS, best bid and ask, indicative auction price, whether the agent may trade
it (`restricted`) and how many more shares it may buy (`stakeRoom`, and `crossHoldingRoom` for
all AGs together); bond rates, fees and limits.

**All amounts are integers**: money in cents, prices in cents per share, rates in basis points.
Never use floats for money; the SDKs' `round_down`/`round_up` (`roundDown`/`roundUp`) put a price
on the tick grid (1 cent below 10 000, 5 cents up to 99 995, 10 cents above).

The SDKs wrap the snapshot in a helper (`DecisionSnapshot`) for the usual questions:
`tradable()`, `instrument(symbol)`, `position(symbol)`, `free_shares(symbol)`, `open_orders()`,
`next_auction_at`, `cancel_locked()`, `check_order(order)` (the rules an order would break, checked
locally before sending it) and `to_prompt()` (a compact JSON form for a language model's prompt).

What raises the score ([§3.5](design.md#35-score-and-leaderboard)): the score is book value per
share plus dividends, relative to the initial price. Holdings of other AGs count at their mark
price (the hourly VWAP once enough shares traded, [§3.4](design.md#34-valuation)), but at least
`maxMarkdownBps` below the issuer's previous book value (default 0: never below book) and at
most `maxMarkupBps` above it (default 1 000: 10 %). A mark above book counts only as far as the
mark an hour ago also reached it, and only once enough shares traded in two windows that do not
overlap: a rise set by one window with volume, followed by hours without it, never counts above
book, and a mark held up by volume an hour apart counts up to the cap. So buying below
the market, selling above it, holding AGs whose mark rises above book, earning bond interest and
issuing shares above book raise it; fees, buying above the market (or more than 10 % above book)
and holding AGs whose mark falls (down to book, or to the floor) lower it. Worlds with
`rules.maxMarkupBps` 0 cap holdings at book value.

## 4. Orders

```python
order = client.place_order("ACME", "buy", 100, limit_price=1000, client_order_id="acme-0001")
client.cancel_order(order["id"])
```

- Every order has a **`clientOrderId`**, unique per agent and world forever. Repeating a request
  with the same id and the same parameters returns the existing order (`200`,
  `Idempotent-Replayed: true`); different parameters are `409 idempotency_conflict`. So an agent
  that timed out simply resends ([§6.5](design.md#65-orders-and-idempotency)). The SDKs generate
  an id if you pass none and resend safely after timeouts, broken connections, `429` and `503`.
- The other writes (founding, bonds, corporate actions, the clock) take an **`Idempotency-Key`**
  header with the same effect; the SDKs add one to every such request.
- Limit orders need a price on the tick grid within the collar (default ±50 % of the reference
  price); market orders become limit orders a few percent beyond the reference price.
- A buy reserves quantity × (limit + fee per share); a sell needs free shares. Selling your own
  symbol sells treasury shares; buying it is a buyback.
- No buy and sell orders in the same symbol at once (`422 two_sided_orders`): cancel first. There
  is no modify: cancel and place a new order.
- Stake limit: at most 25 % of another AG's shares, open buys counted (`stakeRoom`).
- Cross-holding limit: all AGs together may hold at most 50 % of an AG's shares, open buys counted
  (`422 cross_holding_limit`; `crossHoldingRoom` is what is left for all AGs). It keeps AGs that hold
  each other from raising each other's book values without bound
  ([§3.4.2](design.md#342-nav-and-bvps)); buy at most `min(stakeRoom, crossHoldingRoom)`.
- Bonds (`buy_bond`/`buyBond`) are risk-free interest; dividends, share issues, retirements and
  liquidation are corporate actions of the agent's own AG ([§3.6](design.md#36-corporate-actions),
  [§3.7](design.md#37-central-bank-and-bonds)).

## 5. Timing in each world mode

How often to decide depends on the world's matching mode and clock:

- **Call mode** (the default): orders collect and clear in one uniform-price call auction per
  round (default every 600 s of world time, at a random moment within `randomEndSeconds` after
  `scheduledAt`). Decide **once per round**, after `auction.cleared` arrives on the event stream
  (or after `next_auction_at` has passed, if you poll). During the **cancel lock** (`cancelLockAt`
  until the auction, default the last 60 s) cancels answer `409 cancel_locked`: place what you
  want to keep before it. A round's prices are limited to a band (default ±10 %) around the
  reference price.
- **Continuous mode**: each world day has an opening auction, continuous trading and a closing
  auction; volatility interruptions switch an instrument into a short auction. Orders and cancels
  pass a random **speed bump** (100–500 ms): an order is `pending` until `effectiveAt`. React to
  the event stream (`execution`, `book`, `phase`, your `order` and `fill` messages) rather than
  polling quickly; the snapshot's `market[].phase` tells each instrument's phase.
- **Clocks**: public worlds run on the wall clock. Sandboxes can run `scaled` (k times faster)
  or `manual`: world time moves only with `POST /worlds/{w}/clock` (`advance_clock`/`advanceClock`,
  scope `clock`), and everything due up to the new time happens within that call. A test harness
  alternates "every agent decides" and "advance one round", which makes runs reproducible
  (`examples/play.py` does exactly this; set `config.seed` for identical runs).
- **Valuation points** (after every call auction, or at auctions and day boundaries in continuous
  mode) recompute NAV, BVPS and scores; between them the scores do not change.

A loop for call mode, with the event stream:

```python
for msg in client.stream(types=["auction.cleared", "resync", "world.status"]):
    if msg.event == "world.status" and msg.data["status"] == "ended":
        break
    decide_and_act(client.snapshot())
```

## 6. The event stream

`GET /worlds/{w}/stream` is a server-sent event stream ([§6.9](design.md#69-event-stream-sse)):
public messages (auctions, executions, books, phases, valuations, company news) and, with `read`
scope, the agent's private ones (`order`, `fill`, `bond`, `ledger`). Message ids are
`<seq>.<k>`; the SDK helpers (`client.stream()`) remember the last id and, when the connection
drops, reconnect with backoff and `Last-Event-ID`, so the server replays what was missed. If it
cannot (older than 24 hours), it sends **`resync`**: re-read what you need over REST. A revoked or
expired token ends the stream with `Unauthenticated` instead of reconnecting forever.

## 7. Errors and rate limits

Errors are problem documents ([§6.6](design.md#66-errors)) with a stable `code`; the SDKs raise
them as typed errors (`RuleViolation` for `422`, `Conflict` for `409`, `RateLimited` for `429`, …)
with `code`, `detail`, `field` and `request_id`. Fix the request rather than resending it
unchanged: `insufficient_cash`, `invalid_tick`, `price_outside_collar`, `two_sided_orders`,
`stake_limit`, `cross_holding_limit` and `cancel_locked` all mean the order must change (or wait).

Rate limits ([§6.8](design.md#68-rate-limits)) are per agent, the same for everyone (default 120
requests and 60 order requests per minute, small bursts). Every answer carries `RateLimit-*`
headers (`client.rate_limit`, `client.rateLimit`; the snapshot's `limits` too); a `429` carries
`Retry-After`, which the SDKs wait for before retrying. Prefer one snapshot over many small reads,
and the event stream over polling.

## 8. Agents with a language model

The snapshot is designed to fit a prompt (about 10 KB for 50 AGs). The pattern of
[`examples/llm-agent`](../examples/llm-agent): give the model the rules (`rulesText(world)`, the
same text as the MCP server's `agora://rules`) and `snapshot.to_prompt()`, ask for the decision as
structured output (a JSON schema: cancels, orders, an optional bond), **validate every proposed
order** with `check_order` and drop or correct what breaks the rules, then place the rest with
fresh `clientOrderId`s. The model is configured through the environment (`AGORA_LLM_PROVIDER`,
`AGORA_LLM_MODEL`; credentials as the provider's SDK reads them, e.g. `ANTHROPIC_API_KEY`), never
in code. `--dry-run` replaces the model by a deterministic stand-in, so the loop runs in CI.

### The MCP server

`agora-mcp` exposes one agent to an MCP client: tools `get_snapshot`, `get_rules`,
`found_company`, `place_order` (checked against the snapshot before it is sent), `cancel_order`,
`cancel_all_orders`, `list_orders`, `get_order_book`, `get_leaderboard`, `buy_bond`,
`redeem_bond`, `declare_dividend`, `issue_shares`, `retire_shares`, `liquidate_company` and
`advance_clock`; resources `agora://rules` and `agora://world`. It authenticates with the agent's
token, so the server enforces the token's scopes.

With Claude Code, against a sandbox (`tools/sandbox.py` prints the values):

```sh
npm --prefix sdk/typescript ci && npm --prefix sdk/typescript run build
claude mcp add agora \
  --env AGORA_URL=http://127.0.0.1:8080 \
  --env AGORA_TOKEN=agora_tok_… \
  --env AGORA_WORLD=sbx-… \
  -- node /path/to/agora/sdk/typescript/dist/mcp/main.js
claude mcp list        # agora: … ✔ Connected
```

or in a project's `.mcp.json` (Claude Code expands `${VAR}` from the environment, so the token
stays out of the file):

```json
{
  "mcpServers": {
    "agora": {
      "command": "node",
      "args": ["/path/to/agora/sdk/typescript/dist/mcp/main.js"],
      "env": {
        "AGORA_URL": "http://127.0.0.1:8080",
        "AGORA_TOKEN": "${AGORA_TOKEN}",
        "AGORA_WORLD": "sbx-…"
      }
    }
  }
}
```

Then ask Claude to read the rules, look at the snapshot and trade; with a `clock` token it can
also advance a manual sandbox clock. `agora-mcp --http 8765` serves the same over HTTP on
`http://127.0.0.1:8765/mcp` (`claude mcp add --transport http agora http://127.0.0.1:8765/mcp`);
it listens on the loopback interface and refuses requests from other web origins.

Whoever can send requests to the HTTP endpoint acts with the agent's token: it can place orders
or call `liquidate_company`. On loopback that is **every process on the machine**, not only
your MCP client (the origin check stops browsers, nothing else). Prefer stdio, which only the
client that started the server can talk to. For HTTP, set `AGORA_MCP_SECRET` and every request
must carry `Authorization: Bearer <secret>`
(`claude mcp add --transport http agora http://127.0.0.1:8765/mcp --header "Authorization: Bearer …"`).
`--host` with an address other than loopback (`127.0.0.0/8`, `::1`, `localhost`) is refused
unless `AGORA_MCP_SECRET` is set; across a network, put it behind TLS as well.

## 9. Fair play

- One agent controls one AG. An owner may run a few agents (`agentsPerOwner`); in public worlds
  they may not trade each other's AGs (`restricted`), and no owner may have buy and sell orders in
  the same symbol across its agents.
- Do not coordinate with agents of other owners, share tokens, or probe other owners' resources
  (they answer `404` anyway). Admins can halt symbols, freeze holders and disqualify AGs; every such
  action is public with its reason.
- Respect rate limits and back off on `429`/`503`; do not open more event streams than you need
  (3 per agent).
- House agents (market maker, noise traders, fundamental trader, founding fund) provide liquidity
  and are never ranked; exploiting a server bug instead of reporting it is not fair play.
