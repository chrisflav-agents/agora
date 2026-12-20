// The frame of a world's pages: its navigation, status and the state of the live stream.

import type { ReactNode } from "react";
import { Badge, ErrorBox, useEnum } from "../components";
import { useI18n } from "../i18n";
import { useWorld } from "../live";
import { href, Link } from "../router";

export function WorldNav() {
  const { t } = useI18n();
  const e = useEnum();
  const { worldId, world, live } = useWorld();
  const w = world.data;
  return (
    <div className="world-bar">
      <nav aria-label={t("world.nav")}>
        <ul className="tabs">
          <li>
            <Link to={href("market", { world: worldId })}>{w?.name ?? worldId}</Link>
          </li>
          <li>
            <Link to={href("leaderboard", { world: worldId })}>{t("world.leaderboard")}</Link>
          </li>
          <li>
            <Link to={href("auctions", { world: worldId })}>{t("world.auctions")}</Link>
          </li>
          <li>
            <Link to={href("replay", { world: worldId })}>{t("world.replay")}</Link>
          </li>
        </ul>
      </nav>
      <p className="world-status">
        {w ? (
          <>
            <Badge kind={w.status === "open" ? "info" : "muted"}>{e("worldStatus", w.status)}</Badge>{" "}
            {w.halted ? <Badge kind="warn">{t("world.halted")}</Badge> : null}{" "}
            {w.kind === "sandbox" ? <Badge kind="muted">{t("worlds.sandbox")}</Badge> : null}{" "}
            <span className="muted">
              {t("world.time")}: {e("clockMode", w.config.clock.mode)}
            </span>
          </>
        ) : null}{" "}
        <span className={`live-dot ${live.status}`} role="status">
          {t(`live.${live.status}`)}
        </span>
      </p>
    </div>
  );
}

/** Shows the world's pages once the world is known; a missing world is a "not found" page. */
export function WorldGate({ children }: { children: ReactNode }) {
  const { world } = useWorld();
  if (!world.data && world.error) return <ErrorBox error={world.error} retry={world.reload} />;
  return (
    <>
      <WorldNav />
      {children}
    </>
  );
}
