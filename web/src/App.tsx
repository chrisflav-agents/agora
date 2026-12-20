import { t, type Language } from "./i18n";

export function App({ lang }: { lang: Language }) {
  return (
    <main>
      <h1>{t(lang, "title")}</h1>
      <p>{t(lang, "tagline")}</p>
      <p role="status">{t(lang, "status")}</p>
    </main>
  );
}
