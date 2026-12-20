// What the server tells the UI about itself before anyone logs in: the registration mode, whether
// an OIDC provider is configured and whether the debug view is on (design §8.3). `agora serve`
// writes it into the `agora-config` meta tag of index.html; a meta tag rather than an inline
// script keeps the page compatible with a CSP without `'unsafe-inline'`.

export interface ServerConfig {
  registration: "open" | "approval" | "closed";
  oidc: { displayName: string } | null;
  ownerTrading: boolean;
}

export const defaultConfig: ServerConfig = { registration: "approval", oidc: null, ownerTrading: false };

/** Reads the configuration from the meta tag's content; anything malformed gives the defaults. */
export function parseConfig(content: string | null | undefined): ServerConfig {
  if (!content) return defaultConfig;
  let raw: unknown;
  try {
    raw = JSON.parse(content);
  } catch {
    return defaultConfig;
  }
  if (typeof raw !== "object" || raw === null) return defaultConfig;
  const r = raw as Record<string, unknown>;
  const registration =
    r.registration === "open" || r.registration === "approval" || r.registration === "closed"
      ? r.registration
      : defaultConfig.registration;
  const o = r.oidc as Record<string, unknown> | null | undefined;
  const oidc = o && typeof o === "object" && typeof o.displayName === "string" ? { displayName: o.displayName } : null;
  return { registration, oidc, ownerTrading: r.ownerTrading === true };
}

let current: ServerConfig | null = null;

export function serverConfig(): ServerConfig {
  if (!current) {
    const meta = typeof document === "undefined" ? null : document.querySelector('meta[name="agora-config"]');
    current = parseConfig(meta?.getAttribute("content"));
  }
  return current;
}
