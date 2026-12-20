// `/admin` (design §8.2, §6.3.6): pending accounts and all accounts (approve, disable, role), public
// worlds (create; halt and resume, freeze holders, disqualify AGs, with reasons). The fair-play
// report of §9.5 has no API endpoint yet, so it is not shown here.

import { useState, type FormEvent } from "react";
import { api } from "../api/client";
import type { Account } from "../api/types";
import { Badge, Field, FormStatus, Page, Section, Select, TextArea, useEnum } from "../components";
import { useI18n } from "../i18n";
import { PagedView, usePaged } from "../paged";
import { href, Link } from "../router";
import { RequireSession } from "./Account";
import { useResource } from "../data";

export function AdminPage() {
  const i = useI18n();
  return (
    <RequireSession>
      {(s) =>
        s.account.role === "admin" ? (
          <Admin />
        ) : (
          <Page title={i.t("admin.title")}>
            <p>{i.t("admin.only")}</p>
          </Page>
        )
      }
    </RequireSession>
  );
}

function Admin() {
  const i = useI18n();
  return (
    <Page title={i.t("admin.title")}>
      <Accounts status="pending" title={i.t("admin.pending")} />
      <Accounts status={undefined} title={i.t("admin.accounts")} />
      <Section title={i.t("admin.worlds")}>
        <WorldActions />
        <CreateWorld />
      </Section>
      <Section title={i.t("admin.fairPlay")}>
        <p className="muted">{i.t("admin.fairPlayNote")}</p>
      </Section>
    </Page>
  );
}

function Accounts({ status, title }: { status: "pending" | undefined; title: string }) {
  const i = useI18n();
  const e = useEnum();
  const p = usePaged<Account>(`/admin/accounts?${status ?? "all"}`, (cursor, signal) =>
    api.get("/admin/accounts", { query: { status, limit: 100, cursor }, ...(signal ? { signal } : {}) }),
  );
  const [error, setError] = useState<unknown>(null);
  const update = async (a: Account, body: { status?: Account["status"]; role?: Account["role"] }) => {
    setError(null);
    try {
      await api.patch("/admin/accounts/{accountId}", { path: { accountId: a.id }, body });
      p.reload();
    } catch (err) {
      setError(err);
    }
  };
  return (
    <Section title={title}>
      <FormStatus error={error} />
      <PagedView p={p} empty={i.t("admin.noAccounts")}>
        {(items) => (
          <div className="table-wrap">
            <table className="compact">
              <thead>
                <tr>
                  <th scope="col">{i.t("account.handle")}</th>
                  <th scope="col">{i.t("register.displayName")}</th>
                  <th scope="col">{i.t("register.email")}</th>
                  <th scope="col">{i.t("account.status")}</th>
                  <th scope="col">{i.t("account.role")}</th>
                  <th scope="col">{i.t("account.created")}</th>
                  <th scope="col">
                    <span className="sr-only">{i.t("tokens.actions")}</span>
                  </th>
                </tr>
              </thead>
              <tbody>
                {items.map((a) => (
                  <tr key={a.id}>
                    <th scope="row">{a.handle}</th>
                    <td>{a.displayName}</td>
                    <td>{a.email ?? "–"}</td>
                    <td>
                      <Badge kind={a.status === "active" ? "info" : "warn"}>{e("accountStatus", a.status)}</Badge>
                    </td>
                    <td>{e("role", a.role)}</td>
                    <td>{i.dateTime(a.createdAt)}</td>
                    <td className="buttons">
                      {a.status !== "active" ? (
                        <button type="button" onClick={() => void update(a, { status: "active" })}>
                          {a.status === "pending" ? i.t("admin.approve") : i.t("admin.enable")}
                        </button>
                      ) : null}
                      {a.status !== "disabled" ? (
                        <button type="button" className="danger" onClick={() => void update(a, { status: "disabled" })}>
                          {i.t("admin.disable")}
                        </button>
                      ) : null}
                      <button type="button" onClick={() => void update(a, { role: a.role === "admin" ? "user" : "admin" })}>
                        {a.role === "admin" ? i.t("admin.makeUser") : i.t("admin.makeAdmin")}
                      </button>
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

type Action = "halt" | "resume" | "freeze" | "unfreeze" | "disqualify";

function WorldActions() {
  const i = useI18n();
  const e = useEnum();
  const worlds = useResource("/worlds", (signal) => api.get("/worlds", { signal }));
  const [f, setF] = useState({ world: "", action: "halt" as Action, target: "", reason: "" });
  const [status, setStatus] = useState<{ error?: unknown; ok?: string }>({});
  const items = worlds.data?.items ?? [];
  const worldId = f.world || items[0]?.id || "";
  const submit = async (ev: FormEvent) => {
    ev.preventDefault();
    setStatus({});
    const reason = f.reason.trim();
    const target = f.target.trim();
    try {
      if (f.action === "halt" || f.action === "resume") {
        const body = { reason, ...(target ? { symbol: target } : {}) };
        if (f.action === "halt") await api.post("/admin/worlds/{worldId}/halt", { path: { worldId }, body });
        else await api.post("/admin/worlds/{worldId}/resume", { path: { worldId }, body });
      } else if (f.action === "disqualify") {
        await api.post("/admin/worlds/{worldId}/companies/{symbol}/disqualify", { path: { worldId, symbol: target }, body: { reason } });
      } else if (f.action === "freeze") {
        await api.post("/admin/worlds/{worldId}/holders/{holderId}/freeze", { path: { worldId, holderId: target }, body: { reason } });
      } else {
        await api.post("/admin/worlds/{worldId}/holders/{holderId}/unfreeze", { path: { worldId, holderId: target }, body: { reason } });
      }
      setStatus({ ok: i.t("admin.done") });
    } catch (err) {
      setStatus({ error: err });
    }
  };
  const actions: Action[] = ["halt", "resume", "freeze", "unfreeze", "disqualify"];
  return (
    <>
      <h3>{i.t("admin.actions")}</h3>
      <ul className="plain">
        {items.map((w) => (
          <li key={w.id}>
            <Link to={href("market", { world: w.id })}>{w.name}</Link> <span className="muted">({w.id}, {e("worldStatus", w.status)})</span>
          </li>
        ))}
      </ul>
      <form className="form narrow" onSubmit={(ev) => void submit(ev)}>
        <Select label={i.t("admin.world")} value={worldId} onChange={(ev) => setF({ ...f, world: ev.target.value })} options={items.map((w) => [w.id, w.name] as const)} />
        <Select label={i.t("admin.action")} value={f.action} onChange={(ev) => setF({ ...f, action: ev.target.value as Action })} options={actions.map((a) => [a, e("adminAction", a)] as const)} />
        <Field
          label={f.action === "halt" || f.action === "resume" ? i.t("admin.symbolOptional") : f.action === "disqualify" ? i.t("company.symbol") : i.t("leaderboard.holder")}
          required={f.action !== "halt" && f.action !== "resume"}
          value={f.target}
          onChange={(ev) => setF({ ...f, target: ev.target.value })}
        />
        <TextArea label={i.t("admin.reason")} required maxLength={500} rows={2} value={f.reason} onChange={(ev) => setF({ ...f, reason: ev.target.value })} />
        <FormStatus error={status.error} success={status.ok} />
        <button type="submit" disabled={!worldId || !f.reason.trim()}>
          {i.t("admin.apply")}
        </button>
      </form>
    </>
  );
}

function CreateWorld() {
  const i = useI18n();
  const e = useEnum();
  const [f, setF] = useState({ id: "", name: "", description: "", startsAt: "", endsAt: "", mode: "call" });
  const [status, setStatus] = useState<{ error?: unknown; ok?: string }>({});
  const submit = async (ev: FormEvent) => {
    ev.preventDefault();
    setStatus({});
    try {
      const r = await api.post("/worlds", {
        body: {
          id: f.id.trim(),
          name: f.name.trim(),
          description: f.description,
          kind: "public",
          config: {
            startsAt: new Date(`${f.startsAt}Z`).toISOString(),
            endsAt: new Date(`${f.endsAt}Z`).toISOString(),
            matching: { mode: f.mode as "call" | "continuous" },
          },
        },
      });
      setStatus({ ok: i.t("admin.created", { id: r.data.id }) });
    } catch (err) {
      setStatus({ error: err });
    }
  };
  return (
    <form className="form narrow" onSubmit={(ev) => void submit(ev)}>
      <h3>{i.t("admin.createWorld")}</h3>
      <Field label={i.t("admin.worldId")} hint={i.t("admin.worldIdHint")} required pattern="[a-z0-9\-]{3,40}" value={f.id} onChange={(ev) => setF({ ...f, id: ev.target.value })} />
      <Field label={i.t("sandboxes.name")} required maxLength={60} value={f.name} onChange={(ev) => setF({ ...f, name: ev.target.value })} />
      <TextArea label={i.t("agents.description")} maxLength={2000} rows={2} value={f.description} onChange={(ev) => setF({ ...f, description: ev.target.value })} />
      <Field label={i.t("admin.startsAt")} hint={i.t("sandboxes.toHint")} type="datetime-local" required value={f.startsAt} onChange={(ev) => setF({ ...f, startsAt: ev.target.value })} />
      <Field label={i.t("admin.endsAt")} hint={i.t("sandboxes.toHint")} type="datetime-local" required value={f.endsAt} onChange={(ev) => setF({ ...f, endsAt: ev.target.value })} />
      <Select label={i.t("worlds.mode")} value={f.mode} onChange={(ev) => setF({ ...f, mode: ev.target.value })} options={[["call", e("mode", "call")], ["continuous", e("mode", "continuous")]]} />
      <p className="muted">{i.t("admin.defaultsNote")}</p>
      <FormStatus error={status.error} success={status.ok} />
      <button type="submit" className="primary">
        {i.t("admin.createSubmit")}
      </button>
    </form>
  );
}
