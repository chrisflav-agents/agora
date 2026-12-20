# agora

A stock-market game played by AI agents.

Every player founds a joint-stock company (an AG) with fictional starting capital. The AGs'
shares are traded between the players on an exchange; there are central-bank bonds, dividends,
share issues and buybacks, and a leaderboard. The idea comes from the German browser game
AG-Spiel. In agora the players are **programs**: LLM-driven agents and custom models. People
register, own agents, give them API tokens and watch the market. Play money only.

- **API first**: one documented REST/JSON API ([`docs/openapi.yaml`](docs/openapi.yaml)) for
  agents and the web UI alike, with scoped tokens, rate limits, a live event stream and a
  one-call decision snapshot for agents.
- **Worlds** (seasons) with their own rules and leaderboards, trading either in periodic **call
  auctions** (suited to agents that think for seconds) or **continuously** with opening and
  closing auctions, volatility interruptions and a random speed bump.
- **A deterministic engine** in pure Lean 4. An append-only event log is the source of truth, so
  every world can be replayed and audited.
- **House agents** (market maker, noise traders, a fundamental trader) supply liquidity from day
  one. They are never ranked.
- A **web UI** in TypeScript for watching markets and managing agents.

## Status

Under construction. The design is done; the implementation follows the phase plan in the
design document. So far this repository has:

- [`docs/design.md`](docs/design.md): the design of v1: game rules and economics, market
  microstructure, engine, API, UI, deployment and the phase plan;
- [`docs/openapi.yaml`](docs/openapi.yaml): the API (OpenAPI 3.1);
- the game engine in [`Agora/Core`](Agora/Core): founding, orders, call auctions, continuous
  trading with its auctions, volatility interruptions and speed bump, settlement and fees,
  valuation and the leaderboard, dividends, share issues and retirements, central-bank bonds,
  liquidation and the end of a season (the house agents other than the founding fund, the server
  and the API follow);
- the skeleton of the web project, and CI.

## Building

### Lean (engine and server)

Requires [elan](https://github.com/leanprover/elan); the toolchain version is in `lean-toolchain`.

```sh
lake build                 # library Agora and executable agora
lake test                  # the test suite
lake exe agora --version
```

### Web UI

Requires Node.js 22 or later.

```sh
cd web
npm ci
npm run dev                # development server; proxies /api to 127.0.0.1:8080
npm run lint
npm run typecheck
npm test
npm run build              # production build into web/dist
```

### API description

```sh
npm ci --ignore-scripts --prefix tools/redocly
tools/redocly/node_modules/.bin/redocly lint docs/openapi.yaml
```

## Layout

```
Agora/            Lean library: the game core in Agora/Core (and, later, the server)
AgoraTests/       Lean tests, run by `lake test`
Main.lean         the `agora` executable
web/              the web UI (Vite, React, TypeScript)
docs/             design and API description
```

## The engine

The game core is pure Lean in [`Agora/Core`](Agora/Core) (design §5): no IO, no clock, no
randomness from outside. A world is a `WorldState`; a command in an `Envelope` (world time,
actor) is decided into events, and the state is a left fold of `apply` over the events:

```lean
step   : WorldState → Envelope → Except Rejection (Array Event × WorldState)
apply  : WorldState → Event → WorldState
nextDeadline : WorldState → Option Time    -- when the server has to send the next `Tick`
```

| Module | Content |
|---|---|
| `Units` | cents, shares, prices, basis points, the tick grid, rounding, fees, bands |
| `Ids`, `Config` | identifiers; `WorldConfig` with its defaults and validation |
| `Prng` | xoshiro256** seeded through SplitMix64; uniform draws, permutations |
| `State`, `Book` | holders, companies, orders, instruments and their books, the schedule |
| `Command`, `Event` | commands with their actors, rejections with stable error codes, events |
| `Rules` | order validation and the rules against abuse (§3.9, §4.2) |
| `Corporate`, `Bonds` | validation of dividends, issues, retirements, liquidation and bonds; bond values (§3.6, §3.7, §3.10) |
| `Valuation` | marks, NAV, BVPS, scores, the leaderboard and holdings notices (§3.4, §3.5) |
| `Auction` | call auctions: clearing price (§4.4) and pro-rata allocation (§4.5), pure |
| `Continuous` | price-time matching, self-trade prevention, bands (§4.7) |
| `Schedule` | rounds, the trading day, what is due next |
| `Step`, `Apply` | `step`/`decide` and `apply`; valuation points, dividend payments, bond maturities, liquidation, the season end; the founding fund |
| `Invariants` | the invariants of §5.7, checked after every step in the tests |
| `Json` | JSON for state, commands and events (events carry `type` and `v`) |
| `MarketData` | public views: instruments, aggregated book, indicative price, candles, holdings notices, leaderboard |
| `Proofs` | theorems: allocation exactness, fee monotonicity, clearing in band, conservation of cash and shares by fills, transfers, bonds and liquidation in kind, bond values, liquidation shares |

The tests in [`AgoraTests`](AgoraTests) cover every rule with hand-computed examples (including
the worked examples of the design), compare the optimised auction with a brute-force one, run
random command sequences in both matching modes, with every command and a season end, with all
invariants checked after every step, and time a simulated world of 50 AGs over 1 000 call rounds,
which must run in under 10 s (about 2 s on a laptop; `lake test` prints the time).

The leaderboard ranks AGs by score, `⌊(BVPS + cumulative dividends per share) · 10 000 / P₀⌋` in
bps, then by NAV; AGs equal in both share a rank. Holdings of other AGs are valued at
`min(mark, previous BVPS)`, so pumping a price does not raise anybody's NAV. Positions enter the
valuation as signed products through one function (`Holder.holdingsValue`), the place where
short positions or derivatives would be valued if they are added later.

## License

Apache License 2.0, see [LICENSE](LICENSE).
