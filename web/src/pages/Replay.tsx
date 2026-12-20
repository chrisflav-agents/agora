// `/w/{world}/replay`: a time slider over the world's valuation points (design §8.2), with the
// market table and the ranking as of the chosen point and the score chart up to it. The points
// come from the event log, so the page works where the log is readable (an ended public world, an
// own sandbox, an admin); elsewhere it says when it becomes available.

import { useState } from "react";
import { ApiError } from "../api/client";
import { LineChart } from "../charts/LineChart";
import { Load, Page, Score, Section } from "../components";
import { useResource } from "../data";
import { loadValuationHistory, scoreSeries, type ValuationPoint } from "../history";
import { useI18n } from "../i18n";
import { useWorld } from "../live";
import { href, Link } from "../router";

export function ReplayPage() {
  const i = useI18n();
  const { worldId } = useWorld();
  const history = useResource(`/worlds/${worldId}/events#valuations`, async (signal) => ({
    data: await loadValuationHistory(worldId, signal),
    seq: null,
  }));
  const unavailable = history.error instanceof ApiError && (history.error.status === 403 || history.error.status === 404);
  return (
    <Page title={i.t("replay.title")}>
      <p className="lead">{i.t("replay.lead")}</p>
      {unavailable ? (
        <p className="muted">{i.t("history.unavailable")}</p>
      ) : (
        <Load r={history}>{(points) => (points.length === 0 ? <p className="muted">{i.t("replay.none")}</p> : <Replay points={points} />)}</Load>
      )}
    </Page>
  );
}

function Replay({ points }: { points: readonly ValuationPoint[] }) {
  const i = useI18n();
  const { worldId } = useWorld();
  const [index, setIndex] = useState(points.length - 1);
  const k = Math.min(index, points.length - 1);
  const p = points[k]!;
  const ranked = [...p.leaderboard].sort((a, b) => (a.rank ?? Infinity) - (b.rank ?? Infinity));
  const top = ranked.filter((r) => r.rank !== null).slice(0, 10).map((r) => r.symbol);
  const when = i.dateTime(new Date(p.asOf).toISOString());
  return (
    <>
      <div className="field slider">
        <label htmlFor="replay-slider">{i.t("replay.point", { n: k + 1, total: points.length })}</label>
        <input
          id="replay-slider"
          type="range"
          min={0}
          max={points.length - 1}
          step={1}
          value={k}
          aria-valuetext={when}
          onChange={(e) => setIndex(Number(e.target.value))}
        />
        <output htmlFor="replay-slider">{when}</output>
      </div>
      <Section title={i.t("replay.market", { time: when })}>
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th scope="col" className="num">{i.t("leaderboard.rank")}</th>
                <th scope="col">{i.t("company.symbol")}</th>
                <th scope="col" className="num">{i.t("company.markPrice")}</th>
                <th scope="col" className="num">{i.t("company.bvps")}</th>
                <th scope="col" className="num">{i.t("company.pb")}</th>
                <th scope="col" className="num">{i.t("company.nav")}</th>
                <th scope="col" className="num">{i.t("leaderboard.score")}</th>
              </tr>
            </thead>
            <tbody>
              {ranked.map((r) => {
                const c = p.companies.find((x) => x.symbol === r.symbol);
                return (
                  <tr key={r.symbol} className={r.rank === null ? "muted" : undefined}>
                    <td className="num">{r.rank ?? i.t("leaderboard.unranked")}</td>
                    <th scope="row">
                      <Link to={href("company", { world: worldId, symbol: r.symbol })}>{r.symbol}</Link>
                    </th>
                    <td className="num">{c ? i.money(c.mark) : "–"}</td>
                    <td className="num">{c ? i.money(c.bvps) : "–"}</td>
                    <td className="num">{c ? i.ratio(c.mark, c.bvps) : "–"}</td>
                    <td className="num">{c ? i.money(c.nav) : "–"}</td>
                    <td className="num">
                      <Score score={r.score} />
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </Section>
      <Section title={i.t("leaderboard.history")}>
        <LineChart title={i.t("history.score")} series={scoreSeries(points.slice(0, k + 1), top)} format={i.score} />
      </Section>
    </>
  );
}
