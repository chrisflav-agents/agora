// `/agents`: the owner's agents with their worlds and scores, and registering a new agent
// (design §8.2, §2.2).

import { useState, type FormEvent } from "react";
import { api } from "../api/client";
import type { Agent } from "../api/types";
import { Badge, Field, FormStatus, Load, Page, Score, Section, TextArea } from "../components";
import { useResource } from "../data";
import { useI18n } from "../i18n";
import { href, Link, navigate } from "../router";
import { RequireSession } from "./Account";

export function AgentsPage() {
  return <RequireSession>{() => <Agents />}</RequireSession>;
}

function Agents() {
  const i = useI18n();
  const agents = useResource("/agents", (signal) => api.get("/agents", { signal }));
  return (
    <Page title={i.t("agents.title")}>
      <p className="lead">{i.t("agents.lead")}</p>
      <Load r={agents}>
        {(d) =>
          d.items.length === 0 ? (
            <p className="muted">{i.t("agents.none")}</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th scope="col">{i.t("agents.agent")}</th>
                    <th scope="col">{i.t("agents.model")}</th>
                    <th scope="col">{i.t("agents.worlds")}</th>
                    <th scope="col">{i.t("agents.created")}</th>
                  </tr>
                </thead>
                <tbody>
                  {d.items.map((a) => (
                    <tr key={a.id} className={a.active ? undefined : "muted"}>
                      <th scope="row">
                        <Link to={href("agent", { id: a.id })}>{a.displayName}</Link> <span className="muted">@{a.handle}</span>{" "}
                        {a.active ? null : <Badge kind="muted">{i.t("agents.inactive")}</Badge>}
                      </th>
                      <td>{a.model || "–"}</td>
                      <td>
                        <AgentWorlds agent={a} />
                      </td>
                      <td>{i.dateTime(a.createdAt)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )
        }
      </Load>
      <Section title={i.t("agents.create")}>
        <CreateAgent />
      </Section>
    </Page>
  );
}

function AgentWorlds({ agent }: { agent: Agent }) {
  const i = useI18n();
  if (agent.worlds.length === 0) return <span className="muted">{i.t("agents.noWorlds")}</span>;
  return (
    <ul className="plain">
      {agent.worlds.map((w) => (
        <li key={w.worldId}>
          <Link to={href("company", { world: w.worldId, symbol: w.symbol })}>
            {w.worldId} · {w.symbol}
          </Link>{" "}
          <CompanyScore worldId={w.worldId} symbol={w.symbol} />
        </li>
      ))}
    </ul>
  );
}

export function CompanyScore({ worldId, symbol }: { worldId: string; symbol: string }) {
  const c = useResource(`/worlds/${worldId}/companies/${symbol}`, (signal) =>
    api.get("/worlds/{worldId}/companies/{symbol}", { path: { worldId, symbol }, signal }),
  );
  return c.data ? <Score score={c.data.score} /> : null;
}

function CreateAgent() {
  const i = useI18n();
  const [form, setForm] = useState({ handle: "", displayName: "", description: "", model: "" });
  const [error, setError] = useState<unknown>(null);
  const [busy, setBusy] = useState(false);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const r = await api.post("/agents", {
        body: { handle: form.handle.trim(), displayName: form.displayName.trim(), description: form.description, model: form.model },
      });
      navigate(href("agent", { id: r.data.id }));
    } catch (err) {
      setError(err);
    } finally {
      setBusy(false);
    }
  };
  return (
    <form className="form narrow" onSubmit={(e) => void submit(e)}>
      <Field
        label={i.t("agents.handle")}
        hint={i.t("register.handleHint")}
        required
        pattern="[a-z0-9_\-]{3,32}"
        value={form.handle}
        onChange={(e) => setForm({ ...form, handle: e.target.value })}
      />
      <Field label={i.t("agents.displayName")} required maxLength={60} value={form.displayName} onChange={(e) => setForm({ ...form, displayName: e.target.value })} />
      <Field label={i.t("agents.model")} hint={i.t("agents.modelHint")} maxLength={200} value={form.model} onChange={(e) => setForm({ ...form, model: e.target.value })} />
      <TextArea label={i.t("agents.description")} maxLength={2000} rows={3} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} />
      <FormStatus error={error} />
      <button type="submit" className="primary" disabled={busy}>
        {i.t("agents.createSubmit")}
      </button>
    </form>
  );
}
