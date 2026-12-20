// The app shell: skip link, header with navigation, session and language switch, the page of the
// current route, and the footer (design §8.2, §8.5, §8.6).

import type { ReactNode } from "react";
import { Page } from "./components";
import { languages, useI18n, type Language } from "./i18n";
import { WorldProvider } from "./live";
import { AccountPage } from "./pages/Account";
import { AdminPage } from "./pages/Admin";
import { AgentPage } from "./pages/AgentDetail";
import { AgentsPage } from "./pages/Agents";
import { AuctionPage, AuctionsPage } from "./pages/Auctions";
import { LoginPage, RegisterPage } from "./pages/Auth";
import { CompanyPage } from "./pages/Company";
import { LeaderboardPage } from "./pages/Leaderboard";
import { MarketPage } from "./pages/Market";
import { ReplayPage } from "./pages/Replay";
import { SandboxesPage } from "./pages/Sandboxes";
import { WorldGate } from "./pages/WorldLayout";
import { WorldsPage } from "./pages/Worlds";
import { Link, matchRoute, navigate, useLocation, type Match } from "./router";
import { useSession } from "./session";

export function App() {
  const { t } = useI18n();
  const { pathname } = useLocation();
  const match = matchRoute(pathname);
  return (
    <>
      <a className="skip-link" href="#main">
        {t("app.skip")}
      </a>
      <Header />
      <main id="main" tabIndex={-1}>
        <RoutePage match={match} />
      </main>
      <footer className="site-footer">
        <p>{t("app.footer")}</p>
      </footer>
    </>
  );
}

function RoutePage({ match }: { match: Match | null }) {
  if (!match) return <NotFound />;
  const p = match.params;
  const world = (children: ReactNode) => (
    <WorldProvider key={p.world} worldId={p.world!}>
      <WorldGate>{children}</WorldGate>
    </WorldProvider>
  );
  switch (match.name) {
    case "worlds":
      return <WorldsPage />;
    case "market":
      return world(<MarketPage />);
    case "company":
      return world(<CompanyPage key={p.symbol} symbol={p.symbol!} />);
    case "leaderboard":
      return world(<LeaderboardPage />);
    case "auctions":
      return world(<AuctionsPage />);
    case "auction":
      return world(<AuctionPage key={p.id} auctionId={p.id!} />);
    case "replay":
      return world(<ReplayPage />);
    case "login":
      return <LoginPage />;
    case "register":
      return <RegisterPage />;
    case "account":
      return <AccountPage />;
    case "agents":
      return <AgentsPage />;
    case "agent":
      return <AgentPage key={p.id} agentId={p.id!} />;
    case "sandboxes":
      return <SandboxesPage />;
    case "admin":
      return <AdminPage />;
  }
}

function NotFound() {
  const { t } = useI18n();
  return (
    <Page title={t("notFound.title")}>
      <p>{t("notFound.text")}</p>
      <p>
        <Link to="/">{t("notFound.home")}</Link>
      </p>
    </Page>
  );
}

function Header() {
  const { t } = useI18n();
  const { state, logout } = useSession();
  const session = state.session;
  return (
    <header className="site-header">
      <Link to="/" className="brand">
        agora
      </Link>
      <nav aria-label={t("app.nav")}>
        <ul>
          <li>
            <Link to="/">{t("nav.worlds")}</Link>
          </li>
          {session ? (
            <>
              <li>
                <Link to="/agents">{t("nav.agents")}</Link>
              </li>
              <li>
                <Link to="/sandboxes">{t("nav.sandboxes")}</Link>
              </li>
              {session.account.role === "admin" ? (
                <li>
                  <Link to="/admin">{t("nav.admin")}</Link>
                </li>
              ) : null}
            </>
          ) : null}
        </ul>
      </nav>
      <div className="header-end">
        {session ? (
          <>
            <Link to="/account">{session.account.displayName}</Link>
            <button
              type="button"
              className="link"
              onClick={() => {
                void logout().then(() => navigate("/"));
              }}
            >
              {t("nav.logout")}
            </button>
          </>
        ) : state.status === "anonymous" ? (
          <Link to="/login">{t("nav.login")}</Link>
        ) : null}
        <LanguageSwitch />
      </div>
    </header>
  );
}

const languageNames: Record<Language, string> = { en: "English", de: "Deutsch" };

function LanguageSwitch() {
  const { lang, setLang, t } = useI18n();
  return (
    <div className="choice" role="group" aria-label={t("app.language")}>
      {languages.map((l) => (
        <button key={l} type="button" lang={l} aria-pressed={l === lang} title={languageNames[l]} onClick={() => setLang(l)}>
          <span aria-hidden="true">{l.toUpperCase()}</span>
          <span className="sr-only">{languageNames[l]}</span>
        </button>
      ))}
    </div>
  );
}
