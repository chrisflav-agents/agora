// A small router over the History API (docs/design.md §8.1: no router library). Routes are a
// table of patterns; `Link` and `navigate` push history entries; every route change moves the
// focus to the new page's heading so that keyboard and screen-reader users notice it (§8.6).

import { useSyncExternalStore, type AnchorHTMLAttributes, type MouseEvent, type ReactNode } from "react";

export const routes = {
  worlds: "/",
  market: "/w/:world",
  company: "/w/:world/c/:symbol",
  leaderboard: "/w/:world/leaderboard",
  auctions: "/w/:world/auctions",
  auction: "/w/:world/auctions/:id",
  replay: "/w/:world/replay",
  login: "/login",
  register: "/register",
  account: "/account",
  agents: "/agents",
  agent: "/agents/:id",
  sandboxes: "/sandboxes",
  admin: "/admin",
} as const;

export type RouteName = keyof typeof routes;

export interface Match {
  name: RouteName;
  params: Record<string, string>;
}

/** Matches a path against the route table; `null` for unknown paths and malformed escapes. */
export function matchRoute(pathname: string): Match | null {
  const parts = split(pathname);
  if (!parts) return null;
  for (const [name, pattern] of Object.entries(routes) as [RouteName, string][]) {
    const pat = pattern.split("/").filter(Boolean);
    if (pat.length !== parts.length) continue;
    const params: Record<string, string> = {};
    let ok = true;
    for (let i = 0; i < pat.length && ok; i++) {
      const p = pat[i]!;
      const v = parts[i]!;
      if (p.startsWith(":")) params[p.slice(1)] = v;
      else ok = p === v;
    }
    if (ok) return { name, params };
  }
  return null;
}

function split(pathname: string): string[] | null {
  try {
    return pathname
      .split("/")
      .filter(Boolean)
      .map((s) => decodeURIComponent(s));
  } catch {
    return null;
  }
}

/** Builds the path of a route, e.g. `href("company", { world: "s1", symbol: "ABC" })`. */
export function href(name: RouteName, params: Record<string, string> = {}): string {
  const path = routes[name].replace(/:([a-z]+)/g, (_, k: string) => {
    const v = params[k];
    if (v === undefined) throw new Error(`missing route parameter ${k}`);
    return encodeURIComponent(v);
  });
  return path;
}

/**
 * Whether `returnTo` is a same-origin path the UI may navigate to after login: the rule of design
 * §6.2.2, which the server also enforces for the OIDC login (a `/` not followed by `/` or `\`, no
 * control characters).
 */
export function isSafeReturnTo(returnTo: string | null | undefined): returnTo is string {
  // eslint-disable-next-line no-control-regex
  return typeof returnTo === "string" && returnTo.length <= 512 && /^\/(?![/\\])[^\u0000-\u001f\u007f]*$/.test(returnTo);
}

export function safeReturnTo(returnTo: string | null | undefined): string {
  return isSafeReturnTo(returnTo) ? returnTo : "/";
}

/** The login page that returns to `path` afterwards. */
export function loginHref(path: string): string {
  return isSafeReturnTo(path) && path !== "/" ? `/login?returnTo=${encodeURIComponent(path)}` : "/login";
}

// ---------------------------------------------------------------- location store

const listeners = new Set<() => void>();

function subscribe(l: () => void): () => void {
  listeners.add(l);
  window.addEventListener("popstate", l);
  return () => {
    listeners.delete(l);
    window.removeEventListener("popstate", l);
  };
}

function snapshot(): string {
  return window.location.pathname + window.location.search;
}

/** The current path and query string; re-renders on navigation. */
export function useLocation(): { pathname: string; search: URLSearchParams; full: string } {
  const full = useSyncExternalStore(subscribe, snapshot, () => "/");
  const q = full.indexOf("?");
  return {
    pathname: q < 0 ? full : full.slice(0, q),
    search: new URLSearchParams(q < 0 ? "" : full.slice(q)),
    full,
  };
}

export function navigate(to: string, opts: { replace?: boolean } = {}): void {
  if (opts.replace) window.history.replaceState(null, "", to);
  else window.history.pushState(null, "", to);
  window.scrollTo?.(0, 0);
  listeners.forEach((l) => l());
}

type LinkProps = Omit<AnchorHTMLAttributes<HTMLAnchorElement>, "href"> & { to: string; children: ReactNode };

/** An ordinary link that navigates inside the app on a plain left click. */
export function Link({ to, onClick, children, ...rest }: LinkProps) {
  const handle = (e: MouseEvent<HTMLAnchorElement>) => {
    onClick?.(e);
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    if (rest.target && rest.target !== "_self") return;
    e.preventDefault();
    navigate(to);
  };
  const { pathname } = useLocation();
  const current = pathname === to.split("?")[0] ? "page" : undefined;
  return (
    <a href={to} onClick={handle} aria-current={current} {...rest}>
      {children}
    </a>
  );
}
