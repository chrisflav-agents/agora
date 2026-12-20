import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import { detectLanguage } from "./i18n";

const root = document.getElementById("root");
if (!root) throw new Error("missing #root element");

const lang = detectLanguage(navigator.languages);
document.documentElement.lang = lang;

createRoot(root).render(
  <StrictMode>
    <App lang={lang} />
  </StrictMode>,
);
