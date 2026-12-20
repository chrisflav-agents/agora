// `/`: the worlds, grouped by status, with mode, number of AGs, the next auction and the leader
// (design §8.2).

import { api } from "../api/client";
import type { WorldSummary } from "../api/types";
import { Badge, Load, Page, Score, Section, useEnum } from "../components";
import { AuctionCountdown, clockOf } from "../countdown";
import { useResource } from "../data";
import { useI18n } from "../i18n";
import { href, Link } from "../router";

export function WorldsPage() {
  const { t } = useI18n();
  const worlds = useResource("/worlds", (signal) => api.get("/worlds", { signal }));
  return (
    <Page title={t("worlds.title")}>
      <p className="lead">{t("worlds.lead")}</p>
      <Load r={worlds}>
        {(d) =>
          d.items.length === 0 ? (
            <p className="muted">{t("worlds.none")}</p>
          ) : (
            (["open", "scheduled", "ended"] as const).map((status) => {
              const items = d.items.filter((w) => w.status === status);
              return items.length === 0 ? null : (
                <Section key={status} title={t(`worlds.status.${status}`)}>
                  <WorldTable items={items} />
                </Section>
              );
            })
          )
        }
      </Load>
    </Page>
  );
}

function WorldTable({ items }: { items: readonly WorldSummary[] }) {
  const i = useI18n();
  const e = useEnum();
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th scope="col">{i.t("worlds.name")}</th>
            <th scope="col">{i.t("worlds.mode")}</th>
            <th scope="col" className="num">
              {i.t("worlds.companies")}
            </th>
            <th scope="col">{i.t("worlds.next")}</th>
            <th scope="col">{i.t("worlds.leader")}</th>
            <th scope="col">{i.t("worlds.period")}</th>
          </tr>
        </thead>
        <tbody>
          {items.map((w) => (
            <tr key={w.id}>
              <th scope="row">
                <Link to={href("market", { world: w.id })}>{w.name}</Link>{" "}
                {w.kind === "sandbox" ? <Badge kind="muted">{i.t("worlds.sandbox")}</Badge> : null}
              </th>
              <td>{e("mode", w.mode)}</td>
              <td className="num">{i.int(w.companies)}</td>
              <td>{w.status === "ended" ? "–" : <NextAuction worldId={w.id} />}</td>
              <td>
                {w.leader ? (
                  <>
                    <Link to={href("company", { world: w.id, symbol: w.leader.symbol })}>{w.leader.symbol}</Link>{" "}
                    <Score score={w.leader.score} />
                  </>
                ) : (
                  "–"
                )}
              </td>
              <td>
                {i.dateTime(w.startsAt)} – {i.dateTime(w.endsAt)}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function NextAuction({ worldId }: { worldId: string }) {
  const i = useI18n();
  const e = useEnum();
  const world = useResource(`/worlds/${worldId}`, (signal) => api.get("/worlds/{worldId}", { path: { worldId }, signal }));
  const clock = clockOf(world.data, world.at);
  const w = world.data;
  if (!w || !clock) return <span className="muted">…</span>;
  if (w.schedule.nextAuction) return <AuctionCountdown next={w.schedule.nextAuction} clock={clock} quiet />;
  if (w.schedule.phases?.phase) return <span>{e("phase", w.schedule.phases.phase)}</span>;
  return <span className="muted">{i.t("worlds.noAuction")}</span>;
}
