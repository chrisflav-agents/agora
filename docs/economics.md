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
driven by one scripted strategy. The world seed and every random choice of the strategies comes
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
A season takes 3–10 s on one core (the equilibrium mixes, with 19 harvesting AGs, are the
slowest); on a 16-thread machine the whole protocol takes about 15 minutes, too long for CI. CI runs `agora simulate --smoke` (well under a second) and `lake test`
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
| `exploit-house` | 10 % | "Bonds plus harvesting the house agents" (§3.14): every hour, a bid in every other AG for its share of the reserve, half the noise traders' price range below book (500 bps with the defaults; the discount that maximises the expected gain per noise sell, since a call auction clears such a sell at the bid). It never sells. |
| `buy-and-hold` | 50 % | In the first three days, buys every other AG at the founding fund's price (book value) for an equal share of half its cash; holds to the end. |
| `momentum` | 30 % | Daily: buys the three AGs whose mark rose most since the day before, 100 bps above the reference price; sells those whose mark fell, 100 bps below. |
| `mean-reversion` | 30 % | Value buyer against marks: hourly, bids at the mark (at most 1 % below book) where the mark is ≥ 1 % below book; sells at book once the mark is back within 0.5 % of book. |
| `market-maker` | 30 % | Market-maker-like within rule 3 (one side per symbol): hourly, per AG a bid a quarter of the noise range below book (250 bps) up to 2 000 shares, an ask 1 % above book beyond that. |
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

Both criteria held (full report below): in the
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

<details><summary>Full report of iteration 2</summary>

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10316.1 [10314.8, 10317.3] | 10210.0 [10210.0, 10210.0] | 10179.3 [10173.6, 10185.1] | 10299.1 [10295.5, 10303.1] | 10283.5 [10282.4, 10284.7] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10196.4 [10194.5, 10198.4] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10315.8 [10314.1, 10317.5] | 10205.8 [10203.8, 10207.8] | 10160.1 [10148.5, 10169.9] | 10297.0 [10290.1, 10304.2] | 10282.3 [10280.4, 10284.1] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.3] | 10160.0 [10160.0, 10160.0] | 10194.0 [10191.4, 10196.7] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10318.2 [10317.0, 10319.2] | 10203.8 [10202.2, 10205.6] | 10165.4 [10153.6, 10174.3] | 10296.9 [10289.8, 10304.5] | 10282.4 [10280.9, 10284.1] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.3] | 10160.0 [10160.0, 10160.0] | 10197.6 [10194.3, 10201.2] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10313.5 [10311.0, 10315.9] | 10208.6 [10206.6, 10210.8] | 10170.5 [10161.3, 10178.8] | 10299.7 [10292.3, 10307.9] | 10283.4 [10281.9, 10285.1] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10193.2 [10191.0, 10195.3] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10313.5 [10311.6, 10315.4] | 10210.0 [10208.0, 10212.0] | 10174.0 [10163.8, 10183.2] | 10299.7 [10294.1, 10305.7] | 10285.7 [10284.1, 10287.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10193.5 [10190.6, 10196.3] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10318.1 [10317.1, 10319.1] | 10207.2 [10205.4, 10208.9] | 10169.2 [10162.3, 10175.7] | 10308.6 [10303.4, 10314.0] | 10284.6 [10282.7, 10286.3] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10196.2 [10193.3, 10199.4] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10315.1 [10313.1, 10316.7] | 10207.6 [10205.7, 10209.6] | 10163.1 [10156.0, 10170.3] | 10299.3 [10292.3, 10305.6] | 10286.6 [10285.2, 10288.0] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10195.8 [10193.0, 10198.5] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10313.4 [10311.3, 10315.4] | 10210.4 [10208.9, 10212.0] | 10163.9 [10152.5, 10175.2] | 10302.8 [10295.8, 10310.3] | 10284.0 [10282.5, 10285.6] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10192.6 [10190.1, 10195.2] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10313.3 [10311.1, 10315.4] | 10208.3 [10206.3, 10210.2] | 10170.2 [10162.1, 10177.5] | 10300.5 [10293.4, 10307.7] | 10283.4 [10281.4, 10285.7] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10193.2 [10190.4, 10196.0] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10313.7 [10311.9, 10315.6] | 10210.2 [10208.5, 10212.0] | 10167.3 [10157.8, 10176.3] | 10300.0 [10294.0, 10306.3] | 10284.0 [10282.3, 10285.6] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10191.2 [10188.6, 10194.1] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10313.1 [10311.0, 10315.2] | 10209.3 [10207.6, 10211.1] | 10171.2 [10163.9, 10178.7] | 10292.4 [10287.1, 10298.0] | 10282.4 [10280.9, 10284.1] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10201.4 [10198.2, 10205.0] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10277.2 [10276.9, 10277.5] | | | | | | | | |
| equilibrium:buy-and-hold | | 10277.5 [10277.1, 10277.8] | 10237.4 [10236.2, 10238.6] | | | | | | | |
| equilibrium:momentum | | 10277.3 [10276.9, 10277.7] | | 10161.8 [10154.2, 10168.6] | | | | | | |
| equilibrium:mean-reversion | | 10270.7 [10270.5, 10270.9] | | | 10316.4 [10313.0, 10319.8] | | | | | |
| equilibrium:market-maker | | 10272.5 [10272.0, 10272.9] | | | | 10304.6 [10303.2, 10306.0] | | | | |
| equilibrium:dividend-harvest | | 10277.5 [10277.1, 10277.8] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10277.5 [10277.3, 10277.7] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10277.2 [10276.8, 10277.6] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10276.8 [10276.5, 10277.1] | | | | | | | | 10186.0 [10183.4, 10188.6] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | exploit-house | mean-reversion | 17.0 | 12.7 | no |
| one-against-field:bonds-only | exploit-house | mean-reversion | 18.7 | 7.3 | no |
| one-against-field:exploit-house | exploit-house | mean-reversion | 21.3 | 13.9 | no |
| one-against-field:buy-and-hold | exploit-house | mean-reversion | 13.8 | 6.0 | no |
| one-against-field:momentum | exploit-house | mean-reversion | 13.9 | 7.1 | no |
| one-against-field:mean-reversion | exploit-house | mean-reversion | 9.5 | 4.4 | no |
| one-against-field:market-maker | exploit-house | mean-reversion | 15.7 | 8.0 | no |
| one-against-field:dividend-harvest | exploit-house | mean-reversion | 10.6 | 1.4 | no |
| one-against-field:issuer | exploit-house | mean-reversion | 12.9 | 3.9 | no |
| one-against-field:dividend-payer | exploit-house | mean-reversion | 13.8 | 6.3 | no |
| one-against-field:random | exploit-house | mean-reversion | 20.7 | 13.0 | no |
| equilibrium:bonds-only | exploit-house | bonds-only | 57.2 | 56.9 | yes |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 40.1 | 39.1 | yes |
| equilibrium:momentum | exploit-house | momentum | 115.5 | 108.6 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 45.7 | 42.2 | yes |
| equilibrium:market-maker | market-maker | exploit-house | 32.1 | 31.0 | yes |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 97.5 | 97.1 | yes |
| equilibrium:issuer | exploit-house | issuer | 57.5 | 57.2 | yes |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 117.2 | 116.8 | yes |
| equilibrium:random | exploit-house | random | 90.8 | 88.0 | yes |

**Criterion 2 (activity pays):** pass

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | exploit-house | 96.1 | [94.8, 97.4] | yes |
| equilibrium:bonds-only | exploit-house | 57.2 | [56.9, 57.5] | yes |
| equilibrium:buy-and-hold | exploit-house | 57.5 | [57.1, 57.9] | yes |
| equilibrium:momentum | exploit-house | 57.3 | [56.9, 57.7] | yes |
| equilibrium:mean-reversion | mean-reversion | 96.4 | [93.0, 99.6] | yes |
| equilibrium:market-maker | market-maker | 84.6 | [83.2, 86.0] | yes |
| equilibrium:dividend-harvest | exploit-house | 57.5 | [57.1, 57.8] | yes |
| equilibrium:issuer | exploit-house | 57.5 | [57.2, 57.7] | yes |
| equilibrium:dividend-payer | exploit-house | 57.2 | [56.8, 57.6] | yes |
| equilibrium:random | exploit-house | 56.8 | [56.5, 57.1] | yes |

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | 0.00 | 0.00 |
| mm | 4000000.00 | -47692.98 | 0.00 |
| noise-1 | 250000.00 | 23377.28 | 34766.56 |
| noise-2 | 250000.00 | 23378.36 | 35338.80 |
| noise-3 | 250000.00 | 23319.49 | 36039.87 |
| noise-4 | 250000.00 | 23263.88 | 36371.13 |
| noise-5 | 250000.00 | 23376.69 | 35166.80 |

</details>

Screening for this step (8 seeds, uniform and equilibrium mixes, all ten strategies): with `ioc`
noise orders the balance held (`exploit-house` +66.1 over bonds-only against the equilibrium,
leading the uniform mix by 11.9). A premium of the founding fund over book value (300 bps) would
let the market maker sell its inventory and keep a world without players trading for longer, but
it gave the market maker A$ 467 000 a season of the noise traders' money and activity no longer
paid (`exploit-house` −20 bps against bonds-only in the equilibrium), so it was dropped; so was a
larger inventory limit for the market maker (25 %), which only delays the point at which a world
without players stops trading (§5).

### Iteration 3 — the chosen defaults (full run): passes both criteria

Levers: as iteration 2, with `ioc` noise orders; these are now the compiled defaults, so the run
is plain `agora simulate --threads 16` (897 s on a shared 16-thread machine).

- **Criterion 1 holds.** `exploit-house` has the highest mean in the uniform and all
  one-against-the-field mixes, but by 7.9–23.4 bps, never the 25 bps of the criterion; in the
  equilibrium mixes of `mean-reversion` and `market-maker` the single deviating AG beats the 19
  `exploit-house` AGs by 51.6 and 26.1 bps. No strategy leads every mix it plays in.
- **Criterion 2 holds.** The best active strategy beats bonds-only by 97.6 bps [96.5, 98.6] in
  the uniform mix and by 64.2–114.8 bps in every equilibrium mix, all intervals above 0.
- The noise traders lose A$ 21 900 each per season on average (A$ 34 800 at most, of a budget
  of A$ 250 000 each); the market maker gains A$ 49 200 on average and never lost; the fundamental
  trader never traded (no mark fell 15 % below book).

The strategies' ranking makes sense: harvesting the noise flow below book pays (`exploit-house`,
`mean-reversion`, `market-maker`, about 70–100 bps over bonds-only), holding at book earns about the
bond rate (`buy-and-hold`), and the strategies that pay a spread or sit on cash lose against
bonds-only (`momentum`, `random`, `dividend-harvest`, `dividend-payer`); `issuer` equals
bonds-only, because nobody buys its shares above the founding fund's offer at book.

<details><summary>Full report of iteration 3</summary>

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10317.6 [10316.4, 10318.6] | 10210.2 [10210.0, 10210.6] | 10169.9 [10162.0, 10177.3] | 10308.5 [10303.8, 10313.5] | 10290.1 [10289.5, 10290.7] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10215.9 [10214.0, 10217.8] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10318.1 [10316.3, 10320.0] | 10207.8 [10205.6, 10210.0] | 10167.8 [10158.5, 10176.8] | 10297.8 [10290.1, 10305.8] | 10287.3 [10285.5, 10289.1] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10216.2 [10212.9, 10219.4] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10319.0 [10317.8, 10319.8] | 10204.8 [10203.0, 10206.8] | 10160.5 [10152.2, 10168.4] | 10295.6 [10287.4, 10303.6] | 10286.5 [10284.5, 10288.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10215.5 [10212.0, 10219.1] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10316.9 [10315.7, 10318.1] | 10211.2 [10208.8, 10213.6] | 10173.4 [10166.1, 10180.7] | 10298.7 [10292.1, 10305.5] | 10288.1 [10286.4, 10289.7] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10212.9 [10210.1, 10215.7] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10317.2 [10315.8, 10318.6] | 10212.2 [10210.0, 10214.3] | 10171.4 [10157.8, 10182.4] | 10298.9 [10292.7, 10305.7] | 10289.5 [10288.1, 10290.9] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10214.3 [10210.6, 10217.7] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10320.0 [10320.0, 10320.0] | 10209.1 [10207.0, 10211.3] | 10165.0 [10151.2, 10177.0] | 10311.8 [10306.2, 10318.0] | 10289.1 [10287.5, 10290.5] | 10180.0 [10180.0, 10180.0] | 10220.4 [10220.0, 10221.3] | 10160.0 [10160.0, 10160.0] | 10219.1 [10216.4, 10221.8] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10316.9 [10315.2, 10318.4] | 10207.6 [10205.2, 10209.8] | 10161.7 [10145.0, 10175.1] | 10296.0 [10287.6, 10304.3] | 10290.4 [10289.0, 10292.2] | 10180.0 [10180.0, 10180.0] | 10221.7 [10220.0, 10225.0] | 10160.0 [10160.0, 10160.0] | 10216.6 [10213.4, 10219.8] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10318.2 [10317.0, 10319.2] | 10212.0 [10209.1, 10214.3] | 10169.3 [10156.0, 10180.2] | 10299.7 [10292.5, 10307.4] | 10289.8 [10288.2, 10291.5] | 10180.0 [10180.0, 10180.0] | 10221.7 [10220.0, 10225.0] | 10160.0 [10160.0, 10160.0] | 10215.1 [10211.9, 10218.4] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10316.6 [10315.0, 10318.1] | 10211.5 [10209.6, 10213.5] | 10173.1 [10165.4, 10180.4] | 10299.7 [10292.8, 10306.3] | 10288.1 [10286.6, 10289.6] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10214.3 [10211.7, 10217.1] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10318.0 [10316.9, 10318.9] | 10213.0 [10211.3, 10214.8] | 10169.3 [10164.1, 10174.5] | 10310.1 [10301.9, 10317.4] | 10289.2 [10287.8, 10290.8] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10215.5 [10212.6, 10218.7] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10316.5 [10315.2, 10317.9] | 10210.7 [10208.7, 10212.8] | 10166.3 [10160.4, 10171.8] | 10301.4 [10295.0, 10307.9] | 10288.3 [10286.8, 10289.8] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10224.2 [10220.2, 10227.8] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10285.0 [10284.5, 10285.6] | | | | | | | | |
| equilibrium:buy-and-hold | | 10285.3 [10284.8, 10285.9] | 10240.0 [10240.0, 10240.0] | | | | | | | |
| equilibrium:momentum | | 10284.3 [10283.8, 10284.8] | | 10159.0 [10153.4, 10165.0] | | | | | | |
| equilibrium:mean-reversion | | 10283.2 [10282.4, 10284.2] | | | 10334.8 [10331.0, 10338.4] | | | | | |
| equilibrium:market-maker | | 10283.9 [10283.4, 10284.4] | | | | 10310.0 [10310.0, 10310.0] | | | | |
| equilibrium:dividend-harvest | | 10284.7 [10284.3, 10285.3] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10284.8 [10284.3, 10285.4] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10284.2 [10283.7, 10284.8] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10287.9 [10287.4, 10288.4] | | | | | | | | 10196.8 [10193.8, 10200.0] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | exploit-house | mean-reversion | 9.1 | 3.4 | no |
| one-against-field:bonds-only | exploit-house | mean-reversion | 20.3 | 10.2 | no |
| one-against-field:exploit-house | exploit-house | mean-reversion | 23.4 | 15.6 | no |
| one-against-field:buy-and-hold | exploit-house | mean-reversion | 18.2 | 11.1 | no |
| one-against-field:momentum | exploit-house | mean-reversion | 18.3 | 12.3 | no |
| one-against-field:mean-reversion | exploit-house | mean-reversion | 8.2 | 2.2 | no |
| one-against-field:market-maker | exploit-house | mean-reversion | 20.8 | 12.0 | no |
| one-against-field:dividend-harvest | exploit-house | mean-reversion | 18.5 | 10.6 | no |
| one-against-field:issuer | exploit-house | mean-reversion | 16.9 | 9.4 | no |
| one-against-field:dividend-payer | exploit-house | mean-reversion | 7.9 | -0.0 | no |
| one-against-field:random | exploit-house | mean-reversion | 15.2 | 7.3 | no |
| equilibrium:bonds-only | exploit-house | bonds-only | 65.0 | 64.4 | yes |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 45.3 | 44.7 | yes |
| equilibrium:momentum | exploit-house | momentum | 125.3 | 119.9 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 51.6 | 48.0 | yes |
| equilibrium:market-maker | market-maker | exploit-house | 26.1 | 25.6 | yes |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 104.7 | 104.2 | yes |
| equilibrium:issuer | exploit-house | issuer | 64.8 | 64.3 | yes |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 124.2 | 123.7 | yes |
| equilibrium:random | exploit-house | random | 91.1 | 88.0 | yes |

**Criterion 2 (activity pays):** pass

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | exploit-house | 97.6 | [96.5, 98.6] | yes |
| equilibrium:bonds-only | exploit-house | 65.0 | [64.4, 65.6] | yes |
| equilibrium:buy-and-hold | exploit-house | 65.3 | [64.8, 65.9] | yes |
| equilibrium:momentum | exploit-house | 64.3 | [63.8, 64.8] | yes |
| equilibrium:mean-reversion | mean-reversion | 114.8 | [111.0, 118.4] | yes |
| equilibrium:market-maker | market-maker | 90.0 | [90.0, 90.0] | yes |
| equilibrium:dividend-harvest | exploit-house | 64.7 | [64.2, 65.3] | yes |
| equilibrium:issuer | exploit-house | 64.8 | [64.3, 65.4] | yes |
| equilibrium:dividend-payer | exploit-house | 64.2 | [63.7, 64.8] | yes |
| equilibrium:random | exploit-house | 67.9 | [67.4, 68.4] | yes |

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | 0.00 | 0.00 |
| mm | 4000000.00 | -49220.62 | 0.00 |
| noise-1 | 250000.00 | 21892.12 | 34830.94 |
| noise-2 | 250000.00 | 21947.76 | 34214.20 |
| noise-3 | 250000.00 | 21808.71 | 34256.43 |
| noise-4 | 250000.00 | 21772.71 | 34639.80 |
| noise-5 | 250000.00 | 21872.04 | 34818.40 |

</details>

## 5. The chosen defaults

From iteration 3, in design §3.4.2, §3.13 and §5.8 and in `WorldConfig` (Lean and OpenAPI):

| Field | Before | Now | Why |
|---|---|---|---|
| `rules.maxMarkdownBps` (new) | — (`min(mark, BVPS)`) | 0: holdings at book value | stale and self-depressed marks made every holding lose against bonds |
| `house.noiseTraders.ordersPerDay` | 48 | 576 (4 per trader and call round) | enough flow to make harvesting pay and every round trade |
| `house.noiseTraders.priceRangeBps` (new) | ±200 | ±1 000 | the harvest per noise sell grows with the range |
| `house.noiseTraders.cashCentsPerCompany` (new) | — | 1 000 000 per trader and AG | the subsidy scales with the number of AGs |
| noise orders' time in force | `day` | `ioc` | unfilled day orders blocked the per-symbol order limit |
| bond rates (§3.7) | 2 / 3 / 4 bps a day | unchanged | bonds-only stays the hurdle at 10 220 |
| fees (§3.8) | 10 / 100 / 0 / 50 bps, no order fee | unchanged | see §6 |
| market maker (§5.8.1) | spread 400, 200 shares, 5 %, 2 % | unchanged | a wider spread also passed (run j) but was not needed |
| fundamental trader (§5.8.4) | A$ 500 000, 15 % | unchanged | |

**Limits of the result.** The simulation is call mode only, with scripted strategies; LLM agents
will find other strategies. In the 8-week seasons with players, 73 % of the call rounds had an
execution. A world with *only* house agents trades in every round for its first days (the test
of §11 covers three days with 10 idle AGs), but stops after about four to five days: the noise
traders spend their budgets on the founding fund's offer at book value, whose proceeds leave the
economy, and the market maker's inventory limit ends its buying. Players who buy the noise
traders' sells keep the flow going; an empty world does not need it. The noise traders lose about
A$ 110 000 a season in a world of 20 AGs (A$ 5 500, i.e. 55 bps of the starting capital, per AG), of
which the market maker takes back about A$ 49 000; the budget scales with the number of AGs
through `cashCentsPerCompany`.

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
