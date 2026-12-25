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
slowest); on a 16-thread machine the whole protocol takes about 20 minutes, too long for CI. CI runs `agora simulate --smoke` (well under a second) and `lake test`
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

### Iteration 3 — `ioc` noise orders (full run): passes both criteria

Levers: as iteration 2, with `ioc` noise orders (897 s on a shared 16-thread machine). These were
the compiled defaults until iteration 4.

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

### Iteration 4 — noise traders that keep a house-only world trading (full run): fails criterion 2

A world with only house agents and 10 idle AGs stopped trading after 5–10 days: every noise buy at
or above book met the founding fund's offer, whose proceeds leave the economy, noise sells above
that offer never filled, and the market maker, whose ask sat above the offer, stayed at its
inventory limit from day 4. Noise traders also traded with themselves in call auctions (1.7–2.7 k
shares a day). The engine changed (design §5.8.1, §5.8.3):

- a noise trader sells with probability equal to the share of its NAV held in shares, buys at
  most what its cash covers, and never draws against its own open order in the same AG;
- its sells, and its buys once half its NAV is in shares, stay a tick below the founding fund's
  offer; the market maker's ask does too;
- at every world day it is topped up from the bank to its base budget, within a season cap of
  `topUpCapBps` 20 000 (twice the base budget);
- `ordersPerDay` 864 (6 per trader and round): with 576, about one round in 10 000 had no crossing.

With these rules the house-only world trades in every round of a 30-day season for every seed
tried (1–5), with no same-holder execution and top-ups of about 150 % of the base budget; the
§11 test now covers the 30 days. Everything else as in iteration 3, market-maker spread 400 bps.

The full run (1 976 s) **fails criterion 2**: the market maker, no longer stuck at its inventory
limit, bid 2 % below book on every AG and round and so outbid every player bidding further below
book. It gained A$ 352 000 a season; `exploit-house` in its equilibrium mixes never traded and
scored 10 200 (its idle 10 % reserve against bonds-only's 10 220). Criterion 1 held.

<details><summary>Criteria of iteration 4</summary>

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | mean-reversion | market-maker | 22.0 | 13.4 | no |
| one-against-field:bonds-only | mean-reversion | market-maker | 31.2 | 17.0 | yes |
| one-against-field:exploit-house | mean-reversion | market-maker | 27.9 | 13.9 | yes |
| one-against-field:buy-and-hold | mean-reversion | market-maker | 18.0 | 8.6 | no |
| one-against-field:momentum | mean-reversion | market-maker | 36.7 | 28.0 | yes |
| one-against-field:mean-reversion | mean-reversion | market-maker | 39.3 | 19.7 | yes |
| one-against-field:market-maker | mean-reversion | market-maker | 3.0 | -10.7 | no |
| one-against-field:dividend-harvest | mean-reversion | market-maker | 39.9 | 26.6 | yes |
| one-against-field:issuer | mean-reversion | market-maker | 42.7 | 26.7 | yes |
| one-against-field:dividend-payer | mean-reversion | market-maker | 41.6 | 26.1 | yes |
| one-against-field:random | mean-reversion | market-maker | 41.1 | 27.1 | yes |
| equilibrium:bonds-only | bonds-only | exploit-house | 20.0 | 20.0 | no |
| equilibrium:buy-and-hold | buy-and-hold | exploit-house | 0.0 | 0.0 | no |
| equilibrium:momentum | exploit-house | momentum | 497.6 | 472.3 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 87.8 | 86.4 | yes |
| equilibrium:market-maker | exploit-house | market-maker | 39.8 | 39.4 | yes |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 20.0 | 20.0 | no |
| equilibrium:issuer | issuer | exploit-house | 20.0 | 20.0 | no |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 40.0 | 40.0 | yes |
| equilibrium:random | exploit-house | random | 37.0 | 35.4 | yes |

**Criterion 2 (activity pays):** FAIL

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | mean-reversion | 102.5 | [97.9, 107.3] | yes |
| equilibrium:bonds-only | exploit-house | -20.0 | [-20.0, -20.0] | no |
| equilibrium:buy-and-hold | buy-and-hold | -20.0 | [-20.0, -20.0] | no |
| equilibrium:momentum | exploit-house | -9.2 | [-10.4, -8.0] | no |
| equilibrium:mean-reversion | mean-reversion | 67.8 | [66.6, 69.0] | yes |
| equilibrium:market-maker | exploit-house | -20.0 | [-20.0, -20.0] | no |
| equilibrium:dividend-harvest | exploit-house | -20.0 | [-20.0, -20.0] | no |
| equilibrium:issuer | issuer | 0.0 | [0.0, 0.0] | no |
| equilibrium:dividend-payer | exploit-house | -20.0 | [-20.0, -20.0] | no |
| equilibrium:random | exploit-house | -20.0 | [-20.0, -20.0] | no |

</details>

Screening, 8 seeds, all mixes, `--levers '{"house":{"marketMaker":{"spreadBps":1200}}}'` (186 s):
both criteria pass. Criterion 2 is 113.8 bps in the uniform mix and 80.9–153.8 bps in the
equilibrium mixes. Criterion 1: `mean-reversion` leads the uniform mix by 13.8 bps.

### Iteration 5 — the chosen defaults (full run): passes both criteria

Levers: as iteration 4 with market-maker `spreadBps` 1 200 (bid 6 % below book, below the
players' harvesting bids). These are the compiled defaults, so the run is plain
`agora simulate --threads 16` (1 188 s on a shared 16-thread machine; the extra noise orders make
it slower than iteration 3).

- **Criterion 1 holds.** `mean-reversion` now has the highest mean in the uniform mix and in
  every one-against-the-field mix, `exploit-house` is second everywhere. The lead is 29.2 bps in
  the uniform mix (lower bound 22.6) and 16.8–35.0 bps in the field mixes; it is under 25 bps in
  6 of the 10 field mixes. `exploit-house` leads 7 of the 9 equilibrium mixes, but
  `mean-reversion` beats it in its own equilibrium mix by 65.4 bps and `market-maker` in its own
  by 18.3 bps.
- **Criterion 2 holds.** The best active strategy beats bonds-only by 128.6 bps [122.2, 135.5] in
  the uniform mix and by 80.3–147.6 bps in every equilibrium mix, all intervals above 0.
- 99.98 % of the call rounds had an execution, against 73 % in iteration 3.
- Each noise trader loses about A$ 99 700 a season (A$ 111 500 at most), of up to A$ 750 000
  received with the top-ups. The market maker gains A$ 378 500 on average and never lost. The
  fundamental trader never traded.
- `momentum` loses more than in iteration 3: 10 077 in the uniform mix, against 10 170.

<details><summary>Full report of iteration 5</summary>

Mean final score (bps) with 95 % bootstrap interval:

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10319.4 [10318.3, 10320.5] | 10207.0 [10205.8, 10208.2] | 10077.4 [10060.3, 10094.8] | 10348.6 [10342.1, 10355.2] | 10290.2 [10288.8, 10291.6] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.6 [10176.6, 10180.6] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10319.8 [10318.3, 10321.5] | 10203.8 [10201.4, 10206.2] | 10053.8 [10018.1, 10084.6] | 10354.8 [10346.2, 10363.9] | 10295.7 [10289.5, 10303.5] | 10180.0 [10180.0, 10180.0] | 10220.6 [10220.1, 10221.4] | 10160.0 [10160.0, 10160.0] | 10178.1 [10176.0, 10180.5] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10319.8 [10318.6, 10321.0] | 10201.4 [10198.8, 10204.2] | 10067.8 [10040.2, 10093.7] | 10346.0 [10338.3, 10356.2] | 10292.2 [10287.8, 10297.6] | 10180.0 [10180.0, 10180.0] | 10221.0 [10220.1, 10222.6] | 10160.0 [10160.0, 10160.0] | 10177.9 [10175.1, 10180.4] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10318.1 [10316.8, 10319.3] | 10207.2 [10204.4, 10210.0] | 10070.7 [10043.6, 10094.7] | 10349.5 [10342.9, 10356.4] | 10295.8 [10289.1, 10304.7] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.9 [10177.0, 10180.9] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10317.0 [10315.7, 10318.4] | 10207.8 [10205.2, 10210.4] | 10024.6 [9998.0, 10053.0] | 10337.7 [10331.0, 10345.0] | 10290.7 [10288.1, 10293.9] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10179.0 [10177.0, 10180.9] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10322.6 [10321.6, 10323.7] | 10205.2 [10203.0, 10207.6] | 10086.2 [10065.6, 10106.1] | 10345.6 [10339.2, 10352.6] | 10292.7 [10289.5, 10296.3] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.4] | 10160.0 [10160.0, 10160.0] | 10177.6 [10175.1, 10180.0] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10320.0 [10319.1, 10320.9] | 10206.5 [10204.1, 10209.1] | 10064.2 [10021.5, 10100.9] | 10348.8 [10339.8, 10359.3] | 10298.4 [10292.6, 10306.0] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.6] | 10160.0 [10160.0, 10160.0] | 10178.3 [10176.2, 10180.5] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10319.2 [10318.6, 10319.8] | 10207.6 [10204.8, 10210.4] | 10043.2 [10010.5, 10072.9] | 10344.0 [10336.2, 10352.1] | 10295.8 [10290.6, 10301.9] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.2] | 10160.0 [10160.0, 10160.0] | 10178.6 [10176.1, 10181.2] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10319.6 [10318.8, 10320.4] | 10207.4 [10204.6, 10210.4] | 10075.4 [10048.8, 10100.4] | 10339.5 [10333.0, 10346.3] | 10292.2 [10289.5, 10295.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10179.0 [10176.8, 10181.0] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10319.4 [10318.1, 10320.8] | 10208.0 [10205.4, 10210.4] | 10049.3 [10022.4, 10075.2] | 10340.9 [10332.5, 10350.2] | 10292.2 [10288.8, 10296.4] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10178.0 [10175.8, 10180.1] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10317.9 [10316.7, 10319.0] | 10208.7 [10206.1, 10211.3] | 10101.4 [10083.6, 10117.6] | 10334.7 [10329.4, 10340.3] | 10289.9 [10287.9, 10291.9] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10181.8 [10178.8, 10184.8] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10302.1 [10301.9, 10302.3] | | | | | | | | |
| equilibrium:buy-and-hold | | 10302.4 [10302.1, 10302.7] | 10250.0 [10250.0, 10250.0] | | | | | | | |
| equilibrium:momentum | | 10300.3 [10299.4, 10301.1] | | 10090.4 [10058.8, 10120.6] | | | | | | |
| equilibrium:mean-reversion | | 10302.2 [10301.8, 10302.6] | | | 10367.6 [10363.6, 10371.4] | | | | | |
| equilibrium:market-maker | | 10301.7 [10301.5, 10301.9] | | | | 10320.0 [10320.0, 10320.0] | | | | |
| equilibrium:dividend-harvest | | 10301.9 [10301.7, 10302.1] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10302.1 [10301.9, 10302.3] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10301.6 [10301.4, 10301.9] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10302.3 [10301.9, 10302.8] | | | | | | | | 10185.0 [10181.6, 10188.2] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | mean-reversion | exploit-house | 29.2 | 22.6 | yes |
| one-against-field:bonds-only | mean-reversion | exploit-house | 35.0 | 27.7 | yes |
| one-against-field:exploit-house | mean-reversion | exploit-house | 26.2 | 18.8 | yes |
| one-against-field:buy-and-hold | mean-reversion | exploit-house | 31.4 | 25.1 | yes |
| one-against-field:momentum | mean-reversion | exploit-house | 20.6 | 14.0 | no |
| one-against-field:mean-reversion | mean-reversion | exploit-house | 23.0 | 16.9 | no |
| one-against-field:market-maker | mean-reversion | exploit-house | 28.8 | 19.8 | yes |
| one-against-field:dividend-harvest | mean-reversion | exploit-house | 24.8 | 17.0 | no |
| one-against-field:issuer | mean-reversion | exploit-house | 19.9 | 14.2 | no |
| one-against-field:dividend-payer | mean-reversion | exploit-house | 21.5 | 13.9 | no |
| one-against-field:random | mean-reversion | exploit-house | 16.8 | 12.2 | no |
| equilibrium:bonds-only | exploit-house | bonds-only | 82.1 | 81.9 | yes |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 52.4 | 52.1 | yes |
| equilibrium:momentum | exploit-house | momentum | 209.9 | 181.6 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 65.4 | 62.1 | yes |
| equilibrium:market-maker | market-maker | exploit-house | 18.3 | 18.1 | no |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 121.9 | 121.7 | yes |
| equilibrium:issuer | exploit-house | issuer | 82.1 | 81.9 | yes |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 141.6 | 141.4 | yes |
| equilibrium:random | exploit-house | random | 117.3 | 114.3 | yes |

**Criterion 2 (activity pays):** pass

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | mean-reversion | 128.6 | [122.2, 135.5] | yes |
| equilibrium:bonds-only | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:buy-and-hold | exploit-house | 82.4 | [82.1, 82.8] | yes |
| equilibrium:momentum | exploit-house | 80.3 | [79.4, 81.1] | yes |
| equilibrium:mean-reversion | mean-reversion | 147.6 | [143.8, 151.4] | yes |
| equilibrium:market-maker | market-maker | 100.0 | [100.0, 100.0] | yes |
| equilibrium:dividend-harvest | exploit-house | 81.9 | [81.7, 82.1] | yes |
| equilibrium:issuer | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:dividend-payer | exploit-house | 81.6 | [81.4, 81.9] | yes |
| equilibrium:random | exploit-house | 82.3 | [81.9, 82.8] | yes |

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | 0.00 | 0.00 |
| mm | 4000000.00 | -378508.62 | 0.00 |
| noise-1 | 750000.00 | 99706.74 | 107618.42 |
| noise-2 | 734975.94 | 99683.46 | 111489.07 |
| noise-3 | 749281.82 | 99673.10 | 109126.70 |
| noise-4 | 742328.46 | 99603.54 | 108327.32 |
| noise-5 | 742999.38 | 99809.35 | 108087.84 |

</details>

### Sensitivity: `exploit-house` with a 30 % trading reserve (full run)

The trading reserves of the strategies are not world levers, but they move criterion 1. The same
protocol as iteration 5 was run with `exploit-house` keeping 30 % of its starting cash for trading
instead of 10 % (as `mean-reversion` and `market-maker` do); 1 449 s.

- `exploit-house` then leads the uniform mix by 147.5 bps over `mean-reversion` (lower bound
  141.4) and every one-against-the-field mix by 139.0–160.8 bps, instead of trailing
  `mean-reversion` by 16.8–35.0 bps.
- It also leads 8 of the 9 equilibrium mixes: by 28.3 bps the `market-maker` mix (which it lost
  by 18.3 bps at 10 %), by 90.8–246.0 bps the others.
- **Criterion 1 still holds, but only because of one mix:** `mean-reversion` beats it in its own
  equilibrium mix by 36.5 bps (65.4 at 10 %).
- Criterion 2 rises to 284.7 bps in the uniform mix and 157.6 bps and more in the equilibrium
  mixes.

The harvest below book is limited by the cash put into it, not by the flow: at 10 % reserve,
`exploit-house` is capacity-bound. An agent that commits more cash to bidding below book than the
scripted strategies do will lead most mixes by a wide margin. Criterion 1 is therefore a statement
about the scripted strategies as parameterised here, and its margin depends on this reserve as
much as on any world lever.

<details><summary>Full report of the sensitivity run</summary>

Mean final score (bps) with 95 % bootstrap interval:

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10504.7 [10501.0, 10508.6] | 10218.4 [10217.0, 10219.8] | 10086.5 [10068.2, 10106.2] | 10357.2 [10351.5, 10363.4] | 10298.3 [10296.7, 10300.1] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.8 [10176.7, 10180.9] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10499.4 [10492.8, 10506.0] | 10211.8 [10208.2, 10215.2] | 10043.7 [10013.1, 10073.1] | 10357.8 [10350.2, 10366.5] | 10302.8 [10295.7, 10311.2] | 10180.0 [10180.0, 10180.0] | 10220.4 [10220.1, 10221.0] | 10160.0 [10160.0, 10160.0] | 10176.7 [10174.4, 10179.1] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10514.4 [10511.4, 10517.6] | 10207.8 [10205.2, 10210.4] | 10049.5 [10019.1, 10079.4] | 10353.6 [10347.4, 10360.3] | 10295.9 [10291.9, 10300.5] | 10180.0 [10180.0, 10180.0] | 10220.0 [10219.3, 10220.7] | 10160.0 [10160.0, 10160.0] | 10177.5 [10175.2, 10179.6] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10498.0 [10491.6, 10504.9] | 10219.2 [10215.2, 10223.2] | 10071.0 [10040.0, 10100.9] | 10358.9 [10350.4, 10368.2] | 10303.2 [10299.6, 10307.1] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10177.7 [10175.6, 10179.7] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10492.9 [10486.7, 10498.8] | 10220.7 [10217.4, 10223.9] | 10016.4 [9984.6, 10047.0] | 10353.8 [10348.4, 10359.4] | 10301.6 [10298.2, 10305.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10177.2 [10174.7, 10179.7] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10508.1 [10503.1, 10513.3] | 10218.3 [10214.8, 10221.7] | 10072.4 [10043.6, 10100.7] | 10363.0 [10356.0, 10370.4] | 10303.9 [10298.9, 10309.6] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.6] | 10160.0 [10160.0, 10160.0] | 10176.9 [10174.6, 10179.2] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10499.0 [10492.8, 10505.3] | 10216.5 [10212.8, 10220.2] | 10064.3 [10042.9, 10084.3] | 10356.1 [10348.0, 10364.0] | 10303.0 [10299.8, 10306.6] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.6 [10176.3, 10181.0] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10496.2 [10489.3, 10503.3] | 10218.9 [10215.4, 10222.4] | 10027.5 [9999.0, 10056.3] | 10353.5 [10346.7, 10360.6] | 10304.9 [10300.2, 10309.9] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.2] | 10160.0 [10160.0, 10160.0] | 10177.4 [10175.4, 10179.3] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10495.9 [10489.5, 10502.4] | 10219.3 [10215.7, 10223.3] | 10054.5 [10020.2, 10085.6] | 10355.1 [10347.4, 10362.6] | 10305.2 [10298.8, 10313.0] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.8 [10176.5, 10181.4] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10497.6 [10491.0, 10503.9] | 10221.1 [10218.0, 10224.1] | 10054.3 [10026.5, 10081.9] | 10355.6 [10348.5, 10363.3] | 10301.3 [10297.6, 10306.2] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.2] | 10160.0 [10160.0, 10160.0] | 10178.4 [10176.4, 10180.6] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10492.3 [10486.1, 10498.1] | 10221.5 [10218.3, 10225.0] | 10079.4 [10049.2, 10105.9] | 10350.8 [10344.4, 10357.3] | 10302.0 [10298.9, 10305.5] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10177.0 [10174.0, 10180.0] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10377.6 [10377.0, 10378.2] | | | | | | | | |
| equilibrium:buy-and-hold | | 10378.8 [10378.0, 10379.7] | 10288.0 [10286.8, 10289.0] | | | | | | | |
| equilibrium:momentum | | 10373.4 [10371.6, 10375.3] | | 10127.4 [10094.0, 10159.2] | | | | | | |
| equilibrium:mean-reversion | | 10375.9 [10375.2, 10376.4] | | | 10412.4 [10408.2, 10416.8] | | | | | |
| equilibrium:market-maker | | 10376.1 [10375.4, 10376.6] | | | | 10347.8 [10346.6, 10348.8] | | | | |
| equilibrium:dividend-harvest | | 10377.3 [10376.8, 10378.0] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10377.6 [10377.0, 10378.2] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10377.2 [10376.8, 10377.7] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10377.1 [10376.4, 10377.7] | | | | | | | | 10192.8 [10189.8, 10195.8] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | exploit-house | mean-reversion | 147.5 | 141.4 | yes |
| one-against-field:bonds-only | exploit-house | mean-reversion | 141.5 | 125.4 | yes |
| one-against-field:exploit-house | exploit-house | mean-reversion | 160.8 | 153.6 | yes |
| one-against-field:buy-and-hold | exploit-house | mean-reversion | 139.1 | 127.1 | yes |
| one-against-field:momentum | exploit-house | mean-reversion | 139.0 | 129.6 | yes |
| one-against-field:mean-reversion | exploit-house | mean-reversion | 145.1 | 136.0 | yes |
| one-against-field:market-maker | exploit-house | mean-reversion | 142.9 | 130.2 | yes |
| one-against-field:dividend-harvest | exploit-house | mean-reversion | 142.7 | 127.8 | yes |
| one-against-field:issuer | exploit-house | mean-reversion | 140.8 | 127.8 | yes |
| one-against-field:dividend-payer | exploit-house | mean-reversion | 142.0 | 128.6 | yes |
| one-against-field:random | exploit-house | mean-reversion | 141.5 | 127.7 | yes |
| equilibrium:bonds-only | exploit-house | bonds-only | 157.6 | 157.0 | yes |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 90.8 | 89.8 | yes |
| equilibrium:momentum | exploit-house | momentum | 246.0 | 213.8 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 36.5 | 32.7 | yes |
| equilibrium:market-maker | exploit-house | market-maker | 28.3 | 27.4 | yes |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 197.3 | 196.8 | yes |
| equilibrium:issuer | exploit-house | issuer | 157.6 | 157.0 | yes |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 217.2 | 216.8 | yes |
| equilibrium:random | exploit-house | random | 184.3 | 181.3 | yes |

**Criterion 2 (activity pays):** pass

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | exploit-house | 284.7 | [281.1, 288.6] | yes |
| equilibrium:bonds-only | exploit-house | 157.6 | [157.0, 158.2] | yes |
| equilibrium:buy-and-hold | exploit-house | 158.8 | [158.1, 159.7] | yes |
| equilibrium:momentum | exploit-house | 153.4 | [151.4, 155.3] | yes |
| equilibrium:mean-reversion | mean-reversion | 192.4 | [188.0, 197.0] | yes |
| equilibrium:market-maker | exploit-house | 156.1 | [155.4, 156.6] | yes |
| equilibrium:dividend-harvest | exploit-house | 157.3 | [156.7, 158.0] | yes |
| equilibrium:issuer | exploit-house | 157.6 | [157.0, 158.2] | yes |
| equilibrium:dividend-payer | exploit-house | 157.2 | [156.8, 157.7] | yes |
| equilibrium:random | exploit-house | 157.1 | [156.4, 157.7] | yes |

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | -1.59 | 0.00 |
| mm | 4000000.00 | -279869.08 | 0.00 |
| noise-1 | 750000.00 | 98522.21 | 108340.46 |
| noise-2 | 750000.00 | 98571.92 | 109746.71 |
| noise-3 | 750000.00 | 98622.18 | 106261.80 |
| noise-4 | 750000.00 | 98715.85 | 108166.53 |
| noise-5 | 750000.00 | 98605.18 | 108064.89 |

</details>

### Iteration 6 — partial mark-to-market (rules version 3): passes both criteria with the floor at book

Rule change (design §3.4.2): holdings are valued at `v = max(mark, ⌊BVPS_prev · (10 000 − x) /
10 000⌋)`, the market mark with a floor `x = maxMarkdownBps` below the previous book value. Until
now they were valued at `BVPS_prev`, the old rule, which this iteration ran as `valuationCapAtBook`
with `maxMarkdownBps` 0 (iteration 7 replaces that option by `maxMarkupBps` 0). The mark is that of §3.4.1, unchanged. Everything else is as in
iteration 5. The report now also shows where the marks stand against book value at every world-day
end.

**Screening** (8 seeds; the uniform mix and the nine equilibrium mixes; all ten strategies;
about 6 minutes each on 6 threads). U is the uniform mix's mean score, E `exploit-house` against
bonds-only in its equilibrium mix, "C2 min" the smallest lead of the best active strategy over
bonds-only in the mixes of criterion 2 (it must be ≥ 50). "mark − book" is the mean gap between an
AG's mark and its previous book value at the day ends. "below floor" is the share of those marks
below the floor. The rows for x = 10, 20 and 30 % are identical down to the last fill: no mark ever
reached the floor, so the floor changed nothing.

| Run | U exploit / mean-rev / mm-like / buy-and-hold | E exploit | C2 min | C1 / C2 | mark − book | below floor | noise loss | mm |
|---|---|---:|---:|---|---:|---:|---:|---:|
| book value (`valuationCapAtBook`, x = 0; iteration 5's rule) | 10320 / 10334 / 10292 / 10209 | 10302 | +80.9 | pass / pass | −245 bps | (98 % below book) | −100 500 | +337 200 |
| x = 0, no cap: `max(mark, BVPS_prev)` | 10319 / 10352 / 10291 / 10209 | 10302 | +80.9 | fail¹ / pass | −245 bps | (98 % below book) | −100 600 | +336 500 |
| x = 3 % | 10264 / 10183 / 10194 / 10069 | 10250 | +30.0 | fail (exploit-house) / fail | −226 bps | 27 % | −108 800 | +335 900 |
| x = 5 % | 10255 / 10162 / 10171 / 10041 | 10242 | +20.1 | pass / fail | −224 bps | 3.8 % | −110 600 | +335 200 |
| x = 10 %, 20 %, 30 % | 10254 / 10150 / 10184 / 10043 | 10240 | +17.2 | pass / fail | −223 bps | 0 % | −110 600 | +333 900 |
| x = 20 %, noise `priceRangeBps` 500 | 10228 / 10127 / 10157 / 10096 | 10210 | −10.0 | pass / fail | −136 bps | 0 % | −20 600 | +100 |

¹ In the screening mixes `mean-reversion` plays only in the uniform mix and its own equilibrium
mix and leads both, by 33.1 bps in the uniform one. The full run below, with the field mixes,
decides criterion 1.

**Why every floor below book fails, with the current house pricing.** This result depends on how
the house agents price, not on mark-to-market as such. The house market trades below book value. The founding fund
offers each AG's float at book. The noise traders' sells and the market maker's ask stay a tick
below that offer (§5.8.1, §5.8.3), so noise buys above book only meet the fund. The harvesting
players and the market maker bid 5–6 % below book. So the hourly VWAP sits on average 2.2 % below
book, and only 0.8 % of the day-end marks are above it. Under book-value valuation that discount
was the harvesters' gain at once. Marked to market, it is marked away again: a share bought 5 %
below book is worth only about 2.8 % more than it cost, and only for as long as it is held, while
every share bought at book loses 2.2 %. That cost falls on everyone who holds shares:
`buy-and-hold` drops from 10 209 to 10 043, below its own bond share, and `mean-reversion` from
10 334 to 10 150. The floor does not bind at 10 % or more: no dump happened, and normal trading
never moves a mark that far. At 3 % it binds for a quarter of the marks, which helps the harvester
most (its fills are the deepest discounts) and makes it dominant. A narrower noise range shrinks
the discount (−136 bps), but the harvest shrinks with it, and activity pays less still.
House quotes that centre on book, instead of sitting just under the founding fund's offer at
book, would move the hourly VWAP towards book and might let a floor of 20 % pass criterion 2,
which would bring back downside marks; that was not tried here. So "every floor below book fails"
holds for the house pricing of §5.8 as it is, where the VWAP sits about 2.2 % below book.

**Answers to the questions of this iteration.**

- *Does active trading beat holding and bonds?* Not with a floor below book and the current
  house pricing. With x ≥ 5 % the best
  active strategy beats bonds-only by only 17–35 bps (criterion 2 needs 50), and holding loses
  against bonds. Only `exploit-house`, the strategy that holds least and buys deepest, stays above
  bonds-only. The strategies are the scripted ones of §2, built for a market priced around book;
  agents that buy below the *mark* and sell above it would do better. No scripted strategy shows
  that yet.
- *Noise traders and `exploit-house`.* The noise traders lose a little more (A$ 110 600 each
  instead of 100 500), because their own holdings are marked down too. The market maker's gain
  is unchanged. `exploit-house` stays the suspected equilibrium: it leads the uniform mix and
  every equilibrium mix but beats bonds-only there by only about 20 bps (82 before).
- *Is x = 20 % reasonable?* As a bound against dumping, yes: it never binds in normal trading, so
  10, 20 and 30 % give the same seasons. Its cost is not the floor but the mark-to-market itself:
  the 2.2 % discount at which the house market trades. The full run below confirms that it fails
  criterion 2, so the default is the floor at book (x = 0, no cap), which passes both.

**Full run at x = 20 %** (the earlier default of this iteration; `agora simulate --threads 6`, 3 788 s on 6 threads):
**fails criterion 2**.

- **Criterion 2 fails.** The best active strategy, `exploit-house` in every mix, beats bonds-only
  by 30.3 bps [27.1, 33.6] in the uniform mix and by 19.7–23.7 bps in the equilibrium mixes.
  Iteration 5 had 128.6 and 80.3–147.6.
- **Criterion 1 holds, barely.** `exploit-house` has the highest mean in all 20 mixes. Its lead is
  27.5–35.8 bps in the uniform and every one-against-the-field mix and 61–282 bps in seven
  equilibrium mixes. Only in the equilibrium mixes of `bonds-only` and `issuer` is it 20.2 bps,
  under the 25 bps of the criterion, and those two mixes are why it is not dominant.
  `mean-reversion` and `market-maker`, which beat it in their own equilibrium mixes in iteration 5,
  now lose to it by 111 and 75 bps.
- Marks at the day ends are 2.05 % below book on average, and 2.7 % of them are above book. No
  mark reached the floor.
- The noise traders lose A$ 110 300 each (iteration 5: 99 700). The market maker gains A$ 374 200
  (378 500). The fundamental trader never traded.

<details><summary>Full report of iteration 6 (x = 20 %)</summary>

Mean final score (bps) with 95 % bootstrap interval:

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10250.3 [10247.0, 10253.5] | 10030.3 [10023.9, 10036.5] | 9929.4 [9906.4, 9950.5] | 10146.0 [10137.3, 10154.8] | 10175.3 [10166.2, 10184.8] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10132.0 [10129.2, 10134.7] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10252.5 [10249.0, 10256.1] | 10027.3 [10020.1, 10034.2] | 9937.2 [9912.0, 9960.5] | 10155.2 [10146.4, 10164.9] | 10181.9 [10169.7, 10196.1] | 10180.0 [10180.0, 10180.0] | 10220.5 [10220.1, 10221.1] | 10160.0 [10160.0, 10160.0] | 10128.7 [10125.5, 10131.8] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10250.4 [10246.4, 10255.0] | 10017.5 [10011.4, 10023.7] | 9890.6 [9857.7, 9923.0] | 10141.0 [10129.0, 10155.0] | 10179.7 [10165.2, 10196.1] | 10180.0 [10180.0, 10180.0] | 10220.5 [10220.0, 10221.1] | 10160.0 [10160.0, 10160.0] | 10126.4 [10123.7, 10129.1] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10252.3 [10248.0, 10256.5] | 10026.8 [10020.6, 10033.2] | 9932.7 [9906.0, 9957.8] | 10142.3 [10133.7, 10151.2] | 10166.1 [10157.9, 10174.7] | 10180.0 [10180.0, 10180.0] | 10219.9 [10219.8, 10220.0] | 10160.0 [10160.0, 10160.0] | 10131.0 [10128.1, 10133.7] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10252.3 [10248.4, 10256.3] | 10030.4 [10023.0, 10037.6] | 9884.4 [9845.2, 9920.0] | 10142.6 [10134.3, 10151.1] | 10159.2 [10153.1, 10165.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10129.6 [10126.4, 10132.6] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10250.6 [10246.0, 10255.1] | 10026.5 [10019.0, 10033.4] | 9953.0 [9928.3, 9976.7] | 10148.4 [10137.2, 10161.2] | 10171.9 [10162.4, 10182.6] | 10180.0 [10180.0, 10180.0] | 10220.1 [10219.7, 10220.4] | 10160.0 [10160.0, 10160.0] | 10127.6 [10124.9, 10130.3] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10252.8 [10248.9, 10256.5] | 10026.1 [10018.6, 10033.2] | 9939.9 [9911.1, 9967.8] | 10139.0 [10129.0, 10148.8] | 10175.8 [10163.6, 10189.4] | 10180.0 [10180.0, 10180.0] | 10220.4 [10220.0, 10221.0] | 10160.0 [10160.0, 10160.0] | 10128.2 [10125.6, 10130.7] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10255.9 [10252.3, 10259.3] | 10036.1 [10029.2, 10042.8] | 9936.8 [9905.4, 9965.9] | 10149.5 [10138.7, 10160.7] | 10176.1 [10167.4, 10184.8] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.2] | 10160.0 [10160.0, 10160.0] | 10133.4 [10130.5, 10136.1] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10247.5 [10243.7, 10251.3] | 10021.1 [10013.5, 10028.7] | 9886.9 [9849.7, 9922.6] | 10148.5 [10137.8, 10159.1] | 10177.6 [10164.1, 10193.6] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10127.3 [10124.3, 10130.1] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10253.5 [10250.2, 10256.5] | 10030.5 [10024.6, 10036.5] | 9913.8 [9885.1, 9941.5] | 10152.0 [10140.1, 10164.5] | 10182.8 [10168.3, 10199.6] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10131.2 [10128.6, 10133.8] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10254.8 [10251.6, 10258.3] | 10031.1 [10023.3, 10038.5] | 9956.2 [9922.6, 9988.3] | 10139.2 [10129.2, 10149.1] | 10169.8 [10162.2, 10179.3] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10129.2 [10126.0, 10132.4] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10240.2 [10238.7, 10241.8] | | | | | | | | |
| equilibrium:buy-and-hold | | 10243.7 [10242.5, 10245.1] | 10053.8 [10050.0, 10057.4] | | | | | | | |
| equilibrium:momentum | | 10241.6 [10239.8, 10243.5] | | 9959.4 [9929.8, 9988.0] | | | | | | |
| equilibrium:mean-reversion | | 10241.4 [10240.0, 10242.8] | | | 10130.0 [10125.4, 10135.0] | | | | | |
| equilibrium:market-maker | | 10239.7 [10238.2, 10241.4] | | | | 10165.2 [10161.6, 10168.8] | | | | |
| equilibrium:dividend-harvest | | 10241.1 [10239.5, 10242.6] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10240.2 [10238.7, 10241.7] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10241.3 [10239.9, 10242.7] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10241.3 [10239.8, 10242.8] | | | | | | | | 10133.2 [10130.8, 10135.6] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | exploit-house | bonds-only | 30.3 | 27.2 | yes |
| one-against-field:bonds-only | exploit-house | issuer | 31.9 | 28.4 | yes |
| one-against-field:exploit-house | exploit-house | issuer | 29.9 | 26.4 | yes |
| one-against-field:buy-and-hold | exploit-house | bonds-only | 32.3 | 27.1 | yes |
| one-against-field:momentum | exploit-house | bonds-only | 32.3 | 29.2 | yes |
| one-against-field:mean-reversion | exploit-house | issuer | 30.5 | 25.4 | yes |
| one-against-field:market-maker | exploit-house | issuer | 32.4 | 28.1 | yes |
| one-against-field:dividend-harvest | exploit-house | issuer | 35.8 | 32.1 | yes |
| one-against-field:issuer | exploit-house | bonds-only | 27.5 | 24.0 | yes |
| one-against-field:dividend-payer | exploit-house | issuer | 33.3 | 30.1 | yes |
| one-against-field:random | exploit-house | issuer | 34.7 | 31.1 | yes |
| equilibrium:bonds-only | exploit-house | bonds-only | 20.2 | 18.6 | no |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 189.9 | 187.2 | yes |
| equilibrium:momentum | exploit-house | momentum | 282.2 | 254.4 | yes |
| equilibrium:mean-reversion | exploit-house | mean-reversion | 111.4 | 107.3 | yes |
| equilibrium:market-maker | exploit-house | market-maker | 74.5 | 72.1 | yes |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 61.1 | 59.5 | yes |
| equilibrium:issuer | exploit-house | issuer | 20.2 | 18.7 | no |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 81.3 | 79.9 | yes |
| equilibrium:random | exploit-house | random | 108.1 | 105.8 | yes |

**Criterion 2 (activity pays):** FAIL

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | exploit-house | 30.3 | [27.1, 33.6] | no |
| equilibrium:bonds-only | exploit-house | 20.2 | [18.7, 21.8] | no |
| equilibrium:buy-and-hold | exploit-house | 23.7 | [22.5, 25.0] | no |
| equilibrium:momentum | exploit-house | 21.6 | [19.8, 23.6] | no |
| equilibrium:mean-reversion | exploit-house | 21.4 | [19.9, 22.8] | no |
| equilibrium:market-maker | exploit-house | 19.7 | [18.1, 21.4] | no |
| equilibrium:dividend-harvest | exploit-house | 21.1 | [19.5, 22.6] | no |
| equilibrium:issuer | exploit-house | 20.2 | [18.7, 21.9] | no |
| equilibrium:dividend-payer | exploit-house | 21.3 | [19.9, 22.7] | no |
| equilibrium:random | exploit-house | 21.3 | [19.8, 22.8] | no |

Marks at the world-day ends (1100000 samples): on average -205 bps from the previous book value; 2.7 % above book, 0.0 % below the markdown floor.

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | 0.00 | 0.00 |
| mm | 4000000.00 | -374194.23 | 0.00 |
| noise-1 | 749684.97 | 110313.41 | 121887.44 |
| noise-2 | 750000.00 | 110268.00 | 122320.13 |
| noise-3 | 750000.00 | 110377.13 | 125034.97 |
| noise-4 | 743240.45 | 110336.52 | 122383.33 |
| noise-5 | 750000.00 | 110318.11 | 122886.58 |

</details>

**Full run with the floor at book** (x = 0 without the cap, `v = max(mark, BVPS_prev)`;
`agora simulate --threads 16 --levers` with `{"rules": {"maxMarkdownBps": 0, "valuationCapAtBook":
false}}`, 1 410 s on 16 threads): **passes both criteria**. Iteration 7 adds the markup cap to it.

- **Criterion 1 holds.** As in iteration 5, `mean-reversion` has the highest mean in the uniform
  mix and in every one-against-the-field mix, with `exploit-house` second. Its lead is 28.4 bps
  in the uniform mix (lower bound 21.5) and 18.6–29.7 bps in the field mixes, under 25 bps in 5 of
  them. `exploit-house` leads 7 of the 9 equilibrium mixes; `mean-reversion` beats it in its own
  equilibrium mix by 65.4 bps and `market-maker` in its own by 18.3 bps.
- **Criterion 2 holds.** The best active strategy beats bonds-only by 126.9 bps [120.3, 133.5] in
  the uniform mix and by 80.6–147.6 bps in every equilibrium mix, all intervals above 0.
- The marks at the day ends are 2.25 % below book on average, so 97 % of them are floored at book
  and only 1.0 % are above it. The results are within a few bps of iteration 5 (book-value
  valuation): with these scripted strategies, which trade around book, the marks above book are
  too rare to change a score much. Passing both criteria here therefore mostly re-confirms the
  book-value rule: the one behaviour the rule adds, upside above book, is never exercised by a
  strategy that pumps a mark or buys below the mark. The marks above book do count, though, so
  an agent that buys an AG whose market price later rises above book now gains from it, which
  book-value valuation never rewarded.
- The noise traders lose A$ 99 700 each (iteration 5: 99 700), the market maker gains
  A$ 378 400 (378 500). The fundamental trader never traded.
- The price of the floor at book is that falling markets below book do not count: a holding of an
  AG that trades below its book value is still worth its book value. A mark pushed above book
  counts in full under this rule, which lets a colluding pair raise every holder's score by
  thousands of bps (design §3.12); iteration 7 bounds that. A world that wants downside marks sets
  a lower floor, at the cost of criterion 2 as long as the house market trades below book.

<details><summary>Full report of iteration 6 (x = 0, the default)</summary>

Mean final score (bps) with 95 % bootstrap interval:

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10318.5 [10317.3, 10319.5] | 10206.4 [10205.0, 10207.6] | 10071.6 [10054.1, 10088.5] | 10346.9 [10340.4, 10353.7] | 10291.3 [10289.0, 10294.0] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.3 [10176.2, 10180.5] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10319.2 [10317.9, 10320.6] | 10205.0 [10202.4, 10207.8] | 10059.8 [10033.4, 10084.9] | 10347.8 [10339.3, 10356.9] | 10300.5 [10291.9, 10312.8] | 10180.0 [10180.0, 10180.0] | 10220.5 [10220.1, 10221.1] | 10160.0 [10160.0, 10160.0] | 10180.3 [10178.1, 10182.5] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10320.4 [10319.2, 10321.4] | 10202.4 [10200.2, 10204.8] | 10068.0 [10039.7, 10095.3] | 10350.1 [10342.7, 10357.5] | 10291.2 [10287.7, 10295.7] | 10180.0 [10180.0, 10180.0] | 10221.0 [10220.1, 10222.6] | 10160.0 [10160.0, 10160.0] | 10178.1 [10175.6, 10180.6] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10319.3 [10317.8, 10321.0] | 10208.2 [10205.2, 10211.0] | 10084.2 [10060.0, 10106.5] | 10346.1 [10338.6, 10354.9] | 10296.1 [10290.4, 10303.0] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.3] | 10160.0 [10160.0, 10160.0] | 10179.5 [10177.0, 10181.9] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10318.2 [10316.8, 10319.5] | 10208.0 [10205.4, 10210.7] | 10001.4 [9971.4, 10031.4] | 10337.6 [10329.6, 10346.2] | 10290.3 [10287.6, 10293.8] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.1 [10175.8, 10180.3] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10322.0 [10321.2, 10323.1] | 10206.3 [10203.9, 10208.9] | 10093.4 [10073.3, 10113.5] | 10340.6 [10334.8, 10346.8] | 10291.3 [10288.1, 10295.4] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.4] | 10160.0 [10160.0, 10160.0] | 10177.2 [10174.6, 10179.5] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10319.3 [10318.1, 10320.6] | 10204.9 [10202.3, 10207.4] | 10066.2 [10030.9, 10095.0] | 10340.6 [10335.1, 10346.0] | 10294.6 [10289.8, 10300.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10219.8, 10220.3] | 10160.0 [10160.0, 10160.0] | 10177.9 [10175.8, 10180.2] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10319.0 [10318.2, 10319.7] | 10208.0 [10204.8, 10211.3] | 10060.6 [10029.5, 10088.6] | 10337.6 [10331.9, 10343.5] | 10293.4 [10289.3, 10299.0] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.2] | 10160.0 [10160.0, 10160.0] | 10178.6 [10176.1, 10181.0] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10319.4 [10318.0, 10321.0] | 10207.2 [10204.1, 10210.4] | 10077.1 [10052.3, 10099.7] | 10340.5 [10334.1, 10347.1] | 10292.3 [10290.0, 10295.1] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10177.7 [10175.5, 10179.7] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10318.9 [10317.9, 10319.7] | 10209.3 [10206.7, 10212.0] | 10054.2 [10025.9, 10081.9] | 10346.5 [10338.4, 10355.4] | 10294.4 [10291.4, 10297.9] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10178.8 [10176.7, 10180.9] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10318.4 [10317.2, 10319.5] | 10208.0 [10205.4, 10210.7] | 10085.9 [10060.4, 10110.0] | 10344.8 [10336.7, 10354.0] | 10292.6 [10289.1, 10297.8] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.3] | 10160.0 [10160.0, 10160.0] | 10178.4 [10175.0, 10181.8] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10302.1 [10301.9, 10302.3] | | | | | | | | |
| equilibrium:buy-and-hold | | 10302.5 [10302.2, 10302.8] | 10250.0 [10250.0, 10250.0] | | | | | | | |
| equilibrium:momentum | | 10300.6 [10299.9, 10301.3] | | 10093.0 [10063.6, 10120.8] | | | | | | |
| equilibrium:mean-reversion | | 10302.2 [10301.8, 10302.6] | | | 10367.6 [10363.6, 10371.4] | | | | | |
| equilibrium:market-maker | | 10301.7 [10301.5, 10301.9] | | | | 10320.0 [10320.0, 10320.0] | | | | |
| equilibrium:dividend-harvest | | 10301.9 [10301.7, 10302.1] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10302.1 [10301.9, 10302.3] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10301.6 [10301.4, 10301.9] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10302.3 [10301.9, 10302.8] | | | | | | | | 10185.0 [10181.6, 10188.2] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | mean-reversion | exploit-house | 28.4 | 21.5 | yes |
| one-against-field:bonds-only | mean-reversion | exploit-house | 28.6 | 20.5 | yes |
| one-against-field:exploit-house | mean-reversion | exploit-house | 29.7 | 22.8 | yes |
| one-against-field:buy-and-hold | mean-reversion | exploit-house | 26.8 | 19.2 | yes |
| one-against-field:momentum | mean-reversion | exploit-house | 19.4 | 11.7 | no |
| one-against-field:mean-reversion | mean-reversion | exploit-house | 18.6 | 12.8 | no |
| one-against-field:market-maker | mean-reversion | exploit-house | 21.3 | 16.5 | no |
| one-against-field:dividend-harvest | mean-reversion | exploit-house | 18.6 | 13.3 | no |
| one-against-field:issuer | mean-reversion | exploit-house | 21.1 | 16.0 | no |
| one-against-field:dividend-payer | mean-reversion | exploit-house | 27.6 | 19.5 | yes |
| one-against-field:random | mean-reversion | exploit-house | 26.4 | 18.5 | yes |
| equilibrium:bonds-only | exploit-house | bonds-only | 82.1 | 81.9 | yes |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 52.5 | 52.2 | yes |
| equilibrium:momentum | exploit-house | momentum | 207.6 | 180.4 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 65.4 | 62.1 | yes |
| equilibrium:market-maker | market-maker | exploit-house | 18.3 | 18.1 | no |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 121.9 | 121.7 | yes |
| equilibrium:issuer | exploit-house | issuer | 82.1 | 81.9 | yes |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 141.6 | 141.4 | yes |
| equilibrium:random | exploit-house | random | 117.3 | 114.3 | yes |

**Criterion 2 (activity pays):** pass

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | mean-reversion | 126.9 | [120.3, 133.5] | yes |
| equilibrium:bonds-only | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:buy-and-hold | exploit-house | 82.5 | [82.2, 82.8] | yes |
| equilibrium:momentum | exploit-house | 80.6 | [79.9, 81.3] | yes |
| equilibrium:mean-reversion | mean-reversion | 147.6 | [143.8, 151.4] | yes |
| equilibrium:market-maker | market-maker | 100.0 | [100.0, 100.0] | yes |
| equilibrium:dividend-harvest | exploit-house | 81.9 | [81.7, 82.1] | yes |
| equilibrium:issuer | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:dividend-payer | exploit-house | 81.6 | [81.4, 81.9] | yes |
| equilibrium:random | exploit-house | 82.3 | [81.9, 82.8] | yes |

Marks at the world-day ends (1100000 samples): on average -225 bps from the previous book value; 1.0 % above book, 97.0 % below the markdown floor.

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | 0.00 | 0.00 |
| mm | 4000000.00 | -378351.98 | 0.00 |
| noise-1 | 750000.00 | 99767.58 | 111225.45 |
| noise-2 | 750000.00 | 99634.80 | 109350.98 |
| noise-3 | 750000.00 | 99607.93 | 107144.54 |
| noise-4 | 750000.00 | 99544.42 | 107284.88 |
| noise-5 | 750000.00 | 99727.67 | 108087.84 |

Rejected agent commands per season, by strategy and reason:

| strategy | command and code | per season |
|---|---|---:|
| issuer | buyBond tooManyBonds | 29 |
| momentum | buyBond tooManyBonds | 0 |
| random | placeOrder insufficientShares | 6 |
| random | placeOrder twoSidedOrders | 36 |

</details>

### Iteration 7 — a cap above book (rules version 3): passes both criteria

Rule change (design §3.4.2): `v = max(floor, min(mark, max(markPrev, BVPS_prev), cap))`, with
`cap = ⌊BVPS_prev · (10 000 + maxMarkupBps) / 10 000⌋` and `markPrev` the mark of the last
valuation point more than `markWindowSeconds` (an hour) earlier. Above book, a holding therefore
counts at most at the lower of the mark and the mark an hour ago, and never more than
`maxMarkupBps` above book. (The runs below used a `markPrev` that also counted when its mark was
stale; since then it counts only if volume set both marks, see "Rule refinement" at the end of
this iteration.) Defaults: `maxMarkdownBps` 0 (iteration 6) and `maxMarkupBps` 1 000
(10 %). `maxMarkupBps` 0 is the book-value rule of iteration 5 and replaces `valuationCapAtBook`.
Iteration 6's default had no upper bound, so a colluding pair could pump a mark at about fee cost
and raise every holder's score by thousands of bps (design §3.12). The report now also counts the
day-end marks above the cap.

**Screening** (8 seeds, uniform and equilibrium mixes, 281 s on 6 threads), in the columns of
iteration 6's screening table:

| Run | U exploit / mean-rev / mm-like / buy-and-hold | E exploit | C2 min | C1 / C2 | mark − book | above book | above cap |
|---|---|---:|---:|---|---:|---:|---:|
| x = 0, no cap (iteration 6) | 10319 / 10352 / 10291 / 10209 | 10302 | +80.9 | fail¹ / pass | −245 bps | — | — |
| x = 0, cap 10 % (default) | 10317 / 10343 / 10294 / 10205 | 10302 | +80.9 | fail¹ / pass | −244 bps | 0.1 % | 0.0 % |

¹ As in iteration 6: without the field mixes, `mean-reversion` plays only in the uniform mix and
its own equilibrium mix and leads both. The full run decides criterion 1.

**Full run** (`agora simulate --threads 6`, 2 692 s on 6 threads): **passes both criteria**.

- **Criterion 1 holds.** `mean-reversion` has the highest mean in the uniform mix and every
  one-against-the-field mix, with `exploit-house` second, by 18.7–29.2 bps (24.4 in the uniform
  mix), under 25 bps in 7 of those 11 mixes. `exploit-house` leads 7 of the 9 equilibrium mixes.
  The equilibrium mixes give the same results as iteration 6 to the last digit.
- **Criterion 2 holds.** The best active strategy beats bonds-only by 122.4 bps [117.3, 127.7]
  in the uniform mix (iteration 6: 126.9) and by 80.6–147.6 bps in the equilibrium mixes.
- Marks at the day ends are 2.24 % below book on average, 0.9 % of them are above book, and
  fewer than 0.1 % above the cap. The noise traders lose about A$ 99 700 each and the market
  maker gains A$ 378 700, as in iteration 6.
- **What this does and does not show.** The cap costs the scripted strategies almost nothing,
  because they trade around book and their marks are rarely above it. So, like iteration 6, this
  run mostly re-confirms the book-value rule. It does not test the cap against pumping, because
  no scripted strategy pumps. The worked example "§3.12 a pump counts at most maxMarkupBps above
  book" in `AgoraTests/Economy.lean` shows the mechanism. A scripted pumping pair (two AGs of
  different owners trading the minimum volume up the band in a third AG they both hold) would
  measure what the cap leaves. It is open work for the next iteration.

**Rule refinement: the mark an hour ago counts only if volume set it.** The runs above took
`markPrev` from the mark history whether or not volume had set that mark. Since `markOf` keeps
the stored mark through hours with too little volume, a single pumped auction in a thin market
became the mark an hour ago an hour later and counted up to the cap. Now each history entry
records whether volume set its mark, and `markPrev` counts only if volume set both the current
mark and the mark of the last valuation point more than an hour earlier (whose windows do not
overlap); otherwise it is 0 and holdings count at most at book. A stale mark keeps the `markPrev`
of the last valuation point (design §3.4.2).

The full run was repeated with this rule (`agora simulate --threads 6`, 2 627 s on 6 threads):
**it passes both criteria**.

- **Criterion 2 holds:** the best active strategy beats bonds-only by 122.8 bps [117.3, 128.4] in
  the uniform mix (before the refinement: 122.4) and by 80.3–147.6 bps in the equilibrium mixes.
- **Criterion 1 holds:** `mean-reversion` leads the uniform mix and every one-against-the-field
  mix, `exploit-house` second, by 15.6–32.8 bps (23.2 in the uniform mix), under 25 bps in 5 of
  those 11 mixes; `exploit-house` leads 7 of the 9 equilibrium mixes. The equilibrium mixes other
  than `momentum` and `buy-and-hold` are unchanged to the last digit.
- Marks at the day ends are 2.25 % below book on average, 1.1 % of them above book, none above
  the cap. The house funds' results are as before.
- Where the refinement values a holding at book instead of above it, book values and NAVs
  change; the scripted strategies see them, and the seasons diverge from there. The differences
  are within the intervals of the strategies concerned and do not change the recommendation. Like
  the runs above, this does not test pumping: no scripted strategy pumps.

<details><summary>Full report of iteration 7 with the refined rule (the default)</summary>

Seasons: 1000 (50 seeds, 20 AGs, 56 days), 2625 s; 184287176 fills, 65766 rejected agent commands; 8061468 of 8063000 call rounds had executions.

Mean final score (bps) with 95 % bootstrap interval:

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10319.6 [10318.7, 10320.5] | 10207.2 [10206.0, 10208.4] | 10081.2 [10066.7, 10096.8] | 10342.8 [10337.4, 10348.3] | 10290.0 [10288.6, 10291.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.1 [10176.2, 10180.1] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10319.6 [10318.4, 10320.8] | 10204.0 [10201.4, 10206.6] | 10057.2 [10022.3, 10089.0] | 10352.3 [10343.5, 10360.8] | 10298.4 [10291.5, 10306.9] | 10180.0 [10180.0, 10180.0] | 10220.6 [10220.1, 10221.4] | 10160.0 [10160.0, 10160.0] | 10178.4 [10176.4, 10180.3] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10318.8 [10317.6, 10320.0] | 10200.8 [10198.2, 10203.6] | 10060.0 [10033.5, 10085.2] | 10345.9 [10338.4, 10356.2] | 10291.7 [10287.8, 10296.3] | 10180.0 [10180.0, 10180.0] | 10221.0 [10220.1, 10222.6] | 10160.0 [10160.0, 10160.0] | 10177.9 [10175.3, 10180.4] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10317.9 [10316.6, 10319.1] | 10206.6 [10203.6, 10209.6] | 10067.0 [10041.2, 10091.0] | 10350.5 [10343.9, 10357.2] | 10293.8 [10287.3, 10302.6] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.7 [10176.7, 10180.8] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10317.6 [10316.4, 10318.8] | 10208.5 [10205.9, 10211.3] | 10019.2 [9991.4, 10048.8] | 10336.6 [10330.0, 10343.2] | 10291.1 [10288.7, 10294.1] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.5 [10176.1, 10180.7] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10321.9 [10321.0, 10322.9] | 10204.1 [10202.2, 10206.1] | 10076.9 [10056.3, 10096.2] | 10342.6 [10336.8, 10349.2] | 10290.7 [10287.9, 10293.9] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.4] | 10160.0 [10160.0, 10160.0] | 10177.4 [10174.9, 10179.7] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10320.0 [10319.1, 10320.9] | 10206.3 [10203.9, 10208.7] | 10061.9 [10015.0, 10102.9] | 10348.1 [10339.2, 10358.1] | 10304.2 [10296.6, 10313.0] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.6] | 10160.0 [10160.0, 10160.0] | 10178.5 [10176.5, 10180.6] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10319.9 [10319.4, 10320.5] | 10208.7 [10205.9, 10211.3] | 10065.1 [10034.3, 10092.2] | 10345.3 [10337.2, 10354.1] | 10296.3 [10290.8, 10303.6] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.2] | 10160.0 [10160.0, 10160.0] | 10178.4 [10175.5, 10181.2] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10319.1 [10318.0, 10320.0] | 10206.5 [10203.7, 10209.6] | 10063.7 [10037.9, 10090.3] | 10345.6 [10338.3, 10353.7] | 10290.8 [10288.7, 10293.0] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10179.8 [10177.9, 10181.7] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10318.8 [10317.9, 10319.6] | 10207.8 [10205.2, 10210.2] | 10043.5 [10009.6, 10076.5] | 10338.8 [10331.8, 10346.1] | 10296.6 [10292.1, 10302.3] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10178.5 [10176.5, 10180.5] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10318.2 [10317.1, 10319.3] | 10208.9 [10206.3, 10211.3] | 10100.7 [10082.6, 10117.2] | 10333.8 [10328.9, 10338.8] | 10290.6 [10288.2, 10293.2] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10183.2 [10180.4, 10186.2] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10302.1 [10301.9, 10302.3] | | | | | | | | |
| equilibrium:buy-and-hold | | 10302.4 [10302.1, 10302.7] | 10250.0 [10250.0, 10250.0] | | | | | | | |
| equilibrium:momentum | | 10300.3 [10299.4, 10301.1] | | 10090.4 [10058.8, 10120.6] | | | | | | |
| equilibrium:mean-reversion | | 10302.2 [10301.8, 10302.6] | | | 10367.6 [10363.6, 10371.4] | | | | | |
| equilibrium:market-maker | | 10301.7 [10301.5, 10301.9] | | | | 10320.0 [10320.0, 10320.0] | | | | |
| equilibrium:dividend-harvest | | 10301.9 [10301.7, 10302.1] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10302.1 [10301.9, 10302.3] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10301.6 [10301.4, 10301.9] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10302.3 [10301.9, 10302.8] | | | | | | | | 10185.0 [10181.6, 10188.2] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | mean-reversion | exploit-house | 23.2 | 17.9 | no |
| one-against-field:bonds-only | mean-reversion | exploit-house | 32.8 | 26.1 | yes |
| one-against-field:exploit-house | mean-reversion | exploit-house | 27.1 | 19.3 | yes |
| one-against-field:buy-and-hold | mean-reversion | exploit-house | 32.6 | 26.3 | yes |
| one-against-field:momentum | mean-reversion | exploit-house | 19.0 | 12.8 | no |
| one-against-field:mean-reversion | mean-reversion | exploit-house | 20.7 | 14.8 | no |
| one-against-field:market-maker | mean-reversion | exploit-house | 28.1 | 18.9 | yes |
| one-against-field:dividend-harvest | mean-reversion | exploit-house | 25.5 | 18.3 | yes |
| one-against-field:issuer | mean-reversion | exploit-house | 26.5 | 19.4 | yes |
| one-against-field:dividend-payer | mean-reversion | exploit-house | 20.0 | 13.2 | no |
| one-against-field:random | mean-reversion | exploit-house | 15.6 | 11.2 | no |
| equilibrium:bonds-only | exploit-house | bonds-only | 82.1 | 81.9 | yes |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 52.4 | 52.1 | yes |
| equilibrium:momentum | exploit-house | momentum | 209.9 | 181.6 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 65.4 | 62.1 | yes |
| equilibrium:market-maker | market-maker | exploit-house | 18.3 | 18.1 | no |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 121.9 | 121.7 | yes |
| equilibrium:issuer | exploit-house | issuer | 82.1 | 81.9 | yes |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 141.6 | 141.4 | yes |
| equilibrium:random | exploit-house | random | 117.3 | 114.3 | yes |

**Criterion 2 (activity pays):** pass

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | mean-reversion | 122.8 | [117.3, 128.4] | yes |
| equilibrium:bonds-only | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:buy-and-hold | exploit-house | 82.4 | [82.1, 82.8] | yes |
| equilibrium:momentum | exploit-house | 80.3 | [79.4, 81.1] | yes |
| equilibrium:mean-reversion | mean-reversion | 147.6 | [143.8, 151.4] | yes |
| equilibrium:market-maker | market-maker | 100.0 | [100.0, 100.0] | yes |
| equilibrium:dividend-harvest | exploit-house | 81.9 | [81.7, 82.1] | yes |
| equilibrium:issuer | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:dividend-payer | exploit-house | 81.6 | [81.4, 81.9] | yes |
| equilibrium:random | exploit-house | 82.3 | [81.9, 82.8] | yes |

Marks at the world-day ends (1100000 samples): on average -225 bps from the previous book value; 1.1 % above book, 96.9 % below the markdown floor, 0.0 % above the markup cap.

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | 0.00 | 0.00 |
| mm | 4000000.00 | -378421.56 | 0.00 |
| noise-1 | 750000.00 | 99746.41 | 107989.40 |
| noise-2 | 746526.50 | 99676.38 | 111489.07 |
| noise-3 | 750000.00 | 99623.79 | 109126.70 |
| noise-4 | 743562.04 | 99584.99 | 108327.32 |
| noise-5 | 750000.00 | 99755.78 | 108087.84 |

Rejected agent commands per season, by strategy and reason:

| strategy | command and code | per season |
|---|---|---:|
| issuer | buyBond tooManyBonds | 22 |
| momentum | buyBond tooManyBonds | 0 |
| random | placeOrder insufficientShares | 6 |
| random | placeOrder twoSidedOrders | 36 |

</details>

<details><summary>Full report of iteration 7 before the refinement</summary>

Mean final score (bps) with 95 % bootstrap interval:

| mix | bonds-only | exploit-house | buy-and-hold | momentum | mean-reversion | market-maker | dividend-harvest | issuer | dividend-payer | random |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| uniform | 10220.0 [10220.0, 10220.0] | 10318.0 [10316.8, 10319.3] | 10205.6 [10204.0, 10207.2] | 10060.7 [10038.3, 10082.3] | 10342.4 [10337.2, 10347.5] | 10290.1 [10287.9, 10292.9] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.8 [10176.6, 10181.0] |
| one-against-field:bonds-only | 10220.0 [10220.0, 10220.0] | 10319.1 [10317.6, 10320.7] | 10204.8 [10202.0, 10207.4] | 10057.1 [10026.8, 10086.2] | 10346.8 [10339.3, 10354.6] | 10295.4 [10289.4, 10302.8] | 10180.0 [10180.0, 10180.0] | 10220.5 [10220.1, 10221.1] | 10160.0 [10160.0, 10160.0] | 10179.9 [10177.9, 10182.0] |
| one-against-field:exploit-house | 10220.0 [10220.0, 10220.0] | 10319.8 [10318.8, 10320.8] | 10202.4 [10200.4, 10204.6] | 10074.2 [10046.7, 10100.8] | 10348.2 [10340.6, 10356.1] | 10292.7 [10288.1, 10298.6] | 10180.0 [10180.0, 10180.0] | 10221.0 [10220.1, 10222.6] | 10160.0 [10160.0, 10160.0] | 10177.4 [10174.9, 10179.8] |
| one-against-field:buy-and-hold | 10220.0 [10220.0, 10220.0] | 10318.2 [10316.7, 10319.6] | 10207.8 [10205.0, 10210.6] | 10074.9 [10052.0, 10095.9] | 10347.4 [10339.9, 10355.7] | 10296.9 [10291.0, 10304.0] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.7] | 10160.0 [10160.0, 10160.0] | 10178.9 [10176.6, 10181.0] |
| one-against-field:momentum | 10220.0 [10220.0, 10220.0] | 10318.2 [10316.8, 10319.5] | 10208.3 [10205.9, 10210.9] | 10003.6 [9975.2, 10033.0] | 10338.6 [10330.2, 10347.7] | 10292.5 [10288.0, 10298.5] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10178.1 [10175.8, 10180.2] |
| one-against-field:mean-reversion | 10220.0 [10220.0, 10220.0] | 10322.1 [10321.1, 10323.2] | 10205.7 [10203.5, 10208.0] | 10080.3 [10058.0, 10101.4] | 10344.0 [10337.2, 10351.4] | 10294.5 [10288.7, 10303.8] | 10180.0 [10180.0, 10180.0] | 10220.3 [10220.0, 10220.6] | 10160.0 [10160.0, 10160.0] | 10177.1 [10174.7, 10179.4] |
| one-against-field:market-maker | 10220.0 [10220.0, 10220.0] | 10320.0 [10318.8, 10321.1] | 10206.1 [10203.7, 10208.7] | 10074.2 [10039.1, 10103.3] | 10345.2 [10338.2, 10352.6] | 10295.4 [10290.4, 10301.0] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.3] | 10160.0 [10160.0, 10160.0] | 10176.9 [10174.7, 10179.2] |
| one-against-field:dividend-harvest | 10220.0 [10220.0, 10220.0] | 10319.2 [10318.3, 10320.1] | 10208.5 [10205.4, 10211.5] | 10060.7 [10028.7, 10089.4] | 10346.4 [10336.8, 10360.4] | 10301.0 [10291.0, 10318.1] | 10180.0 [10180.0, 10180.0] | 10220.1 [10220.0, 10220.2] | 10160.0 [10160.0, 10160.0] | 10179.8 [10177.0, 10182.5] |
| one-against-field:issuer | 10220.0 [10220.0, 10220.0] | 10319.3 [10317.9, 10320.6] | 10207.2 [10204.6, 10210.0] | 10068.2 [10044.4, 10089.6] | 10338.0 [10331.7, 10343.9] | 10295.0 [10291.2, 10299.4] | 10180.0 [10180.0, 10180.0] | 10220.0 [10220.0, 10220.0] | 10160.0 [10160.0, 10160.0] | 10179.1 [10177.1, 10180.9] |
| one-against-field:dividend-payer | 10220.0 [10220.0, 10220.0] | 10319.7 [10318.7, 10320.7] | 10209.1 [10206.5, 10211.7] | 10062.2 [10034.8, 10088.3] | 10341.3 [10333.5, 10349.6] | 10293.0 [10290.1, 10296.5] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10179.1 [10176.6, 10181.6] |
| one-against-field:random | 10220.0 [10220.0, 10220.0] | 10318.8 [10317.8, 10319.7] | 10209.8 [10207.0, 10212.8] | 10095.6 [10067.8, 10123.0] | 10340.2 [10333.4, 10347.0] | 10292.3 [10289.4, 10295.8] | 10180.0 [10180.0, 10180.0] | 10220.2 [10220.0, 10220.5] | 10160.0 [10160.0, 10160.0] | 10180.4 [10177.0, 10184.0] |
| equilibrium:bonds-only | 10220.0 [10220.0, 10220.0] | 10302.1 [10301.9, 10302.3] | | | | | | | | |
| equilibrium:buy-and-hold | | 10302.5 [10302.2, 10302.8] | 10250.0 [10250.0, 10250.0] | | | | | | | |
| equilibrium:momentum | | 10300.6 [10299.9, 10301.3] | | 10093.0 [10063.6, 10120.8] | | | | | | |
| equilibrium:mean-reversion | | 10302.2 [10301.8, 10302.6] | | | 10367.6 [10363.6, 10371.4] | | | | | |
| equilibrium:market-maker | | 10301.7 [10301.5, 10301.9] | | | | 10320.0 [10320.0, 10320.0] | | | | |
| equilibrium:dividend-harvest | | 10301.9 [10301.7, 10302.1] | | | | | 10180.0 [10180.0, 10180.0] | | | |
| equilibrium:issuer | | 10302.1 [10301.9, 10302.3] | | | | | | 10220.0 [10220.0, 10220.0] | | |
| equilibrium:dividend-payer | | 10301.6 [10301.4, 10301.9] | | | | | | | 10160.0 [10160.0, 10160.0] | |
| equilibrium:random | | 10302.3 [10301.9, 10302.8] | | | | | | | | 10185.0 [10181.6, 10188.2] |

**Criterion 1 (no dominant strategy):** pass

| mix | leader | next | lead (bps) | 95 % lower bound | leads by ≥ 25 bps |
|---|---|---|---:|---:|---|
| uniform | mean-reversion | exploit-house | 24.4 | 19.5 | no |
| one-against-field:bonds-only | mean-reversion | exploit-house | 27.7 | 19.6 | yes |
| one-against-field:exploit-house | mean-reversion | exploit-house | 28.4 | 21.4 | yes |
| one-against-field:buy-and-hold | mean-reversion | exploit-house | 29.2 | 22.3 | yes |
| one-against-field:momentum | mean-reversion | exploit-house | 20.5 | 12.2 | no |
| one-against-field:mean-reversion | mean-reversion | exploit-house | 21.9 | 15.3 | no |
| one-against-field:market-maker | mean-reversion | exploit-house | 25.2 | 18.9 | yes |
| one-against-field:dividend-harvest | mean-reversion | exploit-house | 27.2 | 18.1 | yes |
| one-against-field:issuer | mean-reversion | exploit-house | 18.7 | 13.1 | no |
| one-against-field:dividend-payer | mean-reversion | exploit-house | 21.6 | 14.7 | no |
| one-against-field:random | mean-reversion | exploit-house | 21.3 | 15.2 | no |
| equilibrium:bonds-only | exploit-house | bonds-only | 82.1 | 81.9 | yes |
| equilibrium:buy-and-hold | exploit-house | buy-and-hold | 52.5 | 52.2 | yes |
| equilibrium:momentum | exploit-house | momentum | 207.6 | 180.4 | yes |
| equilibrium:mean-reversion | mean-reversion | exploit-house | 65.4 | 62.1 | yes |
| equilibrium:market-maker | market-maker | exploit-house | 18.3 | 18.1 | no |
| equilibrium:dividend-harvest | exploit-house | dividend-harvest | 121.9 | 121.7 | yes |
| equilibrium:issuer | exploit-house | issuer | 82.1 | 81.9 | yes |
| equilibrium:dividend-payer | exploit-house | dividend-payer | 141.6 | 141.4 | yes |
| equilibrium:random | exploit-house | random | 117.3 | 114.3 | yes |

**Criterion 2 (activity pays):** pass

| mix | best active | over bonds-only (bps) | 95 % interval | ≥ 50 bps, interval > 0 |
|---|---|---:|---|---|
| uniform | mean-reversion | 122.4 | [117.3, 127.7] | yes |
| equilibrium:bonds-only | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:buy-and-hold | exploit-house | 82.5 | [82.2, 82.8] | yes |
| equilibrium:momentum | exploit-house | 80.6 | [79.9, 81.3] | yes |
| equilibrium:mean-reversion | mean-reversion | 147.6 | [143.8, 151.4] | yes |
| equilibrium:market-maker | market-maker | 100.0 | [100.0, 100.0] | yes |
| equilibrium:dividend-harvest | exploit-house | 81.9 | [81.7, 82.1] | yes |
| equilibrium:issuer | exploit-house | 82.1 | [81.9, 82.3] | yes |
| equilibrium:dividend-payer | exploit-house | 81.6 | [81.4, 81.9] | yes |
| equilibrium:random | exploit-house | 82.3 | [81.9, 82.8] | yes |

Marks at the world-day ends (1100000 samples): on average -224 bps from the previous book value; 0.9 % above book, 97.0 % below the markdown floor, 0.0 % above the markup cap.

House funds over all seasons (loss = budget − final NAV):

| house fund | budget (A$) | mean loss (A$) | largest loss (A$) |
|---|---:|---:|---:|
| fundamental | 500000.00 | 0.00 | 0.00 |
| mm | 4000000.00 | -378668.33 | 0.00 |
| noise-1 | 733602.31 | 99763.56 | 107989.40 |
| noise-2 | 744936.30 | 99659.02 | 109350.98 |
| noise-3 | 750000.00 | 99628.14 | 109498.73 |
| noise-4 | 735542.67 | 99580.24 | 107284.88 |
| noise-5 | 738216.74 | 99748.97 | 108087.84 |

Rejected agent commands per season, by strategy and reason:

| strategy | command and code | per season |
|---|---|---:|
| issuer | buyBond tooManyBonds | 24 |
| momentum | buyBond tooManyBonds | 1 |
| random | placeOrder insufficientShares | 6 |
| random | placeOrder twoSidedOrders | 36 |

</details>

### Iteration 8 — the cross-holding limit (rules version 4): passes both criteria

Rule change (design §3.4.2, §3.9 rule 2a): all AGs other than `Y` together may hold at most
`maxCrossHoldingBps` (default 5 000) of `Y`'s issued shares, open buy orders counted, so that
circular cross-holdings cannot raise book values without bound. The simulated strategies buy at
most the lower of their stake room and the room left under the limit.

**Full run** (`agora simulate --threads 6`, 3 212 s on 6 threads): **passes both criteria**, with
the results of iteration 7 to within a few tenths of a bp. The limit binds rarely: in the smoke run
only `random` changed (−2.5 bps in two mixes). Criterion 2: uniform +122.6 bps
([117.3, 128.4]), the equilibrium mixes +80.9 to +147.6 bps; criterion 1: `mean-reversion` leads
the uniform mix by 23.2 bps over `exploit-house`. Day-end marks: on average −225 bps from book,
1.0 % above book, 0.0 % above the markup cap. Rejected agent commands are those of iteration 7.

## 5. The chosen defaults

From iterations 3 to 8, in design §3.4.2, §3.13 and §5.8 and in `WorldConfig` (Lean and OpenAPI):

| Field | Before | Now | Why |
|---|---|---|---|
| `rules.maxMarkdownBps` (new) | — (`min(mark, BVPS)`) | 0: holdings at the mark, never below book (iteration 6) | stale and self-depressed marks made every holding lose against bonds; with the current house pricing every floor below book fails criterion 2, because the house market trades about 2 % below book |
| `rules.maxMarkupBps` (new) | — (capped at book) | 1 000: above book at most the mark an hour ago, which counts only if volume set it and the current mark, and at most 10 % above book (iteration 7; 0 is the book-value rule of iteration 5) | the market's judgement of an AG counts in the score, while a colluding pair's pump adds at most 250 bps to a holder at the stake limit |
| `rules.maxCrossHoldingBps` (new) | — (stake limit only) | 5 000: other AGs together hold at most half of an AG (iteration 8) | with the markup cap, a ring of AGs holding each other could raise book values at every valuation point (design §3.12); the limit keeps one valuation point's factor at most 0.61 |
| `house.noiseTraders.ordersPerDay` | 48 | 864 (6 per trader and call round) | enough flow to make harvesting pay and every round trade, also without players |
| `house.noiseTraders.topUpCapBps` (new) | — | 20 000: daily top-ups up to twice the base budget a season | a house-only world keeps its noise flow for a whole season |
| noise traders' sides and limits (§5.8.3) | side uniform | sell with the share of NAV in shares; sells below the founding fund's offer; no draw against an own open order | cash cycles instead of draining into the founding fund; no self-trades |
| `house.noiseTraders.priceRangeBps` (new) | ±200 | ±1 000 | the harvest per noise sell grows with the range |
| `house.noiseTraders.cashCentsPerCompany` (new) | — | 1 000 000 per trader and AG | the subsidy scales with the number of AGs |
| noise orders' time in force | `day` | `ioc` | unfilled day orders blocked the per-symbol order limit |
| bond rates (§3.7) | 2 / 3 / 4 bps a day | unchanged | bonds-only stays the hurdle at 10 220 |
| fees (§3.8) | 10 / 100 / 0 / 50 bps, no order fee | unchanged | see §6 |
| market maker (§5.8.1) | spread 400, 200 shares, 5 %, 2 % | spread 1 200, ask below the founding fund's offer; rest unchanged | at 400 its bid outbid every player once it no longer sat at its inventory limit (iteration 4) |
| fundamental trader (§5.8.4) | A$ 500 000, 15 % | unchanged | |

**Limits of the result.** The simulation is call mode only, with scripted strategies; LLM agents
will find other strategies. The sensitivity run shows how much criterion 1 depends on how much cash
a strategy puts into harvesting: at a 30 % reserve `exploit-house` leads all but one mix by more
than 25 bps. In the 8-week seasons with players, 99.98 % of the call rounds had an execution, and
a world with only house agents and 10 idle AGs trades in every round of a 30-day season (the test
of §11). The noise traders lose about A$ 100 000 each per season in a world of 20 AGs, about
A$ 500 000 together (A$ 25 000, i.e. 250 bps of the starting capital, per AG), of which the market maker takes back
about A$ 380 000. The budget scales with the number of AGs through `cashCentsPerCompany`, and the
top-ups are capped at twice the base budget.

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
