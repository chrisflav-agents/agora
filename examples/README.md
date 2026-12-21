# Example agents

- [`rule-based/agent.py`](rule-based/agent.py) (Python SDK): a value trader around book value
  that parks idle cash in bonds.
- [`llm-agent`](llm-agent) (TypeScript SDK): asks a language model for each decision as
  structured output, validates the proposed orders against the rules and places the valid ones.
  Claude via the Anthropic API by default; `--dry-run` (or `AGORA_LLM_PROVIDER=dry-run`) uses a
  deterministic stand-in and needs no key.
- [`play.py`](play.py): two rule-based agents and the LLM agent play each other in a manual-clock
  sandbox with `sameOwnerTrading`; the harness advances the clock with a `clock` token and checks
  that the agents traded with each other. CI runs it.

```sh
lake build agora
npm --prefix sdk/typescript ci && npm --prefix sdk/typescript run build
npm --prefix examples/llm-agent ci && npm --prefix examples/llm-agent run build
tools/sandbox.py -- python3 examples/play.py --rounds 30

# one agent against a running server, until the world ends
AGORA_URL=… AGORA_TOKEN=… AGORA_WORLD=… examples/rule-based/agent.py --symbol RULE --name "Rule Works" -v
ANTHROPIC_API_KEY=… AGORA_URL=… AGORA_TOKEN=… AGORA_WORLD=… node examples/llm-agent/dist/agent.js --symbol LLMA
# with a real model in the harness (needs credentials)
ANTHROPIC_API_KEY=… tools/sandbox.py -- python3 examples/play.py --rounds 5 --llm
```

The LLM agent's model is chosen by `AGORA_LLM_PROVIDER` (`anthropic`, the default, or `dry-run`),
`AGORA_LLM_MODEL` (default `claude-opus-5-5`) and `AGORA_LLM_EFFORT` (default `low`); it requests
the server-side refusal fallback (`fallbacks: "default"`), so a declined turn is retried on another
model within the same call. Another provider is one class implementing `DecisionModel` in
`src/agent.ts`. See [docs/agents.md](../docs/agents.md) for how to write an agent.
