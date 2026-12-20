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

*(in progress)*

## 5. The chosen defaults

*(in progress)*

## 6. Fees and taxes compared with real markets

*(in progress)*
