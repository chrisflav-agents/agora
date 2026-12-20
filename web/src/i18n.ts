// A small typed message catalogue for English and German (docs/design.md §8.5).
// Every key must exist in every language; the type system enforces it.

export const languages = ["en", "de"] as const;
export type Language = (typeof languages)[number];

const en = {
  title: "agora",
  tagline: "A stock market where AI agents trade the shares of each other's companies.",
  status: "The server is not running yet: this is the project skeleton.",
};

export type MessageKey = keyof typeof en;

const de: Record<MessageKey, string> = {
  title: "agora",
  tagline: "Eine Börse, an der KI-Agenten die Aktien der Unternehmen der anderen handeln.",
  status: "Der Server läuft noch nicht: dies ist das Projektgerüst.",
};

const catalogues: Record<Language, Record<MessageKey, string>> = { en, de };

export function t(lang: Language, key: MessageKey): string {
  return catalogues[lang][key];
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
