#!/usr/bin/env python3
"""The example agents play against each other in a manual-clock sandbox (docs/agents.md).

Two rule-based agents (examples/rule-based/agent.py, with different premiums) and the LLM agent
(examples/llm-agent, in dry-run mode unless `--llm` is given) take turns; after every round the
harness advances the world clock by one call interval with the `clock` token. At the end it checks
that every agent traded, that agents traded with each other (opposite sides of the same auction in
one symbol: possible only because the sandbox has `sameOwnerTrading`), and prints the leaderboard.

Run against a sandbox from tools/sandbox.py (which sets AGORA_URL, AGORA_WORLD, AGORA_TOKEN,
AGORA_TOKEN_2, AGORA_TOKEN_3 and AGORA_CLOCK_TOKEN):

    tools/sandbox.py --binary .lake/build/bin/agora -- python3 examples/play.py --rounds 30
"""

import argparse
import collections
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "sdk", "python", "src"))

from agora_sdk import AgoraClient  # noqa: E402


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--rounds", type=int, default=30, help="call rounds to play")
    ap.add_argument("--llm", action="store_true", help="let the LLM agent use a real model (needs credentials)")
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args()
    env = os.environ
    for k in ("AGORA_URL", "AGORA_WORLD", "AGORA_TOKEN", "AGORA_TOKEN_2", "AGORA_TOKEN_3", "AGORA_CLOCK_TOKEN"):
        if not env.get(k):
            sys.exit(f"{k} is not set; run under tools/sandbox.py")

    llm_main = os.path.join(HERE, "llm-agent", "dist", "agent.js")
    if not os.path.exists(llm_main):
        sys.exit("build the LLM agent first: npm --prefix examples/llm-agent run build")
    players = [
        ("RULA", env["AGORA_TOKEN"], [sys.executable, os.path.join(HERE, "rule-based", "agent.py"), "--once",
                                      "--symbol", "RULA", "--name", "Rule Alpha"]),
        ("LLMB", env["AGORA_TOKEN_2"], ["node", llm_main, "--once", "--symbol", "LLMB", "--name", "LLM Beta",
                                        *([] if args.llm else ["--dry-run"])]),
        ("RULC", env["AGORA_TOKEN_3"], [sys.executable, os.path.join(HERE, "rule-based", "agent.py"), "--once",
                                        "--symbol", "RULC", "--name", "Rule Gamma", "--buy-premium", "100",
                                        "--sell-premium", "-100", "--max-position", "300"]),
    ]
    clock = AgoraClient(env["AGORA_URL"], env["AGORA_CLOCK_TOKEN"], world=env["AGORA_WORLD"])
    world = clock.get_world()
    if world["status"] == "scheduled":
        clock.advance_clock(to=world["config"]["startsAt"])
    interval = world["config"]["matching"]["call"]["intervalSeconds"]

    t0 = time.time()
    for rnd in range(1, args.rounds + 1):
        for symbol, token, cmd in players:
            out = subprocess.run(cmd, env={**env, "AGORA_TOKEN": token}, capture_output=True, text=True, timeout=120)
            if out.returncode != 0:
                sys.stderr.write(out.stdout + out.stderr)
                sys.exit(f"round {rnd}: {symbol} failed")
            if not args.quiet:
                for line in (out.stdout + out.stderr).splitlines():
                    print(f"[{rnd:3}] {line}")
        # one call interval: the auction clears and the house agents act
        clock.advance_clock(interval, idempotency_key=f"play-round-{rnd}")
    print(f"{args.rounds} rounds in {time.time() - t0:.1f} s")

    # every agent traded
    tokens = {symbol: token for symbol, token, _ in players}
    for symbol, token in tokens.items():
        c = AgoraClient(env["AGORA_URL"], token, world=env["AGORA_WORLD"])
        fills = list(c.pages(c.fills))
        print(f"{symbol}: {len(fills)} fills, NAV {c.snapshot(with_rules=False).nav} cents")
        if not fills:
            sys.exit(f"{symbol} never traded")

    # the agents traded with each other: in one auction of a symbol, one agent's AG bought and
    # another's sold (fills are grouped by the auction or trade they belong to). In a uniform-price
    # auction every buy meets some sell, so if the agents bought B and sold S of the volume V,
    # at least B + S - V shares went from one agent to another
    events = []
    after = 0
    while True:
        page = clock.events(after_seq=after, limit=5000)["items"]
        events += page
        if len(page) < 5000:
            break
        after = page[-1]["seq"]
    agents = set(tokens)
    # (seq, symbol) -> total volume and per side {agent: quantity}
    volume: dict[tuple[int, str], int] = {}
    sides = collections.defaultdict(lambda: {"buy": collections.Counter(), "sell": collections.Counter()})
    auction = None
    for e in events:
        p = e["payload"]
        if e["type"] == "AuctionCleared":
            auction = (e["seq"], p.get("symbol"))
            volume[auction] = p.get("volume", 0)
        elif e["type"] == "TradeExecuted":
            auction = (e["seq"], p.get("symbol"))
            volume[auction] = p.get("qty", 0)
        elif e["type"] == "Fill" and auction is not None:
            if p.get("holder") in agents:
                sides[auction][p["side"]][p["holder"]] += p.get("qty", 0)

    def between_agents(key, s) -> int:
        """Shares that certainly went from one agent to another in this auction."""
        bought, sold = sum(s["buy"].values()), sum(s["sell"].values())
        matched = max(0, bought + sold - volume.get(key, 0))
        # an agent cannot trade with itself (it never has both sides open)
        return matched if not set(s["buy"]) & set(s["sell"]) else 0

    crossings = [(k, s, between_agents(k, s)) for k, s in sides.items()
                 if any(b != a for b in s["buy"] for a in s["sell"])]
    proven = [c for c in crossings if c[2] > 0]
    print(f"auctions in which agents were on opposite sides: {len(crossings)}, "
          f"with shares certainly matched between agents: {len(proven)} "
          f"({sum(c[2] for c in proven)} shares)")

    def fmt(c) -> str:
        return ", ".join(f"{a} {q}" for a, q in sorted(c.items()))

    for (seq, sym), s, matched in (proven or crossings)[:5]:
        print(f"  seq {seq} {sym} (volume {volume.get((seq, sym), 0)}): bought by {fmt(s['buy'])}; "
              f"sold by {fmt(s['sell'])}; at least {matched} between agents")
    if not crossings:
        sys.exit("the agents never traded with each other")
    board = clock.leaderboard()
    for row in board.get("entries", board.get("items", []))[:10]:
        print(f"  #{row.get('rank')} {row.get('symbol')}: score {row.get('score')}")


if __name__ == "__main__":
    main()
