// `/account`: display name and e-mail, the password (a change ends the account's other sessions;
// an OIDC-only account sets its first password shortly after an OIDC login), and the linked
// identities, with "link <provider>" (design §6.2.2).

import { useEffect, useState, type ChangeEvent, type FormEvent, type ReactNode } from "react";
import { api } from "../api/client";
import type { Session } from "../api/types";
import { ConfirmButton, Field, FormStatus, Load, Page, Section, useEnum } from "../components";
import { useResource } from "../data";
import { serverConfig } from "../config";
import { useI18n } from "../i18n";
import { loginHref, navigate, useLocation } from "../router";
import { useSession } from "../session";

/** Shows `children` with the session, or sends the browser to the login page and back. */
export function RequireSession({ children }: { children: (s: Session) => ReactNode }) {
  const { state } = useSession();
  const { full } = useLocation();
  const i = useI18n();
  useEffect(() => {
    if (state.status === "anonymous") navigate(loginHref(full), { replace: true });
  }, [state.status, full]);
  if (state.status !== "authenticated") {
    return (
      <p className="muted" role="status">
        {i.t("common.loading")}
      </p>
    );
  }
  return <>{children(state.session)}</>;
}

export function AccountPage() {
  return <RequireSession>{(s) => <Account session={s} />}</RequireSession>;
}

function Account({ session }: { session: Session }) {
  const i = useI18n();
  const e = useEnum();
  const { refresh } = useSession();
  const a = session.account;
  const [profile, setProfile] = useState({ displayName: a.displayName, email: a.email ?? "" });
  const [profileStatus, setProfileStatus] = useState<{ error?: unknown; ok?: string }>({});
  const [pw, setPw] = useState({ current: "", next: "", confirm: "" });
  const [unlink, setUnlink] = useState(false);
  const [pwStatus, setPwStatus] = useState<{ error?: unknown; ok?: string }>({});
  const hasPassword = a.loginMethods.includes("password");
  const oidcName = serverConfig().oidc?.displayName ?? "OIDC";
  const mismatch = pw.confirm !== "" && pw.confirm !== pw.next;

  const saveProfile = async (ev: FormEvent) => {
    ev.preventDefault();
    setProfileStatus({});
    try {
      await api.patch("/account", { body: { displayName: profile.displayName.trim(), email: profile.email.trim() || null } });
      await refresh();
      setProfileStatus({ ok: i.t("common.saved") });
    } catch (err) {
      setProfileStatus({ error: err });
    }
  };
  const savePassword = async (ev: FormEvent) => {
    ev.preventDefault();
    if (mismatch) return;
    setPwStatus({});
    try {
      await api.patch("/account", {
        body: { password: { current: hasPassword ? pw.current : "", new: pw.next, ...(unlink ? { unlinkIdentities: true } : {}) } },
      });
      setPw({ current: "", next: "", confirm: "" });
      setUnlink(false);
      await refresh();
      setPwStatus({ ok: i.t("account.passwordChanged") });
    } catch (err) {
      setPwStatus({ error: err });
    }
  };
  const field = <T extends object>(set: (f: (s: T) => T) => void, k: keyof T) => (ev: ChangeEvent<HTMLInputElement>) =>
    set((s) => ({ ...s, [k]: ev.target.value }));

  return (
    <Page title={i.t("account.title")}>
      <dl className="facts">
        <div>
          <dt>{i.t("account.handle")}</dt>
          <dd>{a.handle}</dd>
        </div>
        <div>
          <dt>{i.t("account.role")}</dt>
          <dd>{e("role", a.role)}</dd>
        </div>
        <div>
          <dt>{i.t("account.status")}</dt>
          <dd>{e("accountStatus", a.status)}</dd>
        </div>
        <div>
          <dt>{i.t("account.created")}</dt>
          <dd>{i.dateTime(a.createdAt)}</dd>
        </div>
        <div>
          <dt>{i.t("account.sessionEnds")}</dt>
          <dd>{i.dateTime(session.expiresAt)}</dd>
        </div>
      </dl>
      <Section title={i.t("account.profile")}>
        <form className="form narrow" onSubmit={(ev) => void saveProfile(ev)}>
          <Field label={i.t("register.displayName")} required maxLength={60} value={profile.displayName} onChange={field(setProfile, "displayName")} />
          <Field label={i.t("register.email")} hint={i.t("register.optional")} type="email" value={profile.email} onChange={field(setProfile, "email")} />
          <FormStatus error={profileStatus.error} success={profileStatus.ok} />
          <button type="submit">{i.t("common.save")}</button>
        </form>
      </Section>
      <Section title={hasPassword ? i.t("account.changePassword") : i.t("account.setPassword")}>
        {!hasPassword ? <p className="muted">{i.t("account.setPasswordNote", { provider: oidcName })}</p> : null}
        <p className="muted">{i.t("account.otherSessions")}</p>
        <form className="form narrow" onSubmit={(ev) => void savePassword(ev)}>
          <input type="text" name="username" autoComplete="username" value={a.handle} readOnly hidden />
          {hasPassword ? (
            <Field
              label={i.t("account.currentPassword")}
              type="password"
              autoComplete="current-password"
              required
              value={pw.current}
              onChange={field(setPw, "current")}
            />
          ) : null}
          <Field
            label={i.t("account.newPassword")}
            hint={i.t("register.passwordHint")}
            type="password"
            autoComplete="new-password"
            required
            minLength={12}
            maxLength={256}
            value={pw.next}
            onChange={field(setPw, "next")}
          />
          <Field
            label={i.t("register.confirm")}
            type="password"
            autoComplete="new-password"
            required
            value={pw.confirm}
            onChange={field(setPw, "confirm")}
            error={mismatch ? i.t("register.mismatch") : undefined}
          />
          {a.loginMethods.includes("oidc") ? (
            <label className="check">
              <input type="checkbox" checked={unlink} onChange={(ev) => setUnlink(ev.target.checked)} />{" "}
              {i.t("account.unlinkAll", { provider: oidcName })}
            </label>
          ) : null}
          <FormStatus error={pwStatus.error} success={pwStatus.ok} />
          <button type="submit" disabled={mismatch}>
            {i.t("common.save")}
          </button>
        </form>
      </Section>
      <Identities session={session} oidcName={oidcName} />
    </Page>
  );
}

/**
 * The linked OIDC identities (design §6.2.2): unlink one, or link the provider's identity. Linking
 * needs proof beyond the session: a login with the provider in the last ten minutes, or the
 * password; the server answers the provider's URL, and the browser goes there.
 */
function Identities({ session, oidcName }: { session: Session; oidcName: string }) {
  const i = useI18n();
  const { refresh } = useSession();
  const ids = useResource("/account/identities", (signal) => api.get("/account/identities", { signal }));
  const [password, setPassword] = useState("");
  const [status, setStatus] = useState<{ error?: unknown; ok?: string }>({});
  const hasPassword = session.account.loginMethods.includes("password");
  const unlink = async (identityId: string) => {
    setStatus({});
    try {
      await api.delete("/account/identities/{identityId}", { path: { identityId } });
      ids.reload();
      await refresh();
      setStatus({ ok: i.t("account.unlinked") });
    } catch (err) {
      setStatus({ error: err });
    }
  };
  const link = async (ev: FormEvent) => {
    ev.preventDefault();
    setStatus({});
    try {
      const r = await api.post("/auth/oidc/link", { body: { returnTo: "/account", ...(password ? { password } : {}) } });
      setPassword("");
      window.location.assign(r.data.location);
    } catch (err) {
      setStatus({ error: err });
    }
  };
  return (
    <Section title={i.t("account.identities")}>
      <p>{hasPassword ? i.t("account.methodPassword") : i.t("account.noPassword")}</p>
      <Load r={ids}>
        {(d) =>
          d.items.length === 0 ? (
            <p className="muted">{i.t("account.noIdentities", { provider: oidcName })}</p>
          ) : (
            <ul className="plain">
              {d.items.map((x) => (
                <li key={x.id}>
                  {i.t("account.identity", { provider: oidcName })} <code>{x.subject}</code>{" "}
                  <span className="muted">({x.issuer})</span>{" "}
                  <ConfirmButton label={i.t("account.unlink")} question={i.t("account.unlinkQuestion")} onConfirm={() => unlink(x.id)} />
                </li>
              ))}
            </ul>
          )
        }
      </Load>
      <FormStatus error={status.error} success={status.ok} />
      {session.oidcAvailable ? (
        <form className="form narrow" onSubmit={(ev) => void link(ev)}>
          <h3>{i.t("account.link", { provider: oidcName })}</h3>
          <p className="muted">{i.t("account.linkNote", { provider: oidcName })}</p>
          {hasPassword ? (
            <Field label={i.t("account.currentPassword")} type="password" autoComplete="current-password" value={password} onChange={(ev) => setPassword(ev.target.value)} />
          ) : null}
          <button type="submit">{i.t("account.linkSubmit", { provider: oidcName })}</button>
        </form>
      ) : null}
    </Section>
  );
}
