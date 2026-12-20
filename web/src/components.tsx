// Small building blocks shared by the pages. Accessibility (docs/design.md §8.6): every page has
// one `h1` that receives the focus after navigation, errors are alerts, form fields have labels
// and descriptions, and up/down is shown by sign and arrow, never by colour alone.

import {
  useEffect,
  useId,
  useRef,
  useState,
  type InputHTMLAttributes,
  type ReactNode,
  type SelectHTMLAttributes,
  type TextareaHTMLAttributes,
} from "react";
import { arrow, direction } from "./format";
import { hasMessage, useI18n, type MessageKey } from "./i18n";

let firstPage = true;

/** A page: sets the document title and moves the focus to the heading on navigation. */
export function Page({ title, children, actions }: { title: string; children: ReactNode; actions?: ReactNode }) {
  const h1 = useRef<HTMLHeadingElement>(null);
  useEffect(() => {
    document.title = `${title} · agora`;
  }, [title]);
  useEffect(() => {
    // not on the first page of a visit: the browser starts at the top of the document anyway
    if (firstPage) firstPage = false;
    else h1.current?.focus();
  }, []);
  return (
    <>
      <div className="page-head">
        <h1 ref={h1} tabIndex={-1}>
          {title}
        </h1>
        {actions ? <div className="page-actions">{actions}</div> : null}
      </div>
      {children}
    </>
  );
}

export function Section({ title, children, id }: { title: string; children: ReactNode; id?: string }) {
  const genId = useId();
  const headingId = id ?? genId;
  return (
    <section aria-labelledby={headingId} className="section">
      <h2 id={headingId}>{title}</h2>
      {children}
    </section>
  );
}

export function Loading() {
  const { t } = useI18n();
  return (
    <p className="muted" role="status">
      {t("common.loading")}
    </p>
  );
}

export function ErrorBox({ error, retry }: { error: unknown; retry?: () => void }) {
  const i = useI18n();
  return (
    <div className="error" role="alert">
      <p>{i.error(error)}</p>
      {retry ? (
        <button type="button" onClick={retry}>
          {i.t("common.retry")}
        </button>
      ) : null}
    </div>
  );
}

/** Shows loading and error states of a resource, then its content. */
export function Load<T>({
  r,
  children,
}: {
  r: { data: T | undefined; error: unknown; reload: () => void };
  children: (data: T) => ReactNode;
}) {
  if (r.data !== undefined) return <>{children(r.data)}</>;
  if (r.error !== undefined) return <ErrorBox error={r.error} retry={r.reload} />;
  return <Loading />;
}

/** A signed change in bps with arrow and sign (§8.6). */
export function Change({ bps }: { bps: number | null | undefined }) {
  const i = useI18n();
  if (bps === null || bps === undefined) return <span className="muted">–</span>;
  const dir = direction(bps);
  return (
    <span className={`change ${dir}`}>
      <span aria-hidden="true">{arrow(bps)} </span>
      {i.bps(bps, true)}
    </span>
  );
}

export function Score({ score }: { score: number }) {
  const i = useI18n();
  const dir = direction(score - 10_000);
  return (
    <span className={`change ${dir}`}>
      <span aria-hidden="true">{arrow(score - 10_000)} </span>
      {i.score(score)}
    </span>
  );
}

export function Field({
  label,
  hint,
  error,
  ...input
}: InputHTMLAttributes<HTMLInputElement> & { label: string; hint?: string | undefined; error?: string | undefined }) {
  const id = useId();
  const hintId = `${id}-hint`;
  const errorId = `${id}-error`;
  const described = [hint ? hintId : null, error ? errorId : null].filter(Boolean).join(" ") || undefined;
  return (
    <div className="field">
      <label htmlFor={id}>{label}</label>
      <input id={id} aria-describedby={described} aria-invalid={error ? true : undefined} {...input} />
      {hint ? (
        <p id={hintId} className="hint">
          {hint}
        </p>
      ) : null}
      {error ? (
        <p id={errorId} className="field-error">
          {error}
        </p>
      ) : null}
    </div>
  );
}

export function TextArea({ label, ...rest }: TextareaHTMLAttributes<HTMLTextAreaElement> & { label: string }) {
  const id = useId();
  return (
    <div className="field">
      <label htmlFor={id}>{label}</label>
      <textarea id={id} {...rest} />
    </div>
  );
}

export function Select({
  label,
  options,
  ...rest
}: SelectHTMLAttributes<HTMLSelectElement> & { label: string; options: readonly (readonly [string, string])[] }) {
  const id = useId();
  return (
    <div className="field">
      <label htmlFor={id}>{label}</label>
      <select id={id} {...rest}>
        {options.map(([v, text]) => (
          <option key={v} value={v}>
            {text}
          </option>
        ))}
      </select>
    </div>
  );
}

/** A status line for the result of a form; polite, so screen readers announce it. */
export function FormStatus({ error, success }: { error?: unknown; success?: string | null | undefined }) {
  const i = useI18n();
  if (error !== undefined && error !== null) {
    return (
      <p className="field-error" role="alert">
        {i.error(error)}
      </p>
    );
  }
  return (
    <p className="success" role="status">
      {success ?? ""}
    </p>
  );
}

/** A button that asks for confirmation inline before running `action`. */
export function ConfirmButton({
  label,
  question,
  onConfirm,
  danger = true,
}: {
  label: string;
  question: string;
  onConfirm: () => void | Promise<void>;
  danger?: boolean;
}) {
  const { t } = useI18n();
  const [asking, setAsking] = useState(false);
  const yes = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    if (asking) yes.current?.focus();
  }, [asking]);
  if (!asking) {
    return (
      <button type="button" className={danger ? "danger" : undefined} onClick={() => setAsking(true)}>
        {label}
      </button>
    );
  }
  return (
    <span className="confirm" role="group" aria-label={question}>
      <span>{question}</span>{" "}
      <button
        ref={yes}
        type="button"
        className={danger ? "danger" : undefined}
        onClick={() => {
          setAsking(false);
          void onConfirm();
        }}
      >
        {t("common.yes")}
      </button>{" "}
      <button type="button" onClick={() => setAsking(false)}>
        {t("common.cancel")}
      </button>
    </span>
  );
}

export function CopyButton({ text }: { text: string }) {
  const { t } = useI18n();
  const [copied, setCopied] = useState(false);
  return (
    <>
      <button
        type="button"
        onClick={() => {
          void navigator.clipboard?.writeText(text).then(() => setCopied(true));
        }}
      >
        {t("common.copy")}
      </button>
      <span role="status" className="success">
        {copied ? t("common.copied") : ""}
      </span>
    </>
  );
}

/** Buttons that pick one of several values (e.g. a chart interval); `aria-pressed` marks the choice. */
export function Choice<V extends string>({
  label,
  value,
  options,
  onChange,
}: {
  label: string;
  value: V;
  options: readonly (readonly [V, string])[];
  onChange: (v: V) => void;
}) {
  return (
    <div className="choice" role="group" aria-label={label}>
      {options.map(([v, text]) => (
        <button key={v} type="button" aria-pressed={v === value} onClick={() => onChange(v)}>
          {text}
        </button>
      ))}
    </div>
  );
}

export function Badge({ kind, children }: { kind?: "warn" | "info" | "muted"; children: ReactNode }) {
  return <span className={`badge ${kind ?? "info"}`}>{children}</span>;
}

/** A translated enum value, e.g. a phase or a status; unknown values (extensible enums) as they are. */
export function useEnum(): (prefix: string, value: string | null | undefined) => string {
  const { t } = useI18n();
  return (prefix, value) => {
    if (value === null || value === undefined) return "–";
    const key = `${prefix}.${value}`;
    return hasKey(key) ? t(key) : value;
  };
}

function hasKey(k: string): k is MessageKey {
  return hasMessage(k);
}

/** "Load more" for cursor-paginated lists. */
export function MoreButton({ onClick, busy }: { onClick: () => void; busy: boolean }) {
  const { t } = useI18n();
  return (
    <button type="button" onClick={onClick} disabled={busy}>
      {busy ? t("common.loading") : t("common.more")}
    </button>
  );
}
