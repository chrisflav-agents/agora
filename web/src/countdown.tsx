// The countdown to the next auction (design §8.2, §8.6): it ticks visibly every second, while a
// polite live region announces it only once a minute (and when the random-end window starts), so
// screen readers are not flooded.

import { useEffect, useState } from "react";
import type { NextAuction, World } from "./api/types";
import { formatDuration } from "./format";
import { useI18n } from "./i18n";
import { clockNow, clockRate, type WorldClock } from "./live";

/** The world clock of a world read over REST, starting when the answer arrived. */
export function clockOf(world: World | undefined, at: number): WorldClock | null {
  return world && at > 0 ? { worldAt: Date.parse(world.worldTime), wallAt: at, rate: clockRate(world) } : null;
}

/** Wall-clock milliseconds until world time `target`, or null when the clock does not run. */
export function wallMsUntil(target: number, clock: WorldClock, wallNow: number): number | null {
  if (clock.rate <= 0) return null;
  return (target - clockNow(clock, wallNow)) / clock.rate;
}

export function AuctionCountdown({ next, clock, quiet = false }: { next: NextAuction; clock: WorldClock; quiet?: boolean }) {
  const i = useI18n();
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(id);
  }, []);
  const ms = wallMsUntil(Date.parse(next.scheduledAt), clock, now);
  const kind = i.t(`auctionKind.${next.kind}`);
  let visible: string;
  let spoken: string;
  if (ms === null) {
    visible = i.t("countdown.manual", { time: i.dateTime(next.scheduledAt) });
    spoken = visible;
  } else if (ms > 0) {
    visible = formatDuration(ms);
    spoken = i.t("countdown.spoken", { kind, minutes: Math.ceil(ms / 60_000) });
  } else {
    visible = next.randomEndSeconds > 0 ? i.t("countdown.randomEnd") : i.t("countdown.clearing");
    spoken = visible;
  }
  return (
    <div className="countdown">
      <span className="muted">{i.t("countdown.next", { kind })}</span>{" "}
      <strong aria-hidden={quiet ? undefined : true} className="countdown-time">
        {visible}
      </strong>
      {next.randomEndSeconds > 0 ? (
        <span className="muted"> {i.t("countdown.window", { seconds: i.seconds(next.randomEndSeconds) })}</span>
      ) : null}
      {next.cancelLockAt ? (
        <span className="muted"> · {i.t("countdown.cancelLock", { time: i.time(next.cancelLockAt) })}</span>
      ) : null}
      {quiet ? null : <Announce text={spoken} />}
    </div>
  );
}

/** A polite live region that changes only when `text` does (callers keep it coarse). */
function Announce({ text }: { text: string }) {
  return (
    <span className="sr-only" role="status" aria-live="polite">
      {text}
    </span>
  );
}
