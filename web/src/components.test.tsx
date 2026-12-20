// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import type { ReactNode } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { App } from "./App";
import type { Auction } from "./api/types";
import { CandleChart } from "./charts/CandleChart";
import { Change, ConfirmButton, Field } from "./components";
import { AuctionCountdown } from "./countdown";
import { I18nProvider, type Language } from "./i18n";
import { AuctionCurves } from "./charts/AuctionCurves";
import { SessionProvider } from "./session";

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

const withLang = (lang: Language, children: ReactNode) => <I18nProvider initial={lang}>{children}</I18nProvider>;

describe("Change", () => {
  it("shows direction by arrow and sign, not colour alone", () => {
    render(withLang("en", <Change bps={-125} />));
    expect(screen.getByText(/-1\.25\s%/)).toBeTruthy();
    expect(screen.getByText("▼", { exact: false }).getAttribute("aria-hidden")).toBe("true");
  });
});

describe("Field", () => {
  it("labels the input and describes it by hint and error", () => {
    render(<Field label="Handle" hint="3–32 characters" error="taken" value="" onChange={() => undefined} />);
    const input = screen.getByLabelText("Handle");
    expect(input.getAttribute("aria-invalid")).toBe("true");
    const ids = input.getAttribute("aria-describedby")!.split(" ");
    expect(ids.map((id) => document.getElementById(id)?.textContent)).toEqual(["3–32 characters", "taken"]);
  });
});

describe("ConfirmButton", () => {
  it("asks before acting and moves the focus to the confirmation", () => {
    const done = vi.fn();
    render(withLang("de", <ConfirmButton label="Widerrufen" question="Wirklich?" onConfirm={done} />));
    fireEvent.click(screen.getByRole("button", { name: "Widerrufen" }));
    expect(done).not.toHaveBeenCalled();
    const yes = screen.getByRole("button", { name: "Ja" });
    expect(document.activeElement).toBe(yes);
    fireEvent.click(yes);
    expect(done).toHaveBeenCalledOnce();
  });
});

describe("AuctionCountdown", () => {
  it("counts down in wall time for a scaled clock and announces coarsely", () => {
    vi.useFakeTimers();
    vi.setSystemTime(0);
    const next = { kind: "call" as const, scheduledAt: new Date(144 * 120_000).toISOString(), randomEndSeconds: 30, cancelLockAt: null };
    render(withLang("en", <AuctionCountdown next={next} clock={{ worldAt: 0, wallAt: 0, rate: 144 }} />));
    expect(screen.getByText("2:00")).toBeTruthy();
    expect(screen.getByRole("status").textContent).toBe("Next call auction in about 2 minutes");
    act(() => vi.advanceTimersByTime(61_000));
    expect(screen.getByText("0:59")).toBeTruthy();
    act(() => vi.advanceTimersByTime(60_000));
    expect(screen.getAllByText("clearing any moment")).toHaveLength(2);
    vi.useRealTimers();
  });
});

describe("charts", () => {
  it("offer a summary and the data as a table", () => {
    const candles = [
      { start: "2027-01-04T10:00:00.000Z", open: 1000, high: 1050, low: 990, close: 1040, volume: 30 },
      { start: "2027-01-04T11:00:00.000Z", open: 1040, high: 1045, low: 1000, close: 1010, volume: 12 },
    ];
    render(withLang("en", <CandleChart candles={candles} intervalMs={3_600_000} markPrice={1010} bvpsCents={980} />));
    expect(screen.getByText(/2 candles from/).textContent).toContain("A$10.00");
    // the arrow keys move through the candles
    fireEvent.keyDown(screen.getByRole("img", { name: "Price chart" }), { key: "ArrowLeft" });
    expect(screen.getByText(/Close A\$10\.40/)).toBeTruthy();
    expect(screen.queryByRole("table")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Show data as table" }));
    expect(screen.getAllByRole("row")).toHaveLength(3);
  });
  it("mark the chosen price of an auction", () => {
    const inst: Auction["instruments"][number] = {
      symbol: "ABC",
      refPrice: 1000,
      bandLow: 900,
      bandHigh: 1100,
      price: 1001,
      volume: 300,
      decidedBy: "referencePrice",
      curve: [
        { price: 1000, demand: 600, supply: 300 },
        { price: 1001, demand: 300, supply: 300 },
      ],
      buyLevels: [],
      sellLevels: [],
    };
    render(withLang("de", <AuctionCurves instrument={inst} />));
    fireEvent.click(screen.getByRole("button", { name: "Daten als Tabelle zeigen" }));
    expect(screen.getByText(/^10,01\sA\$ \(gewählt\)$/)).toBeTruthy();
  });
});

describe("App", () => {
  function stubFetch(routes: Record<string, unknown>) {
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) => {
        const path = url.split("?")[0]!;
        if (path in routes) return new Response(JSON.stringify(routes[path]), { status: 200, headers: { "Content-Type": "application/json" } });
        return new Response(JSON.stringify({ code: path === "/api/v1/session" ? "unauthenticated" : "not_found" }), {
          status: path === "/api/v1/session" ? 401 : 404,
        });
      }),
    );
  }

  it("lists the worlds in German", async () => {
    window.history.replaceState(null, "", "/");
    stubFetch({
      "/api/v1/worlds": {
        items: [
          {
            id: "season-1",
            name: "Saison 1",
            kind: "public",
            status: "ended",
            mode: "call",
            startsAt: "2027-01-04T00:00:00.000Z",
            endsAt: "2027-02-04T00:00:00.000Z",
            companies: 12,
            leader: null,
          },
        ],
      },
    });
    render(
      withLang(
        "de",
        <SessionProvider>
          <App />
        </SessionProvider>,
      ),
    );
    expect(await screen.findByRole("link", { name: "Saison 1" })).toBeTruthy();
    expect(screen.getByRole("heading", { level: 2, name: "Beendet" })).toBeTruthy();
    expect(screen.getByRole("link", { name: "Anmelden" })).toBeTruthy();
  });

  it("sends anonymous visitors of the owner area to the login page and back", async () => {
    window.history.replaceState(null, "", "/agents");
    stubFetch({});
    render(
      withLang(
        "en",
        <SessionProvider>
          <App />
        </SessionProvider>,
      ),
    );
    expect(await screen.findByRole("heading", { level: 1, name: "Log in" })).toBeTruthy();
    expect(window.location.pathname + window.location.search).toBe("/login?returnTo=%2Fagents");
  });

  it("shows a not-found page for unknown paths", () => {
    window.history.replaceState(null, "", "/nowhere/at/all");
    stubFetch({});
    render(
      withLang(
        "en",
        <SessionProvider>
          <App />
        </SessionProvider>,
      ),
    );
    expect(screen.getByRole("heading", { level: 1, name: "Page not found" })).toBeTruthy();
  });
});
