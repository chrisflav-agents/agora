// Live updates of an open world (docs/design.md §8.4): one event stream per world, shared by all
// components of the world's pages through a context. Components subscribe to message types; on
// `resync` or a reconnect gap, `epoch` increases and everything that depends on it re-reads REST.
// The world clock follows `hello` and `heartbeat`, so countdowns are right in sandboxes too.

import { createContext, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { api } from "./api/client";
import { openWorldStream, type StreamStatus } from "./api/sse";
import type { World } from "./api/types";
import { throttle, useResource, type Resource } from "./data";
import { useSession } from "./session";

type Handler = (type: string, data: unknown) => void;

/** World time as a function of wall time: `worldAt + rate · (now − wallAt)`. */
export interface WorldClock {
  worldAt: number;
  wallAt: number;
  rate: number;
}

export function clockNow(c: WorldClock, wallNow: number = Date.now()): number {
  return c.worldAt + c.rate * (wallNow - c.wallAt);
}

/** How fast world time runs (design §7): 1 for wall clocks, `scale` for scaled, 0 when manual or not open. */
export function clockRate(world: Pick<World, "status" | "config">): number {
  if (world.status !== "open") return world.status === "scheduled" ? 1 : 0;
  const c = world.config.clock;
  return c.mode === "manual" ? 0 : c.mode === "scaled" ? (c.scale ?? 1) : 1;
}

/** The clock from the most recent of the REST answer and the stream's last word on world time. */
export function newestClock(world: World | undefined, at: number, stream: [number, number] | null, rate: number): WorldClock {
  const rest: [number, number] | null = world && at > 0 ? [Date.parse(world.worldTime), at] : null;
  const best = rest && stream ? (rest[1] >= stream[1] ? rest : stream) : (rest ?? stream);
  return best ? { worldAt: best[0], wallAt: best[1], rate } : { worldAt: 0, wallAt: 0, rate: 0 };
}

export interface Live {
  status: StreamStatus;
  /** Increases whenever REST data must be re-read (resync, gap). */
  epoch: number;
  clock: WorldClock;
  subscribe: (h: Handler) => () => void;
}

interface WorldContextValue {
  worldId: string;
  world: Resource<World>;
  live: Live;
}

const WorldContext = createContext<WorldContextValue | null>(null);

export function WorldProvider({ worldId, children }: { worldId: string; children: ReactNode }) {
  const world = useResource<World>(`/worlds/${worldId}`, (signal) =>
    api.get("/worlds/{worldId}", { path: { worldId }, signal }),
  );
  const [status, setStatus] = useState<StreamStatus>("connecting");
  const [epoch, setEpoch] = useState(0);
  // world time as last told by the stream (`hello`, `heartbeat`): [world time, wall time]
  const [streamTime, setStreamTime] = useState<[number, number] | null>(null);
  const handlers = useRef(new Set<Handler>());
  const rate = world.data ? clockRate(world.data) : 1;
  const reloadWorld = world.reload;
  const clock = useMemo(() => newestClock(world.data, world.at, streamTime, rate), [world.data, world.at, streamTime, rate]);

  // the stream is opened with the session's cookie: once the session is known, and again whenever
  // it changes (after a logout, without the private messages)
  const { state: session } = useSession();
  const viewer = session.status === "loading" ? undefined : (session.session?.account.id ?? null);

  useEffect(() => {
    if (viewer === undefined) return;
    // the world's status and schedule change with these messages; re-read it, not too often
    const refetch = throttle(reloadWorld, 2000);
    const stop = openWorldStream({
      worldId,
      onStatus: setStatus,
      onGap: () => setEpoch((e) => e + 1),
      // the session ended (logged out elsewhere, expired): drop it and the private data shown
      onUnauthenticated: () => api.reportUnauthenticated(),
      onMessage: (type, data) => {
        if (type === "hello" || type === "heartbeat") {
          const t = Date.parse((data as { worldTime?: string }).worldTime ?? "");
          if (!Number.isNaN(t)) setStreamTime([t, Date.now()]);
        }
        if (type === "resync") setEpoch((e) => e + 1);
        if (type === "world.status" || type === "auction.scheduled" || type === "auction.cleared" || type === "phase") {
          refetch.call();
        }
        handlers.current.forEach((h) => h(type, data));
      },
    });
    return () => {
      stop();
      refetch.cancel();
    };
  }, [worldId, reloadWorld, viewer]);

  useEffect(() => {
    if (epoch > 0) reloadWorld();
  }, [epoch, reloadWorld]);

  const live = useMemo<Live>(
    () => ({
      status,
      epoch,
      clock,
      subscribe: (h) => {
        handlers.current.add(h);
        return () => handlers.current.delete(h);
      },
    }),
    [status, epoch, clock],
  );
  const value = useMemo(() => ({ worldId, world, live }), [worldId, world, live]);
  return <WorldContext.Provider value={value}>{children}</WorldContext.Provider>;
}

export function useWorld(): WorldContextValue {
  const w = useContext(WorldContext);
  if (!w) throw new Error("useWorld outside WorldProvider");
  return w;
}

/** Calls `handler` for every live message of the given types. */
export function useLiveMessages(types: readonly string[], handler: Handler): void {
  const { live } = useWorld();
  const ref = useRef(handler);
  useEffect(() => {
    ref.current = handler;
  });
  const key = types.join(",");
  const subscribe = live.subscribe;
  useEffect(() => {
    const wanted = new Set(key.split(","));
    return subscribe((type, data) => {
      if (wanted.has(type)) ref.current(type, data);
    });
  }, [subscribe, key]);
}

/**
 * Re-loads `reload` after messages of the given types (at most every `ms`) and after every gap,
 * for data that is simpler to re-read than to patch.
 */
export function useLiveReload(types: readonly string[], reload: () => void, ms = 2000): void {
  const { live } = useWorld();
  const t = useMemo(() => throttle(reload, ms), [reload, ms]);
  useEffect(() => () => t.cancel(), [t]);
  useLiveMessages(types, () => t.call());
  const epoch = live.epoch;
  useEffect(() => {
    if (epoch > 0) reload();
  }, [epoch, reload]);
}

/** The world time now, ticking every `ms` of wall time. */
export function useWorldNow(ms = 1000): number {
  const { live } = useWorld();
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), ms);
    return () => clearInterval(id);
  }, [ms]);
  return clockNow(live.clock, now);
}
