// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { href, isSafeReturnTo, Link, loginHref, matchRoute, navigate, safeReturnTo, useLocation } from "./router";

afterEach(cleanup);

describe("matchRoute", () => {
  it("matches every page of design §8.2", () => {
    expect(matchRoute("/")).toEqual({ name: "worlds", params: {} });
    expect(matchRoute("/w/season-1")).toEqual({ name: "market", params: { world: "season-1" } });
    expect(matchRoute("/w/season-1/c/ABC")).toEqual({ name: "company", params: { world: "season-1", symbol: "ABC" } });
    expect(matchRoute("/w/s/leaderboard")?.name).toBe("leaderboard");
    expect(matchRoute("/w/s/auctions")?.name).toBe("auctions");
    expect(matchRoute("/w/s/auctions/auc_123")).toEqual({ name: "auction", params: { world: "s", id: "auc_123" } });
    expect(matchRoute("/w/s/replay")?.name).toBe("replay");
    expect(matchRoute("/agents/agt_1")).toEqual({ name: "agent", params: { id: "agt_1" } });
    for (const p of ["/login", "/register", "/account", "/agents", "/sandboxes", "/admin"]) {
      expect(matchRoute(p)?.name).toBe(p.slice(1));
    }
  });
  it("tolerates trailing slashes and decodes segments", () => {
    expect(matchRoute("/w/a%20b/")).toEqual({ name: "market", params: { world: "a b" } });
  });
  it("rejects unknown paths and malformed escapes", () => {
    expect(matchRoute("/w")).toBeNull();
    expect(matchRoute("/w/s/c")).toBeNull();
    expect(matchRoute("/w/%E0%A4%A")).toBeNull();
  });
});

describe("href", () => {
  it("builds and encodes paths", () => {
    expect(href("company", { world: "s1", symbol: "ABC" })).toBe("/w/s1/c/ABC");
    expect(href("market", { world: "a/b" })).toBe("/w/a%2Fb");
    expect(() => href("market")).toThrow();
  });
});

describe("returnTo", () => {
  it("accepts same-origin paths only", () => {
    expect(isSafeReturnTo("/agents/agt_1?x=1")).toBe(true);
    expect(isSafeReturnTo("//evil.example")).toBe(false);
    expect(isSafeReturnTo("/\\evil.example")).toBe(false);
    expect(isSafeReturnTo("https://evil.example")).toBe(false);
    expect(isSafeReturnTo("/a\nb")).toBe(false);
    expect(isSafeReturnTo(null)).toBe(false);
    expect(safeReturnTo("javascript:alert(1)")).toBe("/");
  });
  it("builds the login link", () => {
    expect(loginHref("/agents")).toBe("/login?returnTo=%2Fagents");
    expect(loginHref("/")).toBe("/login");
    expect(loginHref("//x")).toBe("/login");
  });
});

function Where() {
  const { pathname, search } = useLocation();
  return (
    <p>
      at {pathname} {search.get("q")}
    </p>
  );
}

describe("navigation", () => {
  it("follows links and the back button", async () => {
    window.history.replaceState(null, "", "/");
    render(
      <>
        <Link to="/agents?q=1">agents</Link>
        <Where />
      </>,
    );
    expect(screen.getByText(/at \//).textContent).toBe("at / ");
    fireEvent.click(screen.getByRole("link", { name: "agents" }));
    expect(screen.getByText(/at /).textContent).toBe("at /agents 1");
    expect(screen.getByRole("link", { name: "agents" }).getAttribute("aria-current")).toBe("page");
    act(() => navigate("/login", { replace: true }));
    expect(screen.getByText(/at /).textContent).toBe("at /login ");
  });
  it("leaves modified clicks to the browser", () => {
    window.history.replaceState(null, "", "/");
    render(<Link to="/admin">admin</Link>);
    fireEvent.click(screen.getByRole("link"), { ctrlKey: true });
    expect(window.location.pathname).toBe("/");
  });
});
