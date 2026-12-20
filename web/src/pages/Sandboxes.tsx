// `/sandboxes`: the owner's sandbox worlds (design §7, §8.2): create one (clock, matching mode,
// duration, same-owner trading, agents per owner, seed), rename it, and drive a manual clock.

import { useState, type FormEvent } from "react";
import { api, newIdempotencyKey } from "../api/client";
import type { WorldCreate, WorldSummary } from "../api/types";
import { Badge, Field, FormStatus, Load, Page, Section, Select, useEnum } from "../components";
import { useResource } from "../data";
import { useI18n } from "../i18n";
import { href, Link, navigate } from "../router";
import { RequireSession } from "./Account";

export function SandboxesPage() {
  return <RequireSession>{() => <Sandboxes />}</RequireSession>;
}

function Sandboxes() {
  const i = useI18n();
  const list = useResource("/worlds?kind=sandbox", (signal) => api.get("/worlds", { query: { kind: "sandbox" }, signal }));
  return (
    <Page title={i.t("sandboxes.title")}>
      <p className="lead">{i.t("sandboxes.lead")}</p>
      <Load r={list}>
        {(d) =>
          d.items.length === 0 ? (
            <p className="muted">{i.t("sandboxes.none")}</p>
          ) : (
            d.items.map((w) => <SandboxCard key={w.id} summary={w} onChanged={list.reload} />)
          )
        }
      </Load>
      <Section title={i.t("sandboxes.create")}>
        <CreateSandbox />
      </Section>
    </Page>
  );
}

const STEPS = [60, 600, 3600, 86_400] as const;

function SandboxCard({ summary, onChanged }: { summary: WorldSummary; onChanged: () => void }) {
  const i = useI18n();
  const e = useEnum();
  const world = useResource(`/worlds/${summary.id}`, (signal) => api.get("/worlds/{worldId}", { path: { worldId: summary.id }, signal }));
  const [status, setStatus] = useState<{ error?: unknown; ok?: string }>({});
  const [busy, setBusy] = useState(false);
  const [seconds, setSeconds] = useState("");
  const [to, setTo] = useState("");
  const [name, setName] = useState(summary.name);
  const w = world.data;
  const manual = w?.config.clock.mode === "manual" && w.status !== "ended";

  const advance = async (body: { advanceSeconds: number } | { to: string }) => {
    setBusy(true);
    setStatus({});
    try {
      const r = await api.post("/worlds/{worldId}/clock", { path: { worldId: summary.id }, body, idempotencyKey: newIdempotencyKey() });
      world.mutate(() => r.data);
      setStatus({ ok: i.t("sandboxes.advanced", { time: i.dateTime(r.data.worldTime) }) });
    } catch (err) {
      setStatus({ error: err });
    } finally {
      setBusy(false);
    }
  };
  const rename = async (ev: FormEvent) => {
    ev.preventDefault();
    setStatus({});
    try {
      await api.patch("/worlds/{worldId}", { path: { worldId: summary.id }, body: { name: name.trim() } });
      onChanged();
      setStatus({ ok: i.t("common.saved") });
    } catch (err) {
      setStatus({ error: err });
    }
  };

  return (
    <article className="card" aria-labelledby={`sbx-${summary.id}`}>
      <h2 id={`sbx-${summary.id}`}>
        <Link to={href("market", { world: summary.id })}>{summary.name}</Link> <Badge kind="muted">{e("worldStatus", summary.status)}</Badge>
      </h2>
      <p className="muted">
        <code>{summary.id}</code> · {e("mode", summary.mode)} · {i.t("worlds.companies")}: {i.int(summary.companies)}
        {w ? ` · ${e("clockMode", w.config.clock.mode)}${w.config.clock.mode === "scaled" ? ` ×${w.config.clock.scale ?? 1}` : ""}` : ""}
      </p>
      {w ? (
        <p>
          {i.t("world.worldTime")}: <strong>{i.dateTime(w.worldTime)}</strong> · {i.t("world.ends")}: {i.dateTime(w.config.endsAt)}
          {w.schedule.nextAuction ? ` · ${i.t("sandboxes.nextAuction", { time: i.dateTime(w.schedule.nextAuction.scheduledAt) })}` : ""}
        </p>
      ) : null}
      {manual ? (
        <div className="clock" role="group" aria-label={i.t("sandboxes.clock")}>
          <p className="buttons">
            {STEPS.map((s) => (
              <button key={s} type="button" disabled={busy} onClick={() => void advance({ advanceSeconds: s })}>
                {i.t("sandboxes.advanceBy", { duration: i.seconds(s) })}
              </button>
            ))}
          </p>
          <form
            className="form inline"
            onSubmit={(ev) => {
              ev.preventDefault();
              const n = Number(seconds);
              if (Number.isInteger(n) && n > 0) void advance({ advanceSeconds: n });
            }}
          >
            <Field label={i.t("sandboxes.seconds")} type="number" min={1} max={31_536_000} required value={seconds} onChange={(ev) => setSeconds(ev.target.value)} />
            <button type="submit" disabled={busy}>
              {i.t("sandboxes.advance")}
            </button>
          </form>
          <form
            className="form inline"
            onSubmit={(ev) => {
              ev.preventDefault();
              const t = Date.parse(`${to}Z`);
              if (!Number.isNaN(t)) void advance({ to: new Date(t).toISOString() });
            }}
          >
            <Field label={i.t("sandboxes.to")} hint={i.t("sandboxes.toHint")} type="datetime-local" step={1} required value={to} onChange={(ev) => setTo(ev.target.value)} />
            <button type="submit" disabled={busy}>
              {i.t("sandboxes.advance")}
            </button>
          </form>
        </div>
      ) : null}
      <form className="form inline" onSubmit={(ev) => void rename(ev)}>
        <Field label={i.t("sandboxes.name")} required maxLength={60} value={name} onChange={(ev) => setName(ev.target.value)} />
        <button type="submit">{i.t("common.save")}</button>
      </form>
      <FormStatus error={status.error} success={status.ok} />
    </article>
  );
}

/** The `WorldCreate` body of the sandbox form. */
export function sandboxBody(
  f: { name: string; description: string; clock: string; scale: string; mode: string; interval: string; days: string; sameOwnerTrading: boolean; agentsPerOwner: string; seed: string },
  now: number,
): WorldCreate {
  const start = Math.floor(now / 1000) * 1000;
  const days = Math.min(30, Math.max(1, Number(f.days) || 1));
  const body: WorldCreate = {
    name: f.name.trim(),
    description: f.description,
    kind: "sandbox",
    config: {
      startsAt: new Date(start).toISOString(),
      endsAt: new Date(start + days * 86_400_000).toISOString(),
      clock: f.clock === "scaled" ? { mode: "scaled", scale: Number(f.scale) } : { mode: "manual" },
      matching:
        f.mode === "continuous" ? { mode: "continuous" } : { mode: "call", call: { intervalSeconds: Number(f.interval) || 600 } },
      rules: { agentsPerOwner: Number(f.agentsPerOwner) || 3 },
      sandbox: { sameOwnerTrading: f.sameOwnerTrading },
      ...(f.seed.trim() ? { seed: f.seed.trim().toLowerCase() } : {}),
    },
  };
  return body;
}

function CreateSandbox() {
  const i = useI18n();
  const e = useEnum();
  const [f, setF] = useState({
    name: "",
    description: "",
    clock: "manual",
    scale: "144",
    mode: "call",
    interval: "600",
    days: "7",
    sameOwnerTrading: true,
    agentsPerOwner: "3",
    seed: "",
  });
  const [error, setError] = useState<unknown>(null);
  const [busy, setBusy] = useState(false);
  const submit = async (ev: FormEvent) => {
    ev.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const r = await api.post("/worlds", { body: sandboxBody(f, Date.now()) });
      navigate(href("market", { world: r.data.id }));
    } catch (err) {
      setError(err);
    } finally {
      setBusy(false);
    }
  };
  return (
    <form className="form narrow" onSubmit={(ev) => void submit(ev)}>
      <Field label={i.t("sandboxes.name")} required maxLength={60} value={f.name} onChange={(ev) => setF({ ...f, name: ev.target.value })} />
      <Select
        label={i.t("sandboxes.clockMode")}
        value={f.clock}
        onChange={(ev) => setF({ ...f, clock: ev.target.value })}
        options={[["manual", e("clockMode", "manual")], ["scaled", e("clockMode", "scaled")]]}
      />
      {f.clock === "scaled" ? (
        <Field label={i.t("sandboxes.scale")} hint={i.t("sandboxes.scaleHint")} type="number" min={1} max={3600} required value={f.scale} onChange={(ev) => setF({ ...f, scale: ev.target.value })} />
      ) : null}
      <Select
        label={i.t("worlds.mode")}
        value={f.mode}
        onChange={(ev) => setF({ ...f, mode: ev.target.value })}
        options={[["call", e("mode", "call")], ["continuous", e("mode", "continuous")]]}
      />
      {f.mode === "call" ? (
        <Field label={i.t("sandboxes.interval")} type="number" min={10} max={86_400} value={f.interval} onChange={(ev) => setF({ ...f, interval: ev.target.value })} />
      ) : null}
      <Field label={i.t("sandboxes.days")} hint={i.t("sandboxes.daysHint")} type="number" min={1} max={30} value={f.days} onChange={(ev) => setF({ ...f, days: ev.target.value })} />
      <Field label={i.t("sandboxes.agentsPerOwner")} type="number" min={1} max={100} value={f.agentsPerOwner} onChange={(ev) => setF({ ...f, agentsPerOwner: ev.target.value })} />
      <label className="check">
        <input type="checkbox" checked={f.sameOwnerTrading} onChange={(ev) => setF({ ...f, sameOwnerTrading: ev.target.checked })} /> {i.t("sandboxes.sameOwnerTrading")}
      </label>
      <Field label={i.t("sandboxes.seed")} hint={i.t("sandboxes.seedHint")} pattern="[0-9a-fA-F]{64}" value={f.seed} onChange={(ev) => setF({ ...f, seed: ev.target.value })} />
      <FormStatus error={error} />
      <button type="submit" className="primary" disabled={busy}>
        {i.t("sandboxes.createSubmit")}
      </button>
    </form>
  );
}
