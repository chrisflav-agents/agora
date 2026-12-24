// `/w/{world}/leaderboard`: ranked AGs (shared ranks as the server gives them, unranked liquidated
// and disqualified AGs marked), the owner table, the house table, and the score history of the
// top 10 when the event log is readable (design §8.2, §3.5).

import { api, ApiError } from "../api/client";
import type { LeaderboardEntry } from "../api/types";
import { LineChart } from "../charts/LineChart";
import { Badge, Load, Page, Score, Section, useEnum } from "../components";
import { useResource } from "../data";
import { loadValuationHistory, scoreSeries } from "../history";
import { useI18n, type MessageKey } from "../i18n";
import { useLiveReload, useWorld } from "../live";
import { href, Link } from "../router";

export function LeaderboardPage() {
  const i = useI18n();
  const { worldId } = useWorld();
  const lb = useResource(`/worlds/${worldId}/leaderboard`, (signal) =>
    api.get("/worlds/{worldId}/leaderboard", { path: { worldId }, signal }),
  );
  useLiveReload(["valuation", "company"], lb.reload);
  return (
    <Page title={i.t("leaderboard.title")}>
      <Load r={lb}>
        {(d) => (
          <>
            <p className="muted">
              {i.t("leaderboard.asOf", { time: i.dateTime(d.asOf) })}
              {d.final ? ` · ${i.t("leaderboard.final")}` : ""}
            </p>
            <Section title={i.t("leaderboard.companies")}>
              <p className="muted">{i.t("leaderboard.scoreNote")}</p>
              <LeaderboardTable worldId={worldId} entries={d.entries} full />
            </Section>
            <Section title={i.t("leaderboard.history")}>
              <ScoreHistory worldId={worldId} symbols={d.entries.filter((e) => e.rank !== null).slice(0, 10).map((e) => e.symbol)} />
            </Section>
            <Section title={i.t("leaderboard.owners")}>
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <th scope="col" className="num">
                        {i.t("leaderboard.rank")}
                      </th>
                      <th scope="col">{i.t("leaderboard.owner")}</th>
                      <th scope="col">{i.t("leaderboard.bestCompany")}</th>
                      <th scope="col" className="num">
                        {i.t("leaderboard.score")}
                      </th>
                    </tr>
                  </thead>
                  <tbody>
                    {d.owners.map((o) => (
                      <tr key={o.ownerHandle}>
                        <td className="num">{o.rank}</td>
                        <th scope="row">{o.ownerHandle}</th>
                        <td>
                          <Link to={href("company", { world: worldId, symbol: o.symbol })}>{o.symbol}</Link>
                        </td>
                        <td className="num">
                          <Score score={o.score} />
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </Section>
            <Section title={i.t("leaderboard.house")}>
              <p className="muted">{i.t("leaderboard.houseNote")}</p>
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <th scope="col">{i.t("leaderboard.holder")}</th>
                      <th scope="col" className="num">
                        {i.t("leaderboard.budget")}
                      </th>
                      <th scope="col" className="num">
                        {i.t("company.nav")}
                      </th>
                      <th scope="col" className="num">
                        {i.t("leaderboard.pnl")}
                      </th>
                      <th scope="col" className="num">
                        {i.t("company.cash")}
                      </th>
                      <th scope="col">{i.t("leaderboard.positions")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {d.house.map((h) => (
                      <tr key={h.holder}>
                        <th scope="row">
                          {h.holder} <span className="muted">({i.t(houseRole(h.holder))})</span>
                        </th>
                        <td className="num">{i.money(h.budgetCents)}</td>
                        <td className="num">{i.money(h.navCents)}</td>
                        <td className="num">{i.money(h.pnlCents)}</td>
                        <td className="num">{i.money(h.cashCents)}</td>
                        <td>
                          {h.positions.length === 0
                            ? "–"
                            : h.positions.map((p, k) => (
                                <span key={p.symbol}>
                                  {k > 0 ? ", " : ""}
                                  <Link to={href("company", { world: worldId, symbol: p.symbol })}>{p.symbol}</Link>{" "}
                                  {i.int(p.quantity)}
                                </span>
                              ))}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </Section>
          </>
        )}
      </Load>
    </Page>
  );
}

/** The message key naming what a house fund does (design §5.8). */
export function houseRole(holder: string): MessageKey {
  if (holder === "ipo") return "house.role.ipo";
  if (holder === "mm") return "house.role.mm";
  if (holder === "fundamental") return "house.role.fundamental";
  if (holder.startsWith("noise-")) return "house.role.noise";
  return "house.role.other";
}

export function LeaderboardTable({
  worldId,
  entries,
  full = false,
}: {
  worldId: string;
  entries: readonly LeaderboardEntry[];
  full?: boolean;
}) {
  const i = useI18n();
  const e = useEnum();
  if (entries.length === 0) return <p className="muted">{i.t("leaderboard.empty")}</p>;
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th scope="col" className="num">
              {i.t("leaderboard.rank")}
            </th>
            <th scope="col">{i.t("company.symbol")}</th>
            <th scope="col">{i.t("company.name")}</th>
            {full ? <th scope="col">{i.t("company.agent")}</th> : null}
            {full ? <th scope="col">{i.t("company.owner")}</th> : null}
            <th scope="col" className="num">
              {i.t("leaderboard.score")}
            </th>
            {full ? (
              <th scope="col" className="num">
                {i.t("company.bvps")}
              </th>
            ) : null}
            <th scope="col" className="num">
              {i.t("company.nav")}
            </th>
            {full ? (
              <th scope="col" className="num">
                {i.t("company.markPrice")}
              </th>
            ) : null}
          </tr>
        </thead>
        <tbody>
          {entries.map((x) => (
            <tr key={x.symbol} className={x.rank === null ? "muted" : undefined}>
              <td className="num">
                {x.rank ?? (
                  <Badge kind="muted">
                    {x.disqualified ? i.t("leaderboard.disqualified") : x.status === "liquidated" ? e("companyStatus", x.status) : i.t("leaderboard.unranked")}
                  </Badge>
                )}
              </td>
              <th scope="row">
                <Link to={href("company", { world: worldId, symbol: x.symbol })}>{x.symbol}</Link>
              </th>
              <td>{x.companyName}</td>
              {full ? <td>{x.agentHandle}</td> : null}
              {full ? <td>{x.ownerHandle}</td> : null}
              <td className="num">
                <Score score={x.score} />
              </td>
              {full ? <td className="num">{i.money(x.bvpsCents)}</td> : null}
              <td className="num">{i.money(x.navCents)}</td>
              {full ? <td className="num">{i.money(x.markPrice)}</td> : null}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

/** The score history of `symbols` from the event log, or why it is not available. */
export function ScoreHistory({ worldId, symbols }: { worldId: string; symbols: readonly string[] }) {
  const i = useI18n();
  const history = useResource(`/worlds/${worldId}/events#valuations`, async (signal) => ({
    data: await loadValuationHistory(worldId, signal),
    seq: null,
  }));
  if (history.error instanceof ApiError && (history.error.status === 403 || history.error.status === 404)) {
    return <p className="muted">{i.t("history.unavailable")}</p>;
  }
  return (
    <Load r={history}>
      {(points) => <LineChart title={i.t("history.score")} series={scoreSeries(points, symbols)} format={i.score} />}
    </Load>
  );
}
