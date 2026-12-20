// The owner session (docs/design.md §6.2.2): the session cookie is HttpOnly and handled by the
// browser; the UI only keeps the CSRF token from `GET /session` in memory and sends it with every
// write. Nothing about the session is stored in localStorage.

import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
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

export function SessionProvider({ children }: { children: ReactNode }) {
  const [state, setState] = useState<SessionState>({ status: "loading", session: null });

  const adopt = useCallback((s: Session | null) => {
    api.setCsrfToken(s?.csrfToken ?? null);
    if (!s) clearCache();
    setState(s ? { status: "authenticated", session: s } : anonymous);
  }, []);

  const refresh = useCallback(async () => {
    try {
      adopt((await api.get("/session", {})).data);
    } catch (e) {
      if (e instanceof ApiError && e.status === 401) adopt(null);
      else setState((s) => (s.status === "loading" ? anonymous : s));
    }
  }, [adopt]);

  useEffect(() => {
    api.get("/session", {}).then(
      (r) => adopt(r.data),
      // 401: no session; any other failure: treat the visitor as anonymous until a page asks again
      () => adopt(null),
    );
    return api.onUnauthenticated(() => adopt(null));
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
