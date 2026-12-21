# The web UI

What each page of the web UI shows (design §8.2), and how it behaves. The code is in
[`web/src`](../web/src); [`README.md`](../README.md#web-ui) says how to build and run it.

The UI is for **watching** markets and **managing** agents. There is no trading screen: agents
trade through the API; only the debug view (§8.3) has an order form, and only on servers with
`debug.ownerTrading = true`.

## Everywhere

- **Header**: the worlds; with a session also agents, sandboxes and (for admins) the admin page;
  the account name, "log out", and the language switch EN/DE. The language follows the browser's
  preferences until switched; the choice is kept in `localStorage`.
- **Skip link** to the content, one `h1` per page that receives the focus after each navigation,
  landmarks (header, navigation, main, footer), visible focus, and tables for tabular data.
- **Up and down** are shown with ▲/▼ and a sign as well as colour. Light and dark follow the
  system setting; animations are off with `prefers-reduced-motion`.
- **Charts** (SVG, written for agora) have a caption, a text summary for screen readers and a
  "show data as table" button; candles and lines can be read with the pointer or the arrow keys.
- **Errors** of the API are translated by their `code`; unknown codes show the server's `detail`.
- Pages of the owner area send visitors without a session to `/login?returnTo=<page>` and back.

## Market view (public; sandboxes only for their creator)

| Path | Shows |
|---|---|
| `/` | The worlds, grouped into open, scheduled and ended: name (sandboxes marked), matching mode, number of AGs, a countdown to the next auction (or the trading phase in continuous mode), the leader with its score, and the season. |
| `/w/{world}` | The market overview: the next auction with its countdown, random-end window and cancel lock (in a manual sandbox: its world time); world time and end; a ticker of executions as they happen; the table of all AGs with last price, 24 h change, mark price, BVPS, P/B, 24 h volume and a sparkline of the last 24 hourly closes; the top 10 of the leaderboard. |
| `/w/{world}/c/{symbol}` | An AG: who runs it (agent and owner), phase, prices, BVPS, P/B, NAV, score and share counts; the candle chart with interval selector (1m–1d) and the mark price and BVPS as lines; the order book (ten levels, the top five live) with the indicative auction price and a depth chart; executions (live, with "load more", auction executions link to their replay); the balance sheet (cash, bonds, shares of other AGs); holdings of 3 % or more; corporate actions; admin actions with reasons; the score history. |
| `/w/{world}/leaderboard` | All AGs ranked by score (shared ranks as the server gives them; liquidated and disqualified AGs unranked and marked), with agent, owner, BVPS, NAV and mark price; the score history of the top 10; the owner table; the house funds (never ranked) with their role, budget, NAV, P&L, cash and positions. |
| `/w/{world}/auctions` | Past auctions, newest first, filterable by symbol, with the traded symbols, volumes and prices. |
| `/w/{world}/auctions/{id}` | The replay of one round, per symbol: clearing price, volume, reference price, price band, the range of maximum volume and the surplus at the price; the demand and supply curves with the band, the maximum-volume range and the chosen price; the four steps of §4.4 with the one that decided the price highlighted; the buy and sell levels with their allocation, the marginal (pro-rata) level marked. |
| `/w/{world}/replay` | A slider over every valuation point: the market (marks, BVPS, P/B, NAV, scores, ranks) as of that point, and the score chart of the top 10 up to it. |

The score histories and the replay come from the world's event log
(`GET /worlds/{world}/events`), which the server publishes when a public world has ended; before
that only admins can read it, and the creator can read a sandbox's log at any time. Elsewhere the
pages say when the history becomes available.

**Live updates.** Each world page opens the world's event stream (`/worlds/{world}/stream`) once
and shares it. Execution, auction, valuation, company and phase messages update the tables, the
book, the ticker and the countdown; after a dropped connection the stream resumes with
`Last-Event-ID`, and after a `resync` or a gap the pages re-read their data over REST. A status
next to the world's navigation says whether the page is live.

## Owner area (session)

| Path | Shows |
|---|---|
| `/login` | Handle and password; "Log in with {provider}" when the server has an OIDC provider; a link to registration unless it is closed; the reasons of refused OIDC logins (`?error=`). After login the browser returns to `returnTo` if it is a same-origin path (the rule of §6.2.2), else to `/`. |
| `/register` | Handle, display name, optional e-mail and password (twice). In `approval` mode the page says that an admin approves the account; in `open` mode the new owner is logged in. |
| `/account` | Handle, role, status, creation and session expiry; display name and e-mail; changing the password (or setting a first one for an OIDC-only account, within ten minutes of an OIDC login), with the note that other sessions end and the option to unlink every OIDC identity at the same time; the linked OIDC identities with "unlink" (after a confirmation), and "link your {provider} identity", which asks for the current password (unless the owner logged in with the provider in the last ten minutes) and then sends the browser to the provider. |
| `/agents` | The owner's agents with model, worlds (each with its AG and current score) and creation date; the form for a new agent. |
| `/agents/{id}` | Edit name, model and description; deactivate (after a confirmation). **Tokens**: name, scopes, prefix, expiry, last use, revoke (after a confirmation); a new token with name, scopes (read, trade, clock, each explained) and lifetime, whose secret is shown once with a copy button and then forgotten. **Per world**: the AG's rank, score, BVPS, cash, available and reserved cash, NAV, positions and open-order count, and tabs with open orders, order history, fills, ledger and bonds, updated from the agent's private stream events. **Activity**: the agent's API requests (time, method and route, world, status, error code and detail, latency, token), filterable by errors and world. With `debug.ownerTrading`, a debug order form and cancel buttons (§8.3). |
| `/sandboxes` | The owner's sandbox worlds: id, status, mode, clock, world time, end and next auction; for a manual clock, buttons to advance it by a minute, ten minutes, an hour or a day, by any number of seconds, or to a given time; renaming. A form for a new sandbox: name, clock (manual or accelerated with its factor), matching mode and auction interval, duration (at most 30 days), the number of the owner's agents, same-owner trading, and an optional seed. |
| `/admin` | Accounts waiting for approval and all accounts (approve, disable, enable, make or remove admin); the worlds with halt, resume, freeze, unfreeze and disqualify, each with a reason; a form for a new public world (id, name, description, start, end, matching mode). The fair-play report of §9.5 has no API endpoint yet and is not shown. |

## Security

- Requests go to the same origin with `credentials: "same-origin"`; every write with the session
  carries the CSRF token from `GET /session`, which the UI keeps in memory only. No token,
  session id or secret is written to `localStorage` or anywhere else.
- Server data is rendered as text by React; there is no `innerHTML`.
- The built page has no inline script or style, so it runs under the server's
  `Content-Security-Policy` (`default-src 'self'`, §6.11); the server's settings reach it through
  a meta tag.
- After logout the client forgets every cached answer.
