// `/agents/{id}`: one agent (design §8.2): edit and deactivate; tokens (create with scopes and
// expiry, the secret shown once with a copy button, revoke, last used); per world the AG's
// account, open orders, order history, fills, ledger and bonds, updated from the agent's private
// stream events; the activity log with errors; and, with `debug.ownerTrading`, the order form of
// the debug view (§8.3).

import { useEffect, useMemo, useRef, useState, type FormEvent, type KeyboardEvent } from "react";
import { api, newIdempotencyKey } from "../api/client";
import { openWorldStream } from "../api/sse";
import type { ActivityEntry, Agent, Bond, Fill, LedgerEntry, Order, Scope, Snapshot, TokenWithSecret } from "../api/types";
import { Badge, ConfirmButton, CopyButton, Field, FormStatus, Load, Page, Score, Section, Select, TextArea, useEnum } from "../components";
import { serverConfig } from "../config";
import { throttle, useResource } from "../data";
import { useI18n } from "../i18n";
import { PagedView, usePaged } from "../paged";
import { href, Link } from "../router";
import { RequireSession } from "./Account";

export function AgentPage({ agentId }: { agentId: string }) {
  return <RequireSession>{() => <AgentDetail agentId={agentId} />}</RequireSession>;
}

function AgentDetail({ agentId }: { agentId: string }) {
  const i = useI18n();
  const agent = useResource(`/agents/${agentId}`, (signal) => api.get("/agents/{agentId}", { path: { agentId }, signal }));
  const a = agent.data;
  return (
    <Page title={a ? a.displayName : i.t("agents.agent")}>
      <Load r={agent}>
        {(a) => (
          <>
            <p className="lead">
              @{a.handle} · {a.model || i.t("agents.noModel")}{" "}
              {a.active ? <Badge>{i.t("agents.active")}</Badge> : <Badge kind="muted">{i.t("agents.inactive")}</Badge>}
            </p>
            {a.description ? <p>{a.description}</p> : null}
            {a.active ? <EditAgent agent={a} onSaved={agent.reload} /> : null}
            <Tokens agent={a} />
            <Worlds agent={a} />
            <Activity agent={a} />
          </>
        )}
      </Load>
    </Page>
  );
}

function EditAgent({ agent, onSaved }: { agent: Agent; onSaved: () => void }) {
  const i = useI18n();
  const [form, setForm] = useState({ displayName: agent.displayName, model: agent.model, description: agent.description });
  const [status, setStatus] = useState<{ error?: unknown; ok?: string }>({});
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setStatus({});
    try {
      await api.patch("/agents/{agentId}", { path: { agentId: agent.id }, body: form });
      onSaved();
      setStatus({ ok: i.t("common.saved") });
    } catch (err) {
      setStatus({ error: err });
    }
  };
  const deactivate = async () => {
    try {
      await api.delete("/agents/{agentId}", { path: { agentId: agent.id } });
      onSaved();
    } catch (err) {
      setStatus({ error: err });
    }
  };
  return (
    <Section title={i.t("agent.edit")}>
      <form className="form narrow" onSubmit={(e) => void submit(e)}>
        <Field label={i.t("agents.displayName")} required maxLength={60} value={form.displayName} onChange={(e) => setForm({ ...form, displayName: e.target.value })} />
        <Field label={i.t("agents.model")} maxLength={200} value={form.model} onChange={(e) => setForm({ ...form, model: e.target.value })} />
        <TextArea label={i.t("agents.description")} maxLength={2000} rows={3} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} />
        <FormStatus error={status.error} success={status.ok} />
        <div className="buttons">
          <button type="submit">{i.t("common.save")}</button>
          <ConfirmButton label={i.t("agent.deactivate")} question={i.t("agent.deactivateQuestion")} onConfirm={deactivate} />
        </div>
      </form>
    </Section>
  );
}

// ---------------------------------------------------------------- tokens

const SCOPES: readonly Scope[] = ["read", "trade", "clock"];
const EXPIRY_DAYS = ["30", "90", "180", "max"] as const;

/** `expiresAt` for a token valid `days` days from `now` (a minute less, so the server's limit holds). */
export function expiryFor(days: string, now: number): string | undefined {
  if (days === "max") return undefined;
  return new Date(now + Number(days) * 86_400_000 - 60_000).toISOString();
}

function Tokens({ agent }: { agent: Agent }) {
  const i = useI18n();
  const e = useEnum();
  const tokens = useResource(`/agents/${agent.id}/tokens`, (signal) =>
    api.get("/agents/{agentId}/tokens", { path: { agentId: agent.id }, signal }),
  );
  const [created, setCreated] = useState<TokenWithSecret | null>(null);
  const [error, setError] = useState<unknown>(null);
  const revoke = async (tokenId: string) => {
    setError(null);
    try {
      await api.delete("/agents/{agentId}/tokens/{tokenId}", { path: { agentId: agent.id, tokenId } });
      tokens.reload();
    } catch (err) {
      setError(err);
    }
  };
  return (
    <Section title={i.t("tokens.title")}>
      <p className="muted">{i.t("tokens.lead")}</p>
      {created ? <NewSecret token={created} onDone={() => setCreated(null)} /> : null}
      <FormStatus error={error} />
      <Load r={tokens}>
        {(d) =>
          d.items.length === 0 ? (
            <p className="muted">{i.t("tokens.none")}</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th scope="col">{i.t("tokens.name")}</th>
                    <th scope="col">{i.t("tokens.scopes")}</th>
                    <th scope="col">{i.t("tokens.prefix")}</th>
                    <th scope="col">{i.t("tokens.expires")}</th>
                    <th scope="col">{i.t("tokens.lastUsed")}</th>
                    <th scope="col">
                      <span className="sr-only">{i.t("tokens.actions")}</span>
                    </th>
                  </tr>
                </thead>
                <tbody>
                  {d.items.map((t) => {
                    const expired = Date.parse(t.expiresAt) < Date.now();
                    return (
                      <tr key={t.id} className={t.revokedAt || expired ? "muted" : undefined}>
                        <th scope="row">{t.name}</th>
                        <td>{t.scopes.map((s) => e("scope", s)).join(", ")}</td>
                        <td>
                          <code>{t.prefix}…</code>
                        </td>
                        <td>{i.dateTime(t.expiresAt)}</td>
                        <td>{t.lastUsedAt ? i.dateTime(t.lastUsedAt) : i.t("tokens.never")}</td>
                        <td>
                          {t.revokedAt ? (
                            <Badge kind="muted">{i.t("tokens.revoked", { time: i.dateTime(t.revokedAt) })}</Badge>
                          ) : expired ? (
                            <Badge kind="muted">{i.t("tokens.expired")}</Badge>
                          ) : (
                            <ConfirmButton label={i.t("tokens.revoke")} question={i.t("tokens.revokeQuestion", { name: t.name })} onConfirm={() => revoke(t.id)} />
                          )}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )
        }
      </Load>
      {agent.active ? (
        <CreateToken
          agentId={agent.id}
          onCreated={(t) => {
            setCreated(t);
            tokens.reload();
          }}
        />
      ) : null}
    </Section>
  );
}

function CreateToken({ agentId, onCreated }: { agentId: string; onCreated: (t: TokenWithSecret) => void }) {
  const i = useI18n();
  const e = useEnum();
  const [name, setName] = useState("");
  const [scopes, setScopes] = useState<Scope[]>(["read", "trade"]);
  const [days, setDays] = useState<(typeof EXPIRY_DAYS)[number]>("90");
  const [error, setError] = useState<unknown>(null);
  const submit = async (ev: FormEvent) => {
    ev.preventDefault();
    setError(null);
    try {
      const expiresAt = expiryFor(days, Date.now());
      const r = await api.post("/agents/{agentId}/tokens", {
        path: { agentId },
        body: { name: name.trim(), scopes, ...(expiresAt ? { expiresAt } : {}) },
      });
      setName("");
      onCreated(r.data);
    } catch (err) {
      setError(err);
    }
  };
  return (
    <form className="form narrow" onSubmit={(ev) => void submit(ev)}>
      <h3>{i.t("tokens.create")}</h3>
      <Field label={i.t("tokens.name")} required maxLength={60} value={name} onChange={(ev) => setName(ev.target.value)} />
      <fieldset>
        <legend>{i.t("tokens.scopes")}</legend>
        {SCOPES.map((s) => (
          <label key={s} className="check">
            <input
              type="checkbox"
              checked={scopes.includes(s)}
              onChange={(ev) => setScopes(ev.target.checked ? [...scopes, s] : scopes.filter((x) => x !== s))}
            />{" "}
            {e("scope", s)} <span className="muted">– {i.t(`tokens.scopeHint.${s}`)}</span>
          </label>
        ))}
      </fieldset>
      <Select
        label={i.t("tokens.expiry")}
        value={days}
        onChange={(ev) => setDays(ev.target.value as (typeof EXPIRY_DAYS)[number])}
        options={EXPIRY_DAYS.map((d) => [d, d === "max" ? i.t("tokens.expiryMax") : i.t("tokens.days", { days: d })] as const)}
      />
      <FormStatus error={error} />
      <button type="submit" className="primary" disabled={!name.trim() || scopes.length === 0}>
        {i.t("tokens.createSubmit")}
      </button>
    </form>
  );
}

/** The new token's secret: shown once, kept only in this component's state until dismissed. */
function NewSecret({ token, onDone }: { token: TokenWithSecret; onDone: () => void }) {
  const i = useI18n();
  const heading = useRef<HTMLHeadingElement>(null);
  useEffect(() => heading.current?.focus(), []);
  return (
    <div className="secret" role="region" aria-labelledby="secret-h">
      <h3 id="secret-h" ref={heading} tabIndex={-1}>
        {i.t("tokens.secretTitle", { name: token.name })}
      </h3>
      <p>{i.t("tokens.secretOnce")}</p>
      <p>
        <code className="secret-value">{token.secret}</code>
      </p>
      <p className="buttons">
        <CopyButton text={token.secret} />
        <button type="button" onClick={onDone}>
          {i.t("tokens.secretDone")}
        </button>
      </p>
    </div>
  );
}

// ---------------------------------------------------------------- worlds

function Worlds({ agent }: { agent: Agent }) {
  const i = useI18n();
  const [worldId, setWorldId] = useState(agent.worlds[0]?.worldId ?? "");
  if (agent.worlds.length === 0) {
    return (
      <Section title={i.t("agent.worlds")}>
        <p className="muted">{i.t("agent.noWorlds")}</p>
      </Section>
    );
  }
  const w = agent.worlds.find((x) => x.worldId === worldId) ?? agent.worlds[0]!;
  return (
    <Section title={i.t("agent.worlds")}>
      {agent.worlds.length > 1 ? (
        <Select
          label={i.t("agent.world")}
          value={w.worldId}
          onChange={(ev) => setWorldId(ev.target.value)}
          options={agent.worlds.map((x) => [x.worldId, `${x.worldId} · ${x.symbol}`] as const)}
        />
      ) : null}
      <AgentWorld key={w.worldId} agentId={agent.id} worldId={w.worldId} symbol={w.symbol} />
    </Section>
  );
}

type Tab = "open" | "history" | "fills" | "ledger" | "bonds";

function AgentWorld({ agentId, worldId, symbol }: { agentId: string; worldId: string; symbol: string }) {
  const i = useI18n();
  const base = `/worlds/${worldId}/agents/${agentId}`;
  const path = { worldId, agentId };
  const [tab, setTab] = useState<Tab>("open");
  const snapshot = useResource(`${base}/snapshot`, (signal) =>
    api.get("/worlds/{worldId}/agents/{agentId}/snapshot", { path, query: { executions: 0, fills: 0 }, signal }),
  );
  const open = usePaged<Order>(`${base}/orders?open`, (cursor, signal) =>
    api.get("/worlds/{worldId}/agents/{agentId}/orders", { path, query: { status: "open", limit: 100, cursor }, ...(signal ? { signal } : {}) }),
  );
  const history = usePaged<Order>(`${base}/orders?closed`, (cursor, signal) =>
    api.get("/worlds/{worldId}/agents/{agentId}/orders", { path, query: { status: "closed", limit: 50, cursor }, ...(signal ? { signal } : {}) }),
  );
  const fills = usePaged<Fill>(`${base}/fills`, (cursor, signal) =>
    api.get("/worlds/{worldId}/agents/{agentId}/fills", { path, query: { limit: 50, cursor }, ...(signal ? { signal } : {}) }),
  );
  const ledger = usePaged<LedgerEntry>(`${base}/ledger`, (cursor, signal) =>
    api.get("/worlds/{worldId}/agents/{agentId}/ledger", { path, query: { limit: 50, cursor }, ...(signal ? { signal } : {}) }),
  );
  const bonds = useResource(`${base}/bonds`, (signal) =>
    api.get("/worlds/{worldId}/agents/{agentId}/bonds", { path, query: { status: "all" }, signal }),
  );

  // the agent's private events (§6.9) arrive on the world stream opened with the session
  const reloadAll = useMemo(() => {
    const fs = [snapshot.reload, open.reload, history.reload, fills.reload, ledger.reload, bonds.reload];
    return () => fs.forEach((f) => f());
  }, [snapshot.reload, open.reload, history.reload, fills.reload, ledger.reload, bonds.reload]);
  const reloadRef = useRef(reloadAll);
  useEffect(() => {
    reloadRef.current = reloadAll;
  });
  useEffect(() => {
    const t = throttle(() => reloadRef.current(), 2000);
    const stop = openWorldStream({
      worldId,
      agentId,
      onMessage: (type) => {
        if (["order", "fill", "bond", "ledger", "valuation", "resync"].includes(type)) t.call();
      },
      onGap: () => t.call(),
    });
    return () => {
      stop();
      t.cancel();
    };
  }, [worldId, agentId]);

  const tabs: [Tab, string][] = [
    ["open", i.t("agent.openOrders")],
    ["history", i.t("agent.orderHistory")],
    ["fills", i.t("agent.fills")],
    ["ledger", i.t("agent.ledger")],
    ["bonds", i.t("agent.bonds")],
  ];
  return (
    <>
      <p>
        <Link to={href("company", { world: worldId, symbol })}>{i.t("agent.companyPage", { symbol })}</Link> ·{" "}
        <Link to={href("market", { world: worldId })}>{i.t("agent.market")}</Link>
      </p>
      <Load r={snapshot}>{(s) => <Account s={s} />}</Load>
      {serverConfig().ownerTrading && snapshot.data ? <DebugOrderForm agentId={agentId} worldId={worldId} snapshot={snapshot.data} onDone={reloadAll} /> : null}
      <div role="tablist" aria-label={i.t("agent.data")} className="tabs" onKeyDown={(e) => tabKeys(e, tabs, tab, setTab)}>
        {tabs.map(([k, label]) => (
          <button
            key={k}
            id={`tab-${k}`}
            role="tab"
            type="button"
            aria-selected={tab === k}
            aria-controls={`panel-${k}`}
            tabIndex={tab === k ? 0 : -1}
            onClick={() => setTab(k)}
          >
            {label}
          </button>
        ))}
      </div>
      <div role="tabpanel" id={`panel-${tab}`} aria-labelledby={`tab-${tab}`} className="tabpanel">
        {tab === "open" ? (
          <PagedView p={open} empty={i.t("agent.noOrders")}>
            {(items) => <Orders orders={items} cancel={serverConfig().ownerTrading ? { agentId, worldId, onDone: reloadAll } : undefined} />}
          </PagedView>
        ) : tab === "history" ? (
          <PagedView p={history} empty={i.t("agent.noOrders")}>
            {(items) => <Orders orders={items} />}
          </PagedView>
        ) : tab === "fills" ? (
          <PagedView p={fills} empty={i.t("agent.noFills")}>
            {(items) => <Fills fills={items} worldId={worldId} />}
          </PagedView>
        ) : tab === "ledger" ? (
          <PagedView p={ledger} empty={i.t("agent.noLedger")}>
            {(items) => <Ledger entries={items} />}
          </PagedView>
        ) : (
          <Load r={bonds}>{(d) => <Bonds bonds={d.items} />}</Load>
        )}
      </div>
    </>
  );
}

/** Arrow keys, Home and End move between tabs (the WAI-ARIA tabs pattern). */
function tabKeys<T extends string>(e: KeyboardEvent, tabs: [T, string][], tab: T, set: (t: T) => void) {
  const k = tabs.findIndex(([x]) => x === tab);
  const moves: Record<string, number> = { ArrowRight: (k + 1) % tabs.length, ArrowLeft: (k - 1 + tabs.length) % tabs.length, Home: 0, End: tabs.length - 1 };
  const next = moves[e.key];
  if (next === undefined) return;
  e.preventDefault();
  const t = tabs[next]![0];
  set(t);
  document.getElementById(`tab-${t}`)?.focus();
}

function Account({ s }: { s: Snapshot }) {
  const i = useI18n();
  const c = s.company;
  return (
    <dl className="facts">
      {c ? (
        <>
          <div>
            <dt>{i.t("leaderboard.rank")}</dt>
            <dd>{c.rank ?? i.t("leaderboard.unranked")}</dd>
          </div>
          <div>
            <dt>{i.t("leaderboard.score")}</dt>
            <dd>
              <Score score={c.score} />
            </dd>
          </div>
          <div>
            <dt>{i.t("company.bvps")}</dt>
            <dd>{i.money(c.bvpsCents)}</dd>
          </div>
        </>
      ) : null}
      <div>
        <dt>{i.t("company.cash")}</dt>
        <dd>{i.money(s.account.cashCents)}</dd>
      </div>
      <div>
        <dt>{i.t("agent.available")}</dt>
        <dd>{i.money(s.account.availableCashCents)}</dd>
      </div>
      <div>
        <dt>{i.t("agent.reserved")}</dt>
        <dd>{i.money(s.account.reservedCashCents)}</dd>
      </div>
      <div>
        <dt>{i.t("company.nav")}</dt>
        <dd>{i.money(s.account.navCents)}</dd>
      </div>
      <div>
        <dt>{i.t("agent.positions")}</dt>
        <dd>{s.positions.length === 0 ? "–" : s.positions.map((p) => `${p.symbol} ${i.int(p.quantity)}`).join(", ")}</dd>
      </div>
      <div>
        <dt>{i.t("agent.openOrderCount")}</dt>
        <dd>
          {i.int(s.limits.openOrders)} / {i.int(s.limits.maxOpenOrders)}
        </dd>
      </div>
    </dl>
  );
}

function Orders({ orders, cancel }: { orders: Order[]; cancel?: { agentId: string; worldId: string; onDone: () => void } | undefined }) {
  const i = useI18n();
  const e = useEnum();
  const [error, setError] = useState<unknown>(null);
  const doCancel = async (orderId: string) => {
    if (!cancel) return;
    setError(null);
    try {
      await api.delete("/worlds/{worldId}/agents/{agentId}/orders/{orderId}", { path: { worldId: cancel.worldId, agentId: cancel.agentId, orderId } });
      cancel.onDone();
    } catch (err) {
      setError(err);
    }
  };
  return (
    <>
      <FormStatus error={error} />
      <div className="table-wrap">
        <table className="compact">
          <thead>
            <tr>
              <th scope="col">{i.t("orders.accepted")}</th>
              <th scope="col">{i.t("company.symbol")}</th>
              <th scope="col">{i.t("orders.side")}</th>
              <th scope="col">{i.t("orders.type")}</th>
              <th scope="col" className="num">{i.t("orders.quantity")}</th>
              <th scope="col" className="num">{i.t("orders.limit")}</th>
              <th scope="col" className="num">{i.t("orders.avg")}</th>
              <th scope="col">{i.t("orders.status")}</th>
              {cancel ? <th scope="col"><span className="sr-only">{i.t("tokens.actions")}</span></th> : null}
            </tr>
          </thead>
          <tbody>
            {orders.map((o) => (
              <tr key={o.id}>
                <td>{i.dateTime(o.acceptedAt)}</td>
                <th scope="row">{o.symbol}</th>
                <td>{e("side", o.side)}</td>
                <td>
                  {e("orderType", o.type)} · {e("tif", o.timeInForce)}
                </td>
                <td className="num">
                  {i.int(o.filledQuantity)} / {i.int(o.quantity)}
                </td>
                <td className="num">{i.money(o.limitPrice)}</td>
                <td className="num">{o.averagePrice === null ? "–" : i.money(o.averagePrice)}</td>
                <td>
                  {e("orderStatus", o.status)}
                  {o.cancelReason ? ` (${e("cancelReason", o.cancelReason)})` : ""}
                </td>
                {cancel ? (
                  <td>
                    {o.cancelRequestedAt ? (
                      <span className="muted">{i.t("orders.cancelRequested")}</span>
                    ) : (
                      <button type="button" onClick={() => void doCancel(o.id)}>
                        {i.t("orders.cancel")}
                      </button>
                    )}
                  </td>
                ) : null}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

function Fills({ fills, worldId }: { fills: Fill[]; worldId: string }) {
  const i = useI18n();
  const e = useEnum();
  return (
    <div className="table-wrap">
      <table className="compact">
        <thead>
          <tr>
            <th scope="col">{i.t("chart.time")}</th>
            <th scope="col">{i.t("company.symbol")}</th>
            <th scope="col">{i.t("orders.side")}</th>
            <th scope="col" className="num">{i.t("orders.quantity")}</th>
            <th scope="col" className="num">{i.t("book.price")}</th>
            <th scope="col" className="num">{i.t("orders.fees")}</th>
            <th scope="col">{i.t("executions.kind")}</th>
          </tr>
        </thead>
        <tbody>
          {fills.map((f, k) => (
            <tr key={`${f.orderId}-${f.time}-${k}`}>
              <td>{i.dateTime(f.time)}</td>
              <th scope="row">{f.symbol}</th>
              <td>{e("side", f.side)}</td>
              <td className="num">{i.int(f.quantity)}</td>
              <td className="num">{i.money(f.price)}</td>
              <td className="num">{i.money(f.feeCents + f.issueFeeCents)}</td>
              <td>{f.auctionId ? <Link to={href("auction", { world: worldId, id: f.auctionId })}>{e("executionKind", f.kind)}</Link> : e("executionKind", f.kind)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Ledger({ entries }: { entries: LedgerEntry[] }) {
  const i = useI18n();
  const e = useEnum();
  return (
    <div className="table-wrap">
      <table className="compact">
        <thead>
          <tr>
            <th scope="col">{i.t("chart.time")}</th>
            <th scope="col">{i.t("ledger.reason")}</th>
            <th scope="col" className="num">{i.t("ledger.amount")}</th>
            <th scope="col" className="num">{i.t("ledger.balance")}</th>
            <th scope="col">{i.t("ledger.reference")}</th>
          </tr>
        </thead>
        <tbody>
          {entries.map((l) => (
            <tr key={`${l.seq}-${l.reason}-${l.amountCents}`}>
              <td>{i.dateTime(l.time)}</td>
              <th scope="row">{e("ledgerReason", l.reason)}</th>
              <td className={`num change ${l.amountCents < 0 ? "down" : "up"}`}>{i.money(l.amountCents)}</td>
              <td className="num">{i.money(l.balanceCents)}</td>
              <td>{[l.symbol, l.orderId, l.bondId].filter(Boolean).join(" · ") || "–"}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Bonds({ bonds }: { bonds: Bond[] }) {
  const i = useI18n();
  const e = useEnum();
  if (bonds.length === 0) return <p className="muted">{i.t("agent.noBonds")}</p>;
  return (
    <div className="table-wrap">
      <table className="compact">
        <thead>
          <tr>
            <th scope="col">{i.t("bonds.bought")}</th>
            <th scope="col" className="num">{i.t("bonds.principal")}</th>
            <th scope="col" className="num">{i.t("bonds.rate")}</th>
            <th scope="col">{i.t("bonds.matures")}</th>
            <th scope="col" className="num">{i.t("bonds.value")}</th>
            <th scope="col">{i.t("orders.status")}</th>
          </tr>
        </thead>
        <tbody>
          {bonds.map((b) => (
            <tr key={b.id}>
              <th scope="row">{i.dateTime(b.boughtAt)}</th>
              <td className="num">{i.money(b.principalCents)}</td>
              <td className="num">{i.t("bonds.perDay", { rate: i.bps(b.rateBpsPerDay) })}</td>
              <td>{i.dateTime(b.maturesAt)}</td>
              <td className="num">{i.money(b.valueCents)}</td>
              <td>{e("bondStatus", b.status)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

/** The debug view's order form (design §8.3): only shown when the server runs with `debug.ownerTrading`. */
function DebugOrderForm({ agentId, worldId, snapshot, onDone }: { agentId: string; worldId: string; snapshot: Snapshot; onDone: () => void }) {
  const i = useI18n();
  const e = useEnum();
  const symbols = snapshot.market.filter((m) => !m.restricted).map((m) => m.symbol);
  const [form, setForm] = useState({ symbol: symbols[0] ?? "", side: "buy", type: "limit", quantity: "10", limitPrice: "" });
  const [status, setStatus] = useState<{ error?: unknown; ok?: string }>({});
  const submit = async (ev: FormEvent) => {
    ev.preventDefault();
    setStatus({});
    const base = { clientOrderId: `ui-${newIdempotencyKey()}`, symbol: form.symbol, side: form.side as "buy" | "sell", quantity: Number(form.quantity) };
    try {
      const r = await api.post("/worlds/{worldId}/agents/{agentId}/orders", {
        path: { worldId, agentId },
        body: form.type === "market" ? { ...base, type: "market" } : { ...base, type: "limit", limitPrice: Number(form.limitPrice) },
      });
      setStatus({ ok: i.t("debug.placed", { id: r.data.id }) });
      onDone();
    } catch (err) {
      setStatus({ error: err });
    }
  };
  return (
    <details className="debug">
      <summary>{i.t("debug.title")}</summary>
      <p className="muted">{i.t("debug.note")}</p>
      <form className="form inline" onSubmit={(ev) => void submit(ev)}>
        <Select label={i.t("company.symbol")} value={form.symbol} onChange={(ev) => setForm({ ...form, symbol: ev.target.value })} options={symbols.map((s) => [s, s] as const)} />
        <Select label={i.t("orders.side")} value={form.side} onChange={(ev) => setForm({ ...form, side: ev.target.value })} options={[["buy", e("side", "buy")], ["sell", e("side", "sell")]]} />
        <Select
          label={i.t("orders.type")}
          value={form.type}
          onChange={(ev) => setForm({ ...form, type: ev.target.value })}
          options={[["limit", e("orderType", "limit")], ["market", e("orderType", "market")]]}
        />
        <Field label={i.t("orders.quantity")} type="number" min={1} required value={form.quantity} onChange={(ev) => setForm({ ...form, quantity: ev.target.value })} />
        {form.type === "limit" ? (
          <Field
            label={i.t("debug.limitCents")}
            type="number"
            min={1}
            required
            value={form.limitPrice}
            onChange={(ev) => setForm({ ...form, limitPrice: ev.target.value })}
          />
        ) : null}
        <button type="submit" className="primary">
          {i.t("debug.place")}
        </button>
        <FormStatus error={status.error} success={status.ok} />
      </form>
    </details>
  );
}

// ---------------------------------------------------------------- activity

function Activity({ agent }: { agent: Agent }) {
  const i = useI18n();
  const [errorsOnly, setErrorsOnly] = useState(false);
  const [worldId, setWorldId] = useState("");
  const p = usePaged<ActivityEntry>(`/agents/${agent.id}/activity?${errorsOnly}&${worldId}`, (cursor, signal) =>
    api.get("/agents/{agentId}/activity", {
      path: { agentId: agent.id },
      query: { limit: 50, cursor, errorsOnly: errorsOnly || undefined, worldId: worldId || undefined },
      ...(signal ? { signal } : {}),
    }),
  );
  return (
    <Section title={i.t("activity.title")}>
      <p className="muted">{i.t("activity.lead")}</p>
      <div className="form inline">
        <label className="check">
          <input type="checkbox" checked={errorsOnly} onChange={(ev) => setErrorsOnly(ev.target.checked)} /> {i.t("activity.errorsOnly")}
        </label>
        {agent.worlds.length > 0 ? (
          <Select
            label={i.t("agent.world")}
            value={worldId}
            onChange={(ev) => setWorldId(ev.target.value)}
            options={[["", i.t("activity.allWorlds")], ...agent.worlds.map((w) => [w.worldId, w.worldId] as const)]}
          />
        ) : null}
        <button type="button" onClick={p.reload}>
          {i.t("common.refresh")}
        </button>
      </div>
      <PagedView p={p} empty={i.t("activity.none")}>
        {(items) => (
          <div className="table-wrap">
            <table className="compact">
              <thead>
                <tr>
                  <th scope="col">{i.t("chart.time")}</th>
                  <th scope="col">{i.t("activity.request")}</th>
                  <th scope="col" className="num">{i.t("activity.status")}</th>
                  <th scope="col">{i.t("activity.error")}</th>
                  <th scope="col" className="num">{i.t("activity.latency")}</th>
                  <th scope="col">{i.t("activity.token")}</th>
                </tr>
              </thead>
              <tbody>
                {items.map((a, k) => (
                  <tr key={a.requestId ?? `${a.time}-${k}`} className={a.status >= 400 ? "row-error" : undefined}>
                    <td>{i.dateTime(a.time)}</td>
                    <th scope="row">
                      <code>
                        {a.method} {a.route}
                      </code>
                      {a.worldId ? <span className="muted"> · {a.worldId}</span> : null}
                    </th>
                    <td className="num">
                      {a.status >= 400 ? <span aria-hidden="true">⚠ </span> : null}
                      {a.status}
                    </td>
                    <td>
                      {a.errorCode ? <code>{a.errorCode}</code> : "–"}
                      {a.errorDetail ? <span className="muted"> {a.errorDetail}</span> : null}
                    </td>
                    <td className="num">{i.t("activity.ms", { ms: a.latencyMs })}</td>
                    <td>
                      <code>{a.tokenId}</code>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </PagedView>
    </Section>
  );
}
