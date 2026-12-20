// Loading REST data (docs/design.md §8.4): a small cache keyed by URL that remembers the
// `Agora-World-Seq` of each answer, so a slower, older answer never replaces a newer one, and a
// page shown again starts from what it showed before while it refreshes.

import { useCallback, useEffect, useRef, useState } from "react";
import type { ApiResult } from "./api/client";

interface Entry {
  data: unknown;
  seq: number | null;
}

const cache = new Map<string, Entry>();
const MAX_ENTRIES = 200;

/** Whether an answer at `next` may replace one at `prev` (unknown sequence numbers always may). */
export function isNewer(prev: number | null, next: number | null): boolean {
  return prev === null || next === null || next >= prev;
}

export function remember(key: string, data: unknown, seq: number | null): boolean {
  const prev = cache.get(key);
  if (prev && !isNewer(prev.seq, seq)) return false;
  cache.delete(key);
  cache.set(key, { data, seq });
  if (cache.size > MAX_ENTRIES) cache.delete(cache.keys().next().value as string);
  return true;
}

export function cached<T>(key: string): T | undefined {
  return cache.get(key)?.data as T | undefined;
}

/** Forgets everything (on logout: private data must not outlive the session). */
export function clearCache(): void {
  cache.clear();
}

export interface Resource<T> {
  data: T | undefined;
  /** When (wall time, ms) the current data arrived; 0 for data from the cache. */
  at: number;
  error: unknown;
  loading: boolean;
  /** Loads again (keeps showing the current data meanwhile). */
  reload: () => void;
  /** Replaces the data locally, e.g. after a live update or a successful write. */
  mutate: (f: (prev: T | undefined) => T | undefined) => void;
}

/**
 * Loads `key` with `load` and re-loads when the key changes. `key = null` loads nothing (a
 * prerequisite is missing).
 */
export function useResource<T>(key: string | null, load: (signal: AbortSignal) => Promise<ApiResult<T>>): Resource<T> {
  const [state, setState] = useState<{ key: string | null; data: T | undefined; at: number; error: unknown; loading: boolean }>(() => ({
    key,
    data: key ? cached<T>(key) : undefined,
    at: 0,
    error: undefined,
    loading: key !== null,
  }));
  const [nonce, setNonce] = useState(0);
  const loadRef = useRef(load);
  useEffect(() => {
    loadRef.current = load;
  });

  // a new key starts from what the cache knows about it
  if (state.key !== key) {
    setState({ key, data: key ? cached<T>(key) : undefined, at: 0, error: undefined, loading: key !== null });
  }

  useEffect(() => {
    if (key === null) return;
    const ctl = new AbortController();
    loadRef.current(ctl.signal).then(
      (r) => {
        if (ctl.signal.aborted) return;
        remember(key, r.data, r.seq);
        setState({ key, data: cached<T>(key), at: Date.now(), error: undefined, loading: false });
      },
      (e: unknown) => {
        if (ctl.signal.aborted) return;
        setState((s) => ({ ...s, error: e, loading: false }));
      },
    );
    return () => ctl.abort();
  }, [key, nonce]);

  const reload = useCallback(() => {
    setState((s) => (s.loading ? s : { ...s, loading: true }));
    setNonce((n) => n + 1);
  }, []);
  const mutate = useCallback(
    (f: (prev: T | undefined) => T | undefined) =>
      setState((s) => {
        const data = f(s.data);
        if (s.key) remember(s.key, data, null);
        return { ...s, data, at: Date.now() };
      }),
    [],
  );
  return { data: state.data, at: state.at, error: state.error, loading: state.loading, reload, mutate };
}

/** Calls `f` at most once per `ms`; a call within the interval runs at its end. */
export function throttle(f: () => void, ms: number, now: () => number = Date.now): { call: () => void; cancel: () => void } {
  let last = -Infinity;
  let timer: ReturnType<typeof setTimeout> | undefined;
  return {
    call: () => {
      const wait = last + ms - now();
      if (wait <= 0) {
        last = now();
        f();
      } else if (timer === undefined) {
        timer = setTimeout(() => {
          timer = undefined;
          last = now();
          f();
        }, wait);
      }
    },
    cancel: () => {
      clearTimeout(timer);
      timer = undefined;
    },
  };
}
