// The owner session (docs/design.md §6.2.2): the session cookie is HttpOnly and handled by the
// browser; the UI only keeps the CSRF token from `GET /session` in memory and sends it with every
// write. Nothing about the session is stored in localStorage.

import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { api, ApiError } from "./api/client";
import type { Session } from "./api/types";
import { clearCache } from "./data";

export type SessionState =
  | { status: "loading"; session: null }
  | { status: "anonymous"; session: null }
  | { status: "authenticated"; session: Session };

export interface SessionApi {
  state: SessionState;
  login: (handle: string, password: string) => Promise<void>;
  logout: () => Promise<void>;
  /** Reads the session again (after registering, a password change or an OIDC login). */
  refresh: () => Promise<void>;
}

const SessionContext = createContext<SessionApi | null>(null);

const anonymous: SessionState = { status: "anonymous", session: null };

/** The delay before asking for the session again after a failure that was not 401: 1 s doubling to 30 s. */
export function sessionRetryMs(attempt: number): number {
  return Math.min(30_000, 1000 * 2 ** attempt);
}

export function SessionProvider({ children }: { children: ReactNode }) {
  const [state, setState] = useState<SessionState>({ status: "loading", session: null });
  const account = useRef<string | null>(null);
  const settled = useRef(false);

  const adopt = useCallback((s: Session | null) => {
    const id = s?.account.id ?? null;
    api.setCsrfToken(s?.csrfToken ?? null, id);
    // private data must outlive neither the session nor pass on to another account
    if (!s || (account.current !== null && account.current !== id)) clearCache();
    account.current = id;
    settled.current = true;
    setState(s ? { status: "authenticated", session: s } : anonymous);
  }, []);

  const refresh = useCallback(async () => {
    try {
      adopt((await api.get("/session", {})).data);
    } catch (e) {
      // anything but 401 says nothing about the session
      if (e instanceof ApiError && e.status === 401) adopt(null);
    }
  }, [adopt]);

  useEffect(() => {
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const ask = (attempt: number) => {
      api.get("/session", {}).then(
        (r) => {
          if (!stopped && !settled.current) adopt(r.data);
        },
        (e: unknown) => {
          if (stopped || settled.current) return;
          if (e instanceof ApiError && e.status === 401) adopt(null);
          // 503 or a network failure: the cookie may well be valid, so ask again rather than
          // treating the visitor as logged out (which would send owner pages to the login page)
          else timer = setTimeout(() => ask(attempt + 1), sessionRetryMs(attempt));
        },
      );
    };
    ask(0);
    const offUnauthenticated = api.onUnauthenticated(() => adopt(null));
    const offSession = api.onSession(adopt);
    return () => {
      stopped = true;
      clearTimeout(timer);
      offUnauthenticated();
      offSession();
    };
  }, [adopt]);

  const login = useCallback(
    async (handle: string, password: string) => {
      adopt((await api.post("/auth/login", { body: { handle, password } })).data);
    },
    [adopt],
  );

  const logout = useCallback(async () => {
    try {
      await api.post("/auth/logout", {});
    } finally {
      adopt(null);
    }
  }, [adopt]);

  const value = useMemo(() => ({ state, login, logout, refresh }), [state, login, logout, refresh]);
  return <SessionContext.Provider value={value}>{children}</SessionContext.Provider>;
}

export function useSession(): SessionApi {
  const s = useContext(SessionContext);
  if (!s) throw new Error("useSession outside SessionProvider");
  return s;
}
