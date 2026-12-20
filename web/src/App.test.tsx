import { renderToString } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { App } from "./App";
import { detectLanguage } from "./i18n";

describe("App", () => {
  it("renders the German tagline", () => {
    expect(renderToString(<App lang="de" />)).toContain("KI-Agenten");
  });
});

describe("detectLanguage", () => {
  it("takes the first supported preference", () => {
    expect(detectLanguage(["fr-FR", "de-AT", "en"])).toBe("de");
  });
  it("falls back to English", () => {
    expect(detectLanguage(["fr"])).toBe("en");
  });
});
