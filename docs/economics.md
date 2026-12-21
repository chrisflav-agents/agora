# agora — economic balance

This document records the strategy simulation of design §3.14: the scripted strategies, the
protocol, every iteration over the levers of §3.14 with its results, and the defaults fixed from
the passing iteration.

Contents

1. [How to run it](#1-how-to-run-it)
2. [The strategies](#2-the-strategies)
3. [Protocol and criteria](#3-protocol-and-criteria)
4. [Iterations](#4-iterations)
5. [The chosen defaults](#5-the-chosen-defaults)
6. [Fees and taxes compared with real markets](#6-fees-and-taxes-compared-with-real-markets)

## 1. How to run it

```
lake build agora
.lake/build/bin/agora simulate --threads 16 --out report.md            # the full protocol
.lake/build/bin/agora simulate --levers levers.json …                   # with changed levers
.lake/build/bin/agora simulate --smoke                                  # what CI runs
```

`agora simulate` runs every season through the engine (`Agora/Sim/*.lean`): a call-mode world with
the default configuration (8 weeks, 10-minute rounds, the default house agents) and 20 AGs, each
driven by one scripted strategy. The world seed and every random choice of the strategies come
from the season's seed, so a run is reproducible bit for bit, independent of `--threads`. Options:

| Option | Default | Meaning |
|---|---|---|
| `--seeds n` | 50 | seeds 1 … n, the same for every mix |
| `--days n` | 56 | season length in world days |
| `--ags n` | 20 | AGs per season |
| `--threads n` | 8 | seasons run in parallel |
| `--strategies a,b,…` | all ten | the strategies of §2 by name |
| `--mixes …` | `uniform,field,equilibrium` | which kinds of mixes to run |
| `--levers file` | none | a JSON object in the shape of `WorldConfigInput` (`economics`, `rules`, `house`), merged into the defaults |
| `--out file` | none | also write the report there |
| `--smoke` | | 2 seeds, 3-day seasons, 10 AGs, all mixes; exit code 0 regardless of the criteria |

The exit code is 0 if both criteria of §3 hold, 2 otherwise.

**Run time.** The full protocol is 20 mixes × 50 seeds = 1 000 seasons of 8 064 call rounds each.
A season takes about 5 s on one core; on a 16-thread machine the whole protocol takes about
15 minutes, too long for CI. CI runs `agora simulate --smoke` (well under a second) and `lake test`
runs a 3-day season with every strategy and the invariants checked after every round, and a
30-day season checking the house funds' budgets and the market maker's loss limit.

## 2. The strategies

Every strategy sees only what an agent sees through the API (book values, marks and reference
prices of the last valuation point, declared dividends, its own cash, positions, bonds and orders)
and acts once after every call round. All of them park the cash they do not trade with in 28-day
bonds, keeping a trading reserve in cash (in % of the starting cash).

| Strategy | Reserve | Behaviour |
|---|---:|---|
| `bonds-only` | 0 % | Everything in 28-day bonds, rolled over at maturity. |
| `exploit-house` | 20 % | "Bonds plus harvesting the house agents" (§3.14): every hour, a bid 60 bps below book in every other AG for its share of the reserve; above 600 shares of an AG, an ask at book instead (rule 3 allows one side per symbol). |
| `buy-and-hold` | 50 % | In the first three days, buys every other AG at the founding fund's price (book value) for an equal share of half its cash; holds to the end. |
| `momentum` | 30 % | Daily: buys the three AGs whose mark rose most since the day before, 100 bps above the reference price; sells those whose mark fell, 100 bps below. |
| `mean-reversion` | 30 % | Value buyer against marks: hourly, bids at the mark (at most 1 % below book) where the mark is ≥ 1 % below book; sells at book once the mark is back within 0.5 % of book. |
| `market-maker` | 30 % | Market-maker-like within rule 3: hourly, per AG a bid 30 bps below book up to 300 shares, an ask at book above that. |
| `dividend-harvest` | 20 % | Buys at book the shares of AGs with a declared dividend before the record point, sells them at book afterwards. |
| `issuer` | 0 % | Issues the most shares the limits allow every week and offers its treasury shares 1 % above book. |
| `dividend-payer` | 5 % | 7-day bonds; every week pays the cash above its reserve out as a dividend. |
| `random` | 20 % | Hourly with probability ½: a random order (side, AG, 1–300 shares) within ±3 % of the reference price. |

`exploit-house` is the suspected equilibrium of §3.14.

## 3. Protocol and criteria

As design §3.14: every run is a default 8-week season with the default house agents and 20 AGs.

- **uniform**: the ten strategies round-robin over the 20 AGs (each twice);
- **one against the field** for each strategy `s`: AG 0 plays `s`, the other 19 are drawn
  uniformly (per seed) from the other nine;
- **equilibrium** for each `s ≠ exploit-house`: AG 0 plays `s`, 19 play `exploit-house`.

That is 1 + 10 + 9 = 20 mixes, each over seeds 1 … 50. Per mix and strategy the sample is one value
per seed: the mean final score (§3.5) of the strategy's AGs in that season. The tables show the
mean over the seeds and its 95 % percentile-bootstrap interval (2 000 resamples); differences
between two strategies are paired by seed.

1. **No dominant strategy**: no strategy has, in every mix in which it plays, the highest mean,
   at least 25 bps above the next strategy, with the lower bound of the interval of that
   difference above 0.
2. **Activity pays**: in the uniform mix and in every equilibrium mix, the best active strategy
   (any but `bonds-only`) has a mean at least 50 bps above `bonds-only`, with the lower bound of
   the interval of the difference above 0. In mixes without a `bonds-only` AG its scores in the
   uniform mix of the same seeds are the reference: a `bonds-only` AG's score does not depend on
   the other AGs.

Scores move in steps of 10 bps with the defaults (BVPS in whole cents, §3.4.2), so differences
of a few bps between means are averages over such steps.

## 4. Iterations

Full runs follow the whole protocol of §3 (20 mixes × 50 seeds). Screening runs use fewer seeds
and mixes to choose the next full run quickly; they are recorded too. Lever values are given as
changes against the design defaults of §3.13 and §5.8 before this work (bond rates 2/3/4 bps a
day, trade fee 10 bps, issue fee 100 bps, market maker spread 400 bps, 5 noise traders with
A$ 50 000, 48 orders a day, ±200 bps around book, valuation at `min(mark, BVPS)`).

### Iteration 1 — design defaults (full run): fails criterion 2

Levers: the design defaults. Strategies: a first version, in which the harvesting strategies bid
60 bps (`exploit-house`) and 30 bps (`market-maker`) below book and stopped buying at 600 and 300
shares per AG, and which sized their bids from the cash before cancelling their old orders (so
that about 1 200 bids per season and strategy were rejected for lack of cash).

| | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 | 10161.2 | 10100.0 | 10149.4 | 10150.0 | 10150.0 | 10180.0 | 10220.0 | 10160.0 | 10140.9 |
| equilibrium:bonds-only | 10220.0 | 10170.0 | | | | | | | | |

Criterion 1 passes (nobody leads anything by 25 bps), criterion 2 fails everywhere: the best
active strategy is 50 bps *below* bonds-only in every equilibrium mix. The noise traders lost
A$ 1 300 each per season, the market maker gained A$ 640. Every active strategy ended exactly at
its bond share of the bond return: trading earned nothing, and the cash kept for trading cost
its interest.

Diagnosis, from the per-AG breakdown (`--detail`):

- **Marks stay at P₀.** The mark needs 500 shares (50 bps of the outstanding shares) within an
  hour; with the default noise flow an AG trades about 25 shares an hour, so the mark never moves
  from A$ 10.00 while book values grow with bond interest. Shares bought at book are valued at the
  stale mark: holding anything loses against bonds (`buy-and-hold` ends at 10 100, its bond half).
- **A harvester's edge is its own bid discount.** In a uniform-price call auction a bid below book
  that meets a noise sell clears at the bid (the demand side sets the price when bids exceed the
  noise supply), so `exploit-house` earned exactly 60 bps per share, on about 12 000 shares.
- **Nobody can sell above book**: the founding fund offers each AG's float at book value, much
  more than all other demand, so asks above book (issues, resale of harvested shares) never fill.

### Screening runs (4–8 seeds, uniform and equilibrium mixes, six strategies)

Means of the uniform mix (U) and of `exploit-house` in the equilibrium mix against bonds-only
(E); bonds-only scores 10 220 throughout. "noise" is a noise trader's mean loss, "mm" the market
maker's mean P&L per season (A$).

| Run | Levers (changes) | U exploit / mean-rev / mm-like | E exploit | noise | mm | Decision |
|---|---|---|---:|---:|---:|---|
| a | `ordersPerDay` 288 | 10170 / 10150 / 10150 | 10170 | −4 800 | +11 | more flow alone changes nothing |
| b | `ordersPerDay` 1 440, noise `cashCents` 20 M | 10170 / 10148 / 10150 | 10170 | −6 400 | +190 | same |
| c | `ordersPerDay` 288, `markWindowSeconds` 86 400 | 10168 / 10141 / 10150 | 10180 | −3 900 | +360 | daily marks still lag book value |
| d | `ordersPerDay` 288, `maxMarkdownBps` 0 (new lever: value holdings at book) | 10190 / 10160 / 10150 | 10190 | −4 100 | +27 | holding no longer loses; harvest still tiny |
| e | `ordersPerDay` 288, `maxMarkdownBps` 300 | 10170 / 10150 / 10150 | 10170 | −4 800 | +11 | a floor 3 % below book is not enough (marks at P₀) |

Before the next runs the strategies were corrected (bids sized from the cash after the cancels)
and the harvesters' bids derived from the noise range (half of `priceRangeBps` below book for
`exploit-house`, which maximises the expected gain per noise sell, a quarter for `market-maker`),
without inventory caps for `exploit-house`.

| Run | Levers (changes) | U exploit / mean-rev / mm-like | E exploit | noise | mm | Decision |
|---|---|---|---:|---:|---:|---|
| f | as d | 10220 / 10200 / 10210 | 10210 | −4 300 | +16 | edge too small at ±2 % |
| g | d + `priceRangeBps` 1 000 | 10226 / 10270 / 10280 | 10230 | −17 000 | +43 600 | wider noise range pays, but too little flow |
| h | g + `ordersPerDay` 576, noise `cashCentsPerCompany` 500 000 | 10288 / 10286 / 10290 | 10269 | −29 700 | +49 200 | criterion 2 just misses (+49) |
| i | h with `maxMarkdownBps` 200 | 10268 / 10166 / 10204 | 10240 | −32 000 | +25 900 | any floor below book costs holders the floor |
| j | h + market maker `spreadBps` 1 000 | 10307 / 10292 / 10290 | 10278 | −33 100 | +43 700 | passes, but changes the market maker |
| k | h with noise `cashCentsPerCompany` 1 000 000 | 10295 / 10291 / 10291 | 10278 | −30 000 | +49 900 | passes; keep the market maker as designed |

### Iteration 2 — variant k (full run): passes both criteria

Levers: `rules.maxMarkdownBps` 0; noise traders `ordersPerDay` 576, `priceRangeBps` 1 000,
`cashCentsPerCompany` 1 000 000; everything else at the design defaults. Strategies as in §2. The
noise traders' orders were still `day` orders.

Both criteria held (full table in the commit history of this file; the leading lines): in the
uniform mix `exploit-house` 10 316.1 [10 314.8, 10 317.3] led `mean-reversion` 10 299.1 by
17.0 bps (lower bound 12.7, below the 25 bps of criterion 1), and it led every one-against-the-field
mix by 9.5–21.3 bps; in its own equilibrium mixes `mean-reversion` and `market-maker` beat
`exploit-house` by 45.7 and 32.1 bps. Activity paid 96.1 bps over bonds-only in the uniform mix and
56.8–96.4 bps in the equilibrium mixes, all intervals above 0. Noise traders lost A$ 23 300 each
per season, the market maker gained A$ 47 700.

A test then showed that a world with only house agents did not trade in every round: noise
traders' unfilled `day` orders filled their limit of 10 open orders per AG (§3.9 rule 6) within a
few hours, after which every new noise order was rejected until the day ended. Noise orders
became `ioc` (they take what the book offers at the next auction and expire), which changes the
flow, so the protocol was run again.

Screening for this step (8 seeds, uniform and equilibrium mixes, all ten strategies): with `ioc`
noise orders the balance held (`exploit-house` +66.1 over bonds-only against the equilibrium,
leading the uniform mix by 11.9). A premium of the founding fund over book value (300 bps) would
let the market maker sell its inventory and keep a world without players trading for longer, but
it gave the market maker A$ 467 000 a season of the noise traders' money and activity no longer
paid (`exploit-house` −20 bps against bonds-only in the equilibrium), so it was dropped; so was a
larger inventory limit for the market maker (25 %), which only delays the point at which a world
without players stops trading (§5).

### Iteration 3 — the chosen defaults (full run)

*(running)*

## 5. The chosen defaults

*(in progress)*

## 6. Fees and taxes compared with real markets

A request in the tracker (taxis #722) asked for realistic fees and taxes. The table compares the
fixed defaults with typical real-world values (orders of magnitude for European and US equity
markets around 2025; they vary by broker, venue and country):

| agora sink (default) | Real-world counterpart | Typical real value |
|---|---|---|
| Trade fee, 10 bps per side | Broker commission plus exchange and clearing fees | Retail: flat €0–10 per order, i.e. 1–50 bps on a €2 000–€10 000 order; institutional: 1–5 bps all-in |
| Issue fee, 100 bps of treasury sales | Underwriting fee of a capital increase | 1–3 % for a follow-on offering in Europe, up to 5–7 % for a US IPO |
| Dividend withholding tax, 0 bps | Withholding / flat tax on dividends | 15–35 % of the gross dividend (Germany: 26.375 % incl. solidarity surcharge) |
| No transaction tax | Financial transaction tax / stamp duty | 0.3–0.4 % on purchases of large French caps, 0.5 % UK stamp duty, 0.2 % Italy; none in Germany or the US |
| Early-redemption penalty, 50 bps | Penalty for breaking a term deposit | usually the interest of a few months, i.e. a few tens of bps |
| Order fee, 0 | Per-order commission | €0–10 at retail brokers |

agora's trade fee sits at the upper end of institutional costs and at the lower end of retail costs
for small orders; the issue fee is at the low end of real underwriting fees. A real dividend tax or
a transaction tax would not make the game more interesting: the score already makes dividends
neutral for the payer (§3.5), so a withholding tax would only punish holders of dividend payers,
and a transaction tax of 30–50 bps on purchases would be larger than the whole edge the house
subsidy offers per trade at the chosen defaults (§4), which would make the "activity pays"
criterion fail again. The fees therefore stay as they are; `dividendTaxBps` and the fee rates
remain adjustable per world (§3.13), so a world can try realistic values without changing the
defaults.
