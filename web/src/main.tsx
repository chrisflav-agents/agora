import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import { I18nProvider, initialLanguage } from "./i18n";
import { SessionProvider } from "./session";
import "./styles.css";

const root = document.getElementById("root");
if (!root) throw new Error("missing #root element");

const lang = initialLanguage();
document.documentElement.lang = lang;

createRoot(root).render(
  <StrictMode>
    <I18nProvider initial={lang}>
      <SessionProvider>
        <App />
      </SessionProvider>
    </I18nProvider>
  </StrictMode>,
);
