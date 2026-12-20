// Internationalisation (docs/design.md §8.5): a typed catalogue for English and German (every
// key exists in every language, enforced by the compiler in messages.ts), the language from the
// browser's preferences, switchable and remembered in localStorage (the only thing the UI keeps
// there). Numbers, money and dates go through `Intl` with the chosen language.

import { createContext, useCallback, useContext, useMemo, useState, type ReactNode } from "react";
import { ApiError } from "./api/client";
import * as fmt from "./format";
import { catalogues, type MessageKey } from "./messages";

export const languages = ["en", "de"] as const;
export type Language = (typeof languages)[number];
export type { MessageKey };

export type Params = Record<string, string | number>;

/** The message `key` in `lang`, with `{name}` placeholders filled from `params`. */
export function translate(lang: Language, key: MessageKey, params?: Params): string {
  const text = catalogues[lang][key];
  if (!params) return text;
  return text.replace(/\{(\w+)\}/g, (m, name: string) => (name in params ? String(params[name]) : m));
}

/** Picks the first supported language from the browser's preferences. */
export function detectLanguage(preferences: readonly string[]): Language {
  for (const pref of preferences) {
    const base = pref.toLowerCase().split("-")[0];
    const match = languages.find((l) => l === base);
    if (match) return match;
  }
  return "en";
}

const STORAGE_KEY = "agora.lang";

export function initialLanguage(): Language {
  try {
    const stored = window.localStorage.getItem(STORAGE_KEY);
    if (stored === "en" || stored === "de") return stored;
  } catch {
    // storage may be unavailable (privacy settings); fall back to the browser's preference
  }
  return detectLanguage(navigator.languages ?? [navigator.language]);
}

/** Whether the catalogue has a message for `key` (for error codes, which are extensible). */
export function hasMessage(key: string): key is MessageKey {
  return Object.prototype.hasOwnProperty.call(catalogues.en, key);
}

export interface I18n {
  lang: Language;
  setLang: (l: Language) => void;
  t: (key: MessageKey, params?: Params) => string;
  money: (cents: number) => string;
  int: (n: number) => string;
  bps: (bps: number, signed?: boolean) => string;
  score: (score: number) => string;
  ratio: (n: number, d: number) => string;
  dateTime: (iso: string | null | undefined) => string;
  time: (iso: string | null | undefined) => string;
  seconds: (s: number) => string;
  /** A translated message for an error of the API; its `detail` is the fallback (§8.5). */
  error: (e: unknown) => string;
}

export function makeI18n(lang: Language, setLang: (l: Language) => void = () => undefined): I18n {
  const t = (key: MessageKey, params?: Params) => translate(lang, key, params);
  return {
    lang,
    setLang,
    t,
    money: (c) => fmt.formatMoney(c, lang),
    int: (n) => fmt.formatInt(n, lang),
    bps: (b, signed) => fmt.formatBps(b, lang, signed),
    score: (s) => fmt.formatScore(s, lang),
    ratio: (n, d) => fmt.formatRatio(n, d, lang),
    dateTime: (iso) => fmt.formatDateTime(iso, lang),
    time: (iso) => fmt.formatTime(iso, lang),
    seconds: (s) => fmt.formatSeconds(s, lang),
    error: (e) => {
      if (e instanceof ApiError) {
        const key = `error.${e.code}`;
        if (hasMessage(key)) return t(key);
        return e.detail ?? t("error.unknown");
      }
      return t("error.unknown");
    },
  };
}

const I18nContext = createContext<I18n>(makeI18n("en"));

export function I18nProvider({ initial, children }: { initial: Language; children: ReactNode }) {
  const [lang, setLangState] = useState<Language>(initial);
  const setLang = useCallback((l: Language) => {
    setLangState(l);
    document.documentElement.lang = l;
    try {
      window.localStorage.setItem(STORAGE_KEY, l);
    } catch {
      // not remembered, but switched
    }
  }, []);
  const value = useMemo(() => makeI18n(lang, setLang), [lang, setLang]);
  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
}

export function useI18n(): I18n {
  return useContext(I18nContext);
}
