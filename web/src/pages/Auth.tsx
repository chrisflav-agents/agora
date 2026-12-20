// `/login` and `/register` (design §8.2, §6.2.2): password login, "log in with <provider>"
// (OIDC, a plain navigation to the server, which redirects back to `returnTo`), and registration
// when the server allows it. `returnTo` is checked like the server checks it, so a crafted link
// cannot send the browser elsewhere after login.

import { useEffect, useState, type ChangeEvent, type FormEvent } from "react";
import { api, API_BASE, ApiError } from "../api/client";
import { Field, FormStatus, Page } from "../components";
import { serverConfig } from "../config";
import { hasMessage, useI18n } from "../i18n";
import { navigate, safeReturnTo, useLocation, Link } from "../router";
import { useSession } from "../session";

/** The URL that starts the OIDC login (or, with `link`, links the identity to the session's account). */
export function oidcLoginUrl(returnTo: string, link?: { csrf: string }): string {
  const q = new URLSearchParams({ returnTo: safeReturnTo(returnTo) });
  if (link) {
    q.set("link", "true");
    q.set("csrf", link.csrf);
  }
  return `${API_BASE}/auth/oidc/login?${q.toString()}`;
}

export function LoginPage() {
  const i = useI18n();
  const { state, login } = useSession();
  const { search } = useLocation();
  const returnTo = safeReturnTo(search.get("returnTo"));
  const oidcError = search.get("error");
  const config = serverConfig();
  const [handle, setHandle] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<unknown>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (state.status === "authenticated") navigate(returnTo, { replace: true });
  }, [state.status, returnTo]);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    setError(null);
    try {
      await login(handle.trim(), password);
      setPassword("");
    } catch (err) {
      setError(err instanceof ApiError && err.status === 401 ? new ApiError(401, "login_failed") : err);
    } finally {
      setBusy(false);
    }
  };

  const oidcKey = oidcError ? `oidcError.${oidcError}` : null;
  return (
    <Page title={i.t("login.title")}>
      {oidcKey ? (
        <p className="error" role="alert">
          {hasMessage(oidcKey) ? i.t(oidcKey) : i.t("oidcError.oidc_failed")}
        </p>
      ) : null}
      <form className="form narrow" onSubmit={(e) => void submit(e)} noValidate>
        <Field label={i.t("login.handle")} name="username" autoComplete="username" required value={handle} onChange={(e) => setHandle(e.target.value)} />
        <Field
          label={i.t("login.password")}
          name="password"
          type="password"
          autoComplete="current-password"
          required
          value={password}
          onChange={(e) => setPassword(e.target.value)}
        />
        <FormStatus error={error} />
        <button type="submit" className="primary" disabled={busy || !handle || !password}>
          {busy ? i.t("common.busy") : i.t("login.submit")}
        </button>
      </form>
      {config.oidc ? (
        <p>
          <a className="button" href={oidcLoginUrl(returnTo)}>
            {i.t("login.oidc", { provider: config.oidc.displayName })}
          </a>
        </p>
      ) : null}
      {config.registration !== "closed" ? (
        <p>
          {i.t("login.noAccount")} <Link to="/register">{i.t("login.register")}</Link>
        </p>
      ) : null}
    </Page>
  );
}

export function RegisterPage() {
  const i = useI18n();
  const { refresh } = useSession();
  const config = serverConfig();
  const [form, setForm] = useState({ handle: "", displayName: "", email: "", password: "", confirm: "" });
  const [error, setError] = useState<unknown>(null);
  const [done, setDone] = useState<"pending" | null>(null);
  const [busy, setBusy] = useState(false);
  const set = (k: keyof typeof form) => (e: ChangeEvent<HTMLInputElement>) => setForm({ ...form, [k]: e.target.value });
  const mismatch = form.confirm !== "" && form.confirm !== form.password;

  if (config.registration === "closed") {
    return (
      <Page title={i.t("register.title")}>
        <p>{i.t("register.closed")}</p>
      </Page>
    );
  }

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (mismatch) return;
    setBusy(true);
    setError(null);
    try {
      const r = await api.post("/auth/register", {
        body: {
          handle: form.handle.trim(),
          displayName: form.displayName.trim(),
          password: form.password,
          ...(form.email.trim() ? { email: form.email.trim() } : {}),
        },
      });
      if (r.data.status === "pending") setDone("pending");
      else {
        await refresh();
        navigate("/agents");
      }
    } catch (err) {
      setError(err);
    } finally {
      setBusy(false);
    }
  };

  return (
    <Page title={i.t("register.title")}>
      {done === "pending" ? (
        <p role="status" className="success">
          {i.t("register.pending")}
        </p>
      ) : (
        <form className="form narrow" onSubmit={(e) => void submit(e)}>
          {config.registration === "approval" ? <p className="muted">{i.t("register.approvalNote")}</p> : null}
          <Field
            label={i.t("register.handle")}
            hint={i.t("register.handleHint")}
            autoComplete="username"
            required
            pattern="[a-z0-9_\-]{3,32}"
            value={form.handle}
            onChange={set("handle")}
          />
          <Field label={i.t("register.displayName")} autoComplete="name" required maxLength={60} value={form.displayName} onChange={set("displayName")} />
          <Field label={i.t("register.email")} hint={i.t("register.optional")} type="email" autoComplete="email" value={form.email} onChange={set("email")} />
          <Field
            label={i.t("register.password")}
            hint={i.t("register.passwordHint")}
            type="password"
            autoComplete="new-password"
            required
            minLength={12}
            maxLength={256}
            value={form.password}
            onChange={set("password")}
          />
          <Field
            label={i.t("register.confirm")}
            type="password"
            autoComplete="new-password"
            required
            value={form.confirm}
            onChange={set("confirm")}
            error={mismatch ? i.t("register.mismatch") : undefined}
          />
          <FormStatus error={error} />
          <button type="submit" className="primary" disabled={busy || mismatch}>
            {busy ? i.t("common.busy") : i.t("register.submit")}
          </button>
        </form>
      )}
    </Page>
  );
}
